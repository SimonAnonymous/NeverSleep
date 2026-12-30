import AppKit
import IOKit.pwr_mgt
import LidEvents
import WakeCore

/// General-interest registration, not IORegisterForSystemPower. No root-domain
/// user client, polling timer or setting changes are needed to observe lid events.
@MainActor
final class LidMonitor: NSObject {
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var trial = LidTrial()
    var onPolicyChange: ((Bool) -> Void)?
    var onResult: ((LidTrial.Result) -> Void)?
    var observing: Bool { notifier != 0 }

    func start() -> Bool {
        if observing { return true }
        let root = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        guard let port = IONotificationPortCreate(0) else { return false }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let status = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, message, argument in
            guard let context, message == neverSleepClamshellMessage() else { return }
            let flags = UInt(bitPattern: argument)
            let watcher = Unmanaged<LidMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                watcher.observed(closed: flags & UInt(kClamshellStateBit) != 0,
                                 causesSleep: flags & UInt(kClamshellSleepBit) != 0)
            }
        }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
        guard status == kIOReturnSuccess, observing else { stop(); return false }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep(_:)),
            name: NSWorkspace.willSleepNotification, object: nil)
        return true
    }

    private func observed(closed: Bool, causesSleep: Bool) {
        guard observing else { return }
        if let result = trial.update(closed: closed, at: .now()) { onResult?(result) }
        onPolicyChange?(causesSleep)
    }

    @objc private func willSleep(_ notification: Notification) { trial.sleep() }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if notifier != 0 { IOObjectRelease(notifier); notifier = 0 }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        trial = LidTrial()
    }
}
