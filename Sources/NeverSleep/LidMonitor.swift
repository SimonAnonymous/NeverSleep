import AppKit
import IOKit.pwr_mgt
import LidEvents
import WakeCore

/// A registry service reference and a general-interest notification are not
/// root-domain user clients. Only the helper owns the single write connection.
@MainActor
final class LidMonitor: NSObject {
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var root: io_service_t = 0
    private var trial = LidTrial()
    private var gate = LidRefresh()
    private var schedule = RenewalSchedule()
    private var lastPolicy: Bool?
    private(set) var source: PowerSource?
    var isClosed: Bool? { observing ? closed : nil }
    var onLid: ((Bool) -> Void)?
    var onWillSleep: (() -> Void)?
    var onWake: (() -> Void)?
    var onKernelRecord: ((SleepEvidence) -> Void)?
    private var policy = LidMaintenance()
    private var renewalEnabled: Bool { policy.takeover }
    private var maintenanceTimer: Timer?
    private var activity: Task<Void, Never>?
    private var pendingEvent: Task<Void, Never>?
    private var sampleTimer: Timer?
    private var closed: Bool { policy.closed }
    private var since: TimeInterval = 0
    private var checkedSleep: TimeInterval = 0
    var onPolicyChange: ((Bool) -> Void)?
    var onResult: ((LidTrial.Result) -> Void)?
    var onSleepEvidence: ((Int) -> Void)?
    var onRenew: ((RenewalSchedule.Cause, Bool) -> Bool)?
    var observing: Bool { root != 0 }

    func start() -> Bool {
        if observing { return true }
        root = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        since = Date().timeIntervalSince1970
        checkedSleep = 0
        if let port = IONotificationPortCreate(0) {
            self.port = port
            IONotificationPortSetDispatchQueue(port, .main)
            let status = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, message, argument in
                guard let context, message == neverSleepClamshellMessage() else { return }
                let flags = UInt(bitPattern: argument)
                let watcher = Unmanaged<LidMonitor>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    watcher.observed(closed: flags & UInt(kClamshellStateBit) != 0)
                    watcher.policyObserved(flags & UInt(kClamshellSleepBit) != 0)
                }
            }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
            if status != kIOReturnSuccess { NSLog("Lid notifications unavailable, using snapshots") }
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(systemChanged(_:)), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(systemChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // A missing event must not turn an actual sleep into a successful trial.
        sampleTimer = timer(every: 3, tolerance: 0.4, selector: #selector(sample))
        sample()
        return true
    }

    private func timer(every interval: TimeInterval, tolerance: TimeInterval, selector: Selector) -> Timer {
        let timer = Timer(timeInterval: interval, target: self, selector: selector, userInfo: nil, repeats: true)
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    func enableRenewal() {
        guard observing, !renewalEnabled else { return }
        policy.takeover = true
        gate = LidRefresh()
        schedule = RenewalSchedule()
        resumeActivity()
        let interval = LidMaintenance.interval
        let task = Timer(fireAt: Date().addingTimeInterval(interval), interval: interval, target: self,
                         selector: #selector(maintain), userInfo: nil, repeats: true)
        task.tolerance = 0.05
        maintenanceTimer = task
        RunLoop.main.add(task, forMode: .common)
    }

    func disableRenewal() {
        policy.takeover = false
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        pauseActivity()
        gate = LidRefresh()
    }

    func powerChanged(_ source: PowerSource?) {
        self.source = source
        let onBattery = LidMaintenance.usesBattery(source)
        guard onBattery != policy.onBattery else { return }
        policy.onBattery = onBattery
        request(.power)
        scheduleChange()
    }

    // Never interpret a registry snapshot as proof that another process wrote it.
    private func policyObserved(_ sleep: Bool) {
        guard observing, lastPolicy != sleep else { return }
        lastPolicy = sleep
        onPolicyChange?(sleep)
    }

    func renewForPolicyChange() { request(.policy) }

    @objc private func maintain() { request(.periodic) }

    private func request(_ cause: RenewalSchedule.Cause) {
        guard observing, policy.maintain, let timer = maintenanceTimer, timer.isValid else { return }
        var next = schedule
        guard next.accept(cause, at: ProcessInfo.processInfo.systemUptime),
              onRenew?(cause, policy.batteryClosed) == true else { return }
        schedule = next
        // Keep a single fallback deadline, even across power-source and lid changes.
        if cause != .periodic && timer.isValid {
            timer.fireDate = Date().addingTimeInterval(LidMaintenance.interval)
        }
    }

    #if DEBUG
    private var simulatedClosed: Bool?
    func simulatePolicy(_ sleep: Bool) {
        guard CommandLine.arguments.contains("--check-ui") else { return }
        policyObserved(sleep)
    }
    func simulateClosed(_ closed: Bool) {
        guard CommandLine.arguments.contains("--check-ui") else { return }
        simulatedClosed = closed
        observed(closed: closed)
    }
    #endif

    private func resumeActivity() {
        guard renewalEnabled, !closed, activity == nil else { return }
        scheduleChange()
        // Keep idle samples off the UI run loop. A newly active user is sampled
        // again at the original cadence before the last-input deadline.
        activity = Task.detached(priority: .utility) { [weak self] in
            var delay = LidRefresh.fastSample
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(25)) }
                catch { return }
                let idle = Self.idleTime()
                delay = LidRefresh.samplingDelay(idle: idle)
                if let idle, idle < 2, !Task.isCancelled {
                    await self?.checkActivity(idle: idle)
                }
            }
        }
    }

    private nonisolated static func idleTime() -> TimeInterval? {
        #if DEBUG
        // UI regression runs must not depend on keyboard activity in other apps.
        if CommandLine.arguments.contains("--check-ui") && !CommandLine.arguments.contains("--profile-ui") {
            return ProcessInfo.processInfo.systemUptime
        }
        #endif
        return CGEventType(rawValue: UInt32.max).map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
    }

    private func scheduleChange() {
        guard renewalEnabled, observing, !closed else { return }
        gate.changed(at: ProcessInfo.processInfo.systemUptime)
        pendingEvent?.cancel()
        pendingEvent = Task { [weak self] in
            // The first check may still be inside the 500 ms rate limit.
            // A second check only sends if a pending change remains.
            do { try await Task.sleep(for: .milliseconds(375)) } catch { return }
            self?.checkActivity(idle: Self.idleTime())
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            self?.checkActivity(idle: Self.idleTime())
        }
    }

    private func checkActivity(idle: TimeInterval?) {
        guard observing, renewalEnabled, !closed else { return }
        if gate.due(at: ProcessInfo.processInfo.systemUptime, idle: idle) { request(.activity) }
    }

    private func pauseActivity() {
        activity?.cancel()
        activity = nil
        pendingEvent?.cancel()
        pendingEvent = nil
    }

    @objc private func systemChanged(_ note: Notification) {
        guard observing else { return }
        sample()
        if note.name == NSWorkspace.didWakeNotification { onWake?() }
        checkLastSleep()
        if closed { request(.environment) }
        scheduleChange()
    }

    private func observed(closed: Bool) {
        guard observing, self.closed != closed else { return }
        policy.closed = closed
        onLid?(closed)
        if closed { pauseActivity() } else { resumeActivity() }
        request(.lid)
        if let result = trial.update(closed: closed, at: .now()) {
            onResult?(result)
            checkLastSleep()
        }
    }

    private func value(_ key: String) -> AnyObject? {
        guard root != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(root, key as CFString, nil, 0)?.takeRetainedValue()
    }

    @objc private func sample() {
        #if DEBUG
        if simulatedClosed != nil { return }
        #endif
        if let state = value("AppleClamshellState") as? Bool, state != closed { observed(closed: state) }
        if let policy = value("AppleClamshellCausesSleep") as? Bool { policyObserved(policy) }
    }

    private func time(_ key: String) -> TimeInterval? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname(key, &tv, &size, nil, 0) == 0, size == MemoryLayout<timeval>.size else { return nil }
        return Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
    }

    func checkLastSleep() {
        guard observing, let sleep = time("kern.sleeptime"), sleep > checkedSleep,
              let wake = time("kern.waketime"), wake >= sleep,
              let reason = value("Last Sleep Reason") as? String else { return }
        let record = SleepEvidence(sleep: sleep, wake: wake, reason: reason)
        guard let seconds = record.lidSleep(since: since) else { return }
        checkedSleep = sleep
        onKernelRecord?(record)
        onSleepEvidence?(seconds)
    }

    @objc private func willSleep(_ notification: Notification) {
        sample()
        onWillSleep?()
        trial.sleep()
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        sampleTimer?.invalidate()
        sampleTimer = nil
        disableRenewal()
        if notifier != 0 { IOObjectRelease(notifier); notifier = 0 }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        if root != 0 { IOObjectRelease(root); root = 0 }
        trial = LidTrial()
        policy = LidMaintenance()
        source = nil
        lastPolicy = nil
        #if DEBUG
        simulatedClosed = nil
        #endif
    }
}
