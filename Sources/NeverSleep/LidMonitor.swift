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
    private var inputTimer: Timer?
    private var sampleTimer: Timer?
    private var closed = false
    private var since: TimeInterval = 0
    private var checkedSleep: TimeInterval = 0
    var onPolicyChange: ((Bool) -> Void)?
    var onResult: ((LidTrial.Result) -> Void)?
    var onSleepEvidence: ((Int) -> Void)?
    var onRenew: (() -> Void)?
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
        guard observing, inputTimer == nil else { return }
        gate = LidRefresh()
        gate.changed(at: ProcessInfo.processInfo.systemUptime)
        inputTimer = timer(every: 0.25, tolerance: 0.04, selector: #selector(checkActivity))
    }

    // Read idle duration only, never the event contents. Continuous input or
    // continuous idleness does not repeatedly change the shared lid state.
    @objc private func checkActivity() {
        guard observing, !closed else { return }
        let idle = CGEventType(rawValue: UInt32.max).map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        if gate.due(at: ProcessInfo.processInfo.systemUptime, idle: idle) { onRenew?() }
    }

    @objc private func systemChanged(_ note: Notification) {
        guard observing else { return }
        gate.changed(at: ProcessInfo.processInfo.systemUptime)
        sample()
        checkLastSleep()
    }

    private func observed(closed: Bool) {
        guard observing, self.closed != closed else { return }
        self.closed = closed
        if let result = trial.update(closed: closed, at: .now()) {
            onResult?(result)
            checkLastSleep()
            gate.changed(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    private func value(_ key: String) -> AnyObject? {
        guard root != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(root, key as CFString, nil, 0)?.takeRetainedValue()
    }

    @objc private func sample() {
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
        inputTimer?.invalidate()
        inputTimer = nil
        if notifier != 0 { IOObjectRelease(notifier); notifier = 0 }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        if root != 0 { IOObjectRelease(root); root = 0 }
        trial = LidTrial()
        closed = false
    }
}
