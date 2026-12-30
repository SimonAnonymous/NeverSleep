import Foundation

public enum Storage {
    public static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/io.github.SimonAnonymous.NeverSleep", isDirectory: true)
    public static let journal = directory.appendingPathComponent("restore-lid")
    public static func lock(_ name: String) -> Int32? {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        let fd = open(directory.appendingPathComponent(name).path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }
}

public protocol LidDevice {
    func prepareToEnable() throws
    func causesSleep() -> Bool?
    func setDisabled(_ disabled: Bool) throws
    func renew() throws
}

/// Each command byte is acknowledged with one LidReceipt.
public enum LidCommand: UInt8, Sendable {
    case stop = 0, automatic = 1, takeOver = 2, renew = 3
}

/// A user choice is distinct from the observed state. Both modes can own a request.
public enum LidMode: CaseIterable, Sendable {
    case takeOver, automatic

    public var command: LidCommand { self == .takeOver ? .takeOver : .automatic }
    public init?(_ command: LidCommand) {
        switch command {
        case .takeOver: self = .takeOver
        case .automatic: self = .automatic
        case .renew, .stop: return nil
        }
    }
}

/// The single helper responds in FIFO order. Only the newest command can
/// update the UI, even if a renewal, mode change and stop overlap.
public struct LidReplies {
    private var pending = 0
    private var latest: LidCommand?
    public init() {}
    public var waiting: Bool { pending != 0 }

    public mutating func sent(_ command: LidCommand) {
        latest = command
        pending += 1
    }

    public mutating func acknowledged() -> LidCommand? {
        guard pending > 0 else { return nil }
        pending -= 1
        guard pending == 0 else { return nil }
        defer { latest = nil }
        return latest
    }
}

public enum LidStatus: UInt8, Sendable {
    case off = 0, requested = 1, rejected = 2, restoreFailed = 3, disconnected = 4
    case following = 5, unavailable = 6, changed = 7, snapshotPending = 8, renewalFailed = 9

    public var enabled: Bool {
        self == .following || self == .requested || self == .snapshotPending
    }

    public var needsCleanup: Bool { enabled || self == .restoreFailed }
}

/// AppleClamshellCausesSleep is an aggregate snapshot. It is not an ownership
/// token and is not guaranteed to change synchronously with a successful write.
public struct LidLease<Device: LidDevice> {
    public enum Failure: Error { case unavailable, changed }
    private enum OwnedRequestError: Error { case restorePending, renewalFailed }
    private let device: Device
    private let journal: URL
    private let boot: String
    public private(set) var status: LidStatus = .off
    private var explicitTakeover = false
    public private(set) var active = false  // Owns a write that must be balanced.
    public var canRenew: Bool { active && explicitTakeover && status.enabled }

    public init(device: Device, journal: URL, boot: String) {
        self.device = device
        self.journal = journal
        self.boot = boot
    }

    public mutating func enable(takeOver: Bool = false) throws {
        guard status != .restoreFailed else { throw OwnedRequestError.restorePending }
        if active {
            if !explicitTakeover {
                // A policy transition may have cleared our shared request. A
                // promotion always reasserts it before acknowledging takeover.
                if !takeOver {
                    guard let sleep = device.causesSleep() else { status = .snapshotPending; return }
                    guard sleep else { status = .requested; return }
                }
                try renewOwnedRequest()
                explicitTakeover = takeOver
                status = device.causesSleep() == false ? .requested : .snapshotPending
                return
            }
            guard !takeOver else { return }
            // Our own override masks the system's policy. Withdraw it once before
            // deciding whether automatic mode needs a request of its own.
            try restore()
        }
        guard let original = device.causesSleep() else { throw Failure.unavailable }
        if !original && !takeOver {
            status = .following
            return
        }
        try device.prepareToEnable()
        guard device.causesSleep() == original else { throw Failure.changed }
        try Data(boot.utf8).write(to: journal, options: .atomic)
        do {
            try device.setDisabled(true)
        } catch {
            try FileManager.default.removeItem(at: journal)
            throw error
        }
        active = true
        explicitTakeover = takeOver
        // A stale property must not make us immediately undo an accepted request.
        status = device.causesSleep() == false ? .requested : .snapshotPending
    }

    // Reuse the current connection. A rejected write ends the lease or
    // keeps only the outstanding cleanup obligation when withdrawal fails.
    private mutating func renewOwnedRequest() throws {
        do { try device.renew() }
        catch {
            try restore()
            throw OwnedRequestError.renewalFailed
        }
    }

    public mutating func restore() throws {
        // Stop has priority over late renewal commands, including after a
        // failed withdrawal. Only a successful restore allows a new request.
        explicitTakeover = false
        do {
            try withdraw()
            status = .off
        } catch {
            status = .restoreFailed
            throw error
        }
    }

    private mutating func withdraw() throws {
        if !active {
            guard FileManager.default.fileExists(atPath: journal.path) else { return }
            guard try Data(contentsOf: journal) == Data(boot.utf8) else {
                try FileManager.default.removeItem(at: journal)
                return
            }
            active = true
        }
        // Balance our write even if the registry still shows the pre-write value.
        // An independent display, power or system rule may still inhibit sleep.
        try device.setDisabled(false)
        active = false
        try FileManager.default.removeItem(at: journal)
    }

    public mutating func perform(_ command: LidCommand) -> LidStatus {
        do {
            switch command {
            case .stop: try restore()
            case .renew:
                guard canRenew else { return status }
                try renewOwnedRequest()
            case .automatic, .takeOver: try enable(takeOver: command == .takeOver)
            }
            return status
        } catch where status == .restoreFailed { return .restoreFailed }
        catch OwnedRequestError.renewalFailed { return .renewalFailed }
        catch Failure.unavailable { return .unavailable }
        catch Failure.changed { return .changed }
        catch { return .rejected }
    }
}

/// Measure sleep independently of wall-clock adjustments and delayed delivery
/// of lid notifications. A quick close/open is not enough to claim success.
public struct LidTrial: Equatable, Sendable {
    public struct Sample: Sendable, Equatable {
        public let elapsed: TimeInterval
        public let awake: TimeInterval
        public init(elapsed: TimeInterval, awake: TimeInterval) {
            self.elapsed = elapsed
            self.awake = awake
        }
        public static func now() -> Sample {
            Sample(elapsed: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9,
                   awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9)
        }
    }
    public enum Result: Equatable, Sendable {
        case tooShort, slept, noSleepObserved(seconds: Int)
    }
    private var closedAt: Sample?
    private var sleepNotified = false
    public init() {}
    public mutating func sleep() { if closedAt != nil { sleepNotified = true } }
    public mutating func update(closed: Bool, at sample: Sample) -> Result? {
        if closed {
            if closedAt == nil { closedAt = sample }
            return nil
        }
        guard let start = closedAt else { return nil }
        defer { closedAt = nil; sleepNotified = false }
        let total = sample.elapsed - start.elapsed
        if sleepNotified || total - (sample.awake - start.awake) > 0.5 { return .slept }
        guard total >= 10 else { return .tooShort }
        return .noSleepObserved(seconds: Int(total))
    }
}
