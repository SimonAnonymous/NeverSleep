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
    private var policy = BatteryLidPolicy()
    private var renewalEnabled: Bool { policy.takeover }
    private var batteryTimer: Timer?
    private var activity: Task<Void, Never>?
    private var pendingEvent: Task<Void, Never>?
    private var sampleTimer: Timer?
    private var closed: Bool { policy.closed }
    private var since: TimeInterval = 0
    private var checkedSleep: TimeInterval = 0
    var onPolicyChange: ((Bool) -> Void)?
    var onResult: ((LidTrial.Result) -> Void)?
    var onSleepEvidence: ((Int) -> Void)?
    var onRenew: ((_ batteryMaintenance: Bool) -> Void)?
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
                    watcher.onPolicyChange?(flags & UInt(kClamshellSleepBit) != 0)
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
        resumeActivity()
        updateMaintenance()
    }

    func disableRenewal() {
        policy.takeover = false
        updateMaintenance()
        pauseActivity()
        gate = LidRefresh()
    }

    func powerChanged(_ source: PowerSource?) {
        let onBattery = BatteryLidPolicy.usesBattery(source)
        guard onBattery != policy.onBattery else { return }
        policy.onBattery = onBattery
        updateMaintenance()
        scheduleChange()
    }

    private func updateMaintenance() {
        guard observing, policy.maintain else {
            batteryTimer?.invalidate()
            batteryTimer = nil
            return
        }
        guard batteryTimer == nil else { return }
        // The first fire is immediate. Only a byte is sent to the helper,
        // which reuses its open port and yields to stop or EOF.
        let interval = BatteryLidPolicy.interval
        let task = Timer(fireAt: Date(), interval: interval, target: self,
                         selector: #selector(maintainOnBattery), userInfo: nil, repeats: true)
        task.tolerance = 0.10
        batteryTimer = task
        RunLoop.main.add(task, forMode: .common)
    }

    @objc private func maintainOnBattery() {
        guard observing, policy.maintain else { return }
        onRenew?(true)
    }

    #if DEBUG
    private var simulatedClosed: Bool?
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
        if gate.due(at: ProcessInfo.processInfo.systemUptime, idle: idle) { onRenew?(false) }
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
        checkLastSleep()
        scheduleChange()
    }

    private func observed(closed: Bool) {
        guard observing, self.closed != closed else { return }
        policy.closed = closed
        if closed { pauseActivity() } else { resumeActivity() }
        updateMaintenance()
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
        onSleepEvidence?(seconds)
    }

    @objc private func willSleep(_ notification: Notification) {
        sample()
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
        policy = BatteryLidPolicy()
        #if DEBUG
        simulatedClosed = nil
        #endif
    }
}
