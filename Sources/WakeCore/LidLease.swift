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
}

/// Own only a transition from "closing sleeps" to "closing does not sleep".
/// Never clear a pre-existing override. A reboot invalidates the journal.
public struct LidLease<Device: LidDevice> {
    public enum Failure: Error { case unavailable, unconfirmed, alreadyOverridden }
    private let device: Device
    private let journal: URL
    private let boot: String
    public private(set) var active = false

    public init(device: Device, journal: URL, boot: String) {
        self.device = device
        self.journal = journal
        self.boot = boot
    }

    public mutating func enable() throws {
        guard !active else { return }
        guard let original = device.causesSleep() else { throw Failure.unavailable }
        guard original else { throw Failure.alreadyOverridden }
        try device.prepareToEnable()
        guard device.causesSleep() == true else { throw Failure.unavailable }
        try Data(boot.utf8).write(to: journal, options: .atomic)
        do {
            try device.setDisabled(true)
        } catch {
            // A refused or cancelled command gives us no ownership.
            try FileManager.default.removeItem(at: journal)
            throw error
        }
        active = true
        guard device.causesSleep() == false else {
            // Even if the property lags behind the command, undo a successful write.
            try device.setDisabled(false)
            try FileManager.default.removeItem(at: journal)
            active = false
            throw Failure.unconfirmed
        }
    }

    public mutating func restore() throws {
        guard active || FileManager.default.fileExists(atPath: journal.path) else { return }
        if !active {
            guard try Data(contentsOf: journal) == Data(boot.utf8) else {
                try FileManager.default.removeItem(at: journal)
                return
            }
            active = true
        }
        if device.causesSleep() != true {
            try device.setDisabled(false)
            guard device.causesSleep() == true else { throw Failure.unconfirmed }
        }
        try FileManager.default.removeItem(at: journal)
        active = false
    }
}
