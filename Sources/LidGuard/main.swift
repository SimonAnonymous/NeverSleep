import Foundation
import IOKit.pwr_mgt
import WakeCore

// The helper owns at most ONE connection for its entire lifetime. A failed
// open is terminal. Never retry a slow root-domain operation on a timer.
private final class LidDeviceIO: LidDevice {
    enum Failure: Error { case unavailable, rejected }
    private var port: io_connect_t = 0
    private var attempted = false

    deinit { if port != 0 { IOServiceClose(port) } }

    func causesSleep() -> Bool? {
        let root = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellCausesSleep" as CFString, nil, 0)?
            .takeRetainedValue() as? Bool
    }

    private func connect() throws {
        if port == 0 && !attempted {
            attempted = true
            guard let count = Health.clientCount(), count < Health.caution else { throw Failure.unavailable }
            port = IOPMFindPowerManagement(0)
        }
        guard port != 0 else { throw Failure.unavailable }
    }

    func prepareToEnable() throws {
        guard let n = Health.clientCount(), n < Health.caution else { throw Failure.unavailable }
        try connect()
    }

    func setDisabled(_ disabled: Bool) throws {
        try connect()
        if disabled {
            // A stop or a dead parent takes precedence over an in-flight open.
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 0) == 0, causesSleep() == true else { throw Failure.unavailable }
        }
        var value: UInt64 = disabled ? 1 : 0
        let status = IOConnectCallScalarMethod(port, UInt32(kPMSetClamshellSleepState),
                                                &value, 1, nil, nil)
        guard status == kIOReturnSuccess else { throw Failure.rejected }
        // Give the registry a bounded window to publish the new state.
        for _ in 0..<5 {
            if causesSleep() == !disabled { break }
            usleep(40_000)
        }
    }
}

private func bootID() -> String? {
    var bytes = [CChar](repeating: 0, count: 64)
    var length = bytes.count
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &length, nil, 0) == 0,
          let id = String(bytes: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8), UUID(uuidString: id) != nil else { return nil }
    return id
}

private func run() -> Int32 {
    guard CommandLine.arguments == [CommandLine.arguments[0], "--pipe"],
          isatty(STDIN_FILENO) == 0, let boot = bootID(),
          let lock = Storage.lock("lid.lock") else { return 1 }
    defer { close(lock) }
    signal(SIGPIPE, SIG_IGN)
    var lease = LidLease(device: LidDeviceIO(), journal: Storage.journal, boot: boot)
    do { try lease.restore() } catch { return 2 }
    // One-byte requests and replies. EOF is our crash/quit cleanup path.
    var command: UInt8 = 0
    while read(STDIN_FILENO, &command, 1) == 1 {
        var reply: UInt8
        do {
            if command == 1 {
                try lease.enable()
            } else {
                try lease.restore()
            }
            reply = lease.active ? 1 : 0
        } catch LidLease<LidDeviceIO>.Failure.alreadyOverridden {
            reply = 5
        } catch {
            reply = lease.active ? 3 : 2
        }
        if write(STDOUT_FILENO, &reply, 1) != 1 { break }
    }
    do { try lease.restore() } catch { return 3 }
    return 0
}

exit(run())
