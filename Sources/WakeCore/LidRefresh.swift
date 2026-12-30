import Foundation

/// powerd can replace a previously accepted lid request when a short-lived
/// assertion ends. Coalesce a burst of input or display changes into one
/// trailing update. Idle sampling alone must never trigger repeat writes.
public struct LidRefresh {
    public static let fastSample: TimeInterval = 0.25
    public static func samplingDelay(idle: TimeInterval?) -> TimeInterval {
        guard let idle, idle.isFinite, idle >= 2 else { return fastSample }
        return 0.70
    }

    private var latestInput: TimeInterval?
    private var pending: TimeInterval?
    private var lastRenew: TimeInterval?
    public init() {}

    public mutating func changed(at time: TimeInterval) {
        pending = time + 0.35
    }

    public mutating func due(at now: TimeInterval, idle: TimeInterval?) -> Bool {
        if let idle, idle.isFinite, idle >= 0, idle < 2 {
            let observed = now - idle
            if latestInput.map({ observed > $0 + 0.05 }) ?? true {
                latestInput = observed
                changed(at: observed)
            }
        }
        guard let pending, now >= pending,
              lastRenew.map({ now - $0 >= 0.5 }) ?? true else { return false }
        self.pending = nil
        lastRenew = now
        return true
    }
}

/// Kernel sleep times are independent of notification delivery to the UI.
/// Do not attribute the previous session's sleep to a new test.
public struct SleepEvidence: Equatable, Sendable {
    public let sleep: TimeInterval
    public let wake: TimeInterval
    public let reason: String

    public init(sleep: TimeInterval, wake: TimeInterval, reason: String) {
        self.sleep = sleep
        self.wake = wake
        self.reason = reason
    }

    public func lidSleep(since start: TimeInterval) -> Int? {
        guard reason == "Clamshell Sleep", sleep >= start, wake >= sleep,
              (wake - sleep).isFinite, wake - sleep < 1e9 else { return nil }
        return max(1, Int((wake - sleep).rounded()))
    }
}
