import Foundation

/// powerd can replace a previously accepted lid request when a short-lived
/// assertion ends. Coalesce a burst of input or display changes into one
/// trailing update. This is independent of the active lease's periodic renewal.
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

/// Only explicit takeover may renew periodically. Power and lid position
/// describe the sample, never the lifetime of the lease.
public struct LidMaintenance: Equatable, Sendable {
    public static let interval: TimeInterval = 1
    public var closed = false
    public var takeover = false
    public var onBattery = false
    public init() {}

    public var maintain: Bool { takeover }
    public var batteryClosed: Bool { onBattery && closed }

    public static func usesBattery(_ source: PowerSource?) -> Bool {
        guard case .battery(let value) = source else { return false }
        return !value.pluggedIn
    }
}

/// A fresh event can advance the next periodic request. Never issue catch-up
/// bursts after the run loop was suspended or while a command is outstanding.
public struct RenewalSchedule: Sendable {
    public enum Cause: String, Codable, Sendable {
        case periodic = "定期补发", activity = "操作暂停", power = "供电切换"
        case lid = "开合盖", policy = "策略变化", environment = "显示或唤醒"
    }
    private var last: TimeInterval?
    private var lastPolicy: TimeInterval?
    public init() {}
    public mutating func accept(_ cause: Cause, at time: TimeInterval) -> Bool {
        // A new "sleep when closed" observation can invalidate even a very
        // recent request. Allow one immediate retry, bounded against feedback.
        if cause == .policy {
            if let lastPolicy, time - lastPolicy < LidMaintenance.interval { return false }
            lastPolicy = time
        } else if let last, time - last < 0.20 { return false }
        last = time
        return true
    }
}
