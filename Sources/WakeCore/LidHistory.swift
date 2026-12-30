import Foundation

/// One command byte, followed by a six-byte reply. A nil return code means
/// no scalar call was issued. Preserve the first error across cleanup writes.
public struct LidReceipt: Equatable, Sendable {
    public let status: LidStatus
    public let code: Int32?
    public static let length = 6

    public init(_ status: LidStatus, code: Int32? = nil) {
        self.status = status
        self.code = code
    }

    public var bytes: [UInt8] {
        let value = UInt32(bitPattern: code ?? 0)
        return [status.rawValue, code == nil ? 0 : 1] + (0..<4).map {
            UInt8(truncatingIfNeeded: value >> (8 * $0))
        }
    }

    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.length, let status = LidStatus(rawValue: bytes[0]), bytes[1] <= 1 else { return nil }
        let value = bytes.dropFirst(2).reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        self.init(status, code: bytes[1] == 0 ? nil : Int32(bitPattern: value))
    }
}

/// Compact in-memory timeline. Periodic successes replace a single summary
/// rather than displacing the transitions needed to diagnose a failed trial.
public struct LidHistory: Equatable, Codable, Sendable {
    public struct Event: Equatable, Codable, Sendable {
        public let time: Date
        public let text: String
    }

    public static let capacity = 48
    public private(set) var events: [Event] = []
    public private(set) var lastSuccess: Event?
    public private(set) var started: Date?
    public private(set) var ended: Date?
    public private(set) var sleepTime: Date?
    public private(set) var closedAt: Date?
    public private(set) var openAt: Date?
    private var renewalLogged = false

    public init() {}

    public mutating func begin(at time: Date) {
        self = Self()
        started = time
        record("会话开始", at: time)
    }

    public mutating func record(_ text: String, at time: Date = Date()) {
        if events.count >= Self.capacity { events.removeFirst() }
        events.append(Event(time: time, text: text))
    }

    public mutating func finish(_ reason: String, at time: Date = Date()) {
        ended = time
        record(reason, at: time)
        renewalLogged = false
    }

    public mutating func lid(_ closed: Bool, context: String, at time: Date = Date()) {
        if closed {
            closedAt = time
            openAt = nil
            // Keep the last confirmed failure for log review until a new session.
            if let lastSuccess {
                record("合盖前最后成功 · " + lastSuccess.text, at: lastSuccess.time)
            }
        } else {
            openAt = time
        }
        record((closed ? "合盖" : "开盖") + " · " + context, at: time)
    }

    public mutating func slept(at time: Date, seconds: Int) {
        guard sleepTime.map({ time > $0 }) ?? true else { return }
        sleepTime = time
        record("内核记录合盖睡眠 \(seconds) 秒", at: time)
    }

    public mutating func response(_ receipt: LidReceipt, to command: LidCommand?,
                                  cause: RenewalSchedule.Cause?, context: String, sent: Date? = nil, at time: Date = Date()) {
        let result: String
        switch receipt.status {
        case .off: result = "已关闭"
        case .requested: result = "请求已接受"
        case .snapshotPending: result = "请求已接受，系统读数待确认"
        case .following: result = "沿用系统设置"
        case .rejected: result = "请求被拒绝"
        case .changed: result = "合盖策略已变化"
        case .unavailable: result = "无法读取合盖状态"
        case .disconnected: result = "助手无响应"
        case .restoreFailed: result = "撤销失败"
        case .renewalFailed: result = "补发失败，已撤销"
        }
        let code = receipt.code.map { String(format: " · 0x%08X", UInt32(bitPattern: $0)) } ?? ""
        let isWrite = receipt.status == .requested || receipt.status == .snapshotPending
        if command != .renew {
            renewalLogged = false
            if command != .stop { lastSuccess = nil }
        }
        if isWrite && receipt.code == nil {
            record((command == .renew ? "本次未补发" : "沿用已有请求") + " · " + context, at: time)
            return
        }
        if isWrite && receipt.code == 0 {
            let action = cause?.rawValue ?? "初次请求"
            lastSuccess = Event(time: sent ?? time, text: action + " · " + context + code)
            if command == .renew {
                if renewalLogged { return }
                renewalLogged = true
            }
        }
        let prefix = command == .renew ? (cause?.rawValue ?? "补发") + " · " : ""
        record(prefix + result + " · " + context + code, at: time)
    }
}
