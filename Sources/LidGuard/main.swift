import Foundation
import IOKit.pwr_mgt
import WakeCore

// The helper owns at most ONE connection for its entire lifetime. A failed
// open is terminal. Never retry a slow root-domain operation on a timer.
private final class LidDeviceIO: LidDevice {
    enum Failure: Error { case unavailable, rejected }
    private var port: io_connect_t = 0
    private var attempted = false
    private var baseline: Bool?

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
            guard let count = Health.clientCount(), count < Health.caution else { throw Failure.unavailable }
            attempted = true
            port = IOPMFindPowerManagement(0)
        }
        guard port != 0 else { throw Failure.unavailable }
    }

    func prepareToEnable() throws {
        baseline = causesSleep()
        guard baseline != nil else { throw Failure.unavailable }
        if port != 0 {
            guard let count = Health.clientCount(), count < Health.caution else { throw Failure.unavailable }
        }
        try connect()
    }

    func setDisabled(_ disabled: Bool) throws {
        try connect()
        if disabled {
            // A stop or a dead parent takes precedence over an in-flight open.
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 0) == 0, causesSleep() == baseline else { throw Failure.unavailable }
        }
        try writeSetting(disabled)
    }

    // This path cannot open a connection, write a journal, or query the registry.
    func renew() throws {
        guard port != 0 else { throw Failure.unavailable }
        var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        if poll(&pfd, 1, 0) != 0 { return }  // stop or EOF takes priority
        try writeSetting(true)
    }

    private func writeSetting(_ disabled: Bool) throws {
        var value: UInt64 = disabled ? 1 : 0
        let status = IOConnectCallScalarMethod(port, UInt32(kPMSetClamshellSleepState),
                                                &value, 1, nil, nil)
        guard status == kIOReturnSuccess else { throw Failure.rejected }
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
    return handle(&lease)
}

private func handle<D: LidDevice>(_ lease: inout LidLease<D>) -> Int32 {
    // One-byte requests and replies. EOF is our crash/quit cleanup path.
    var command: UInt8 = 0
    while read(STDIN_FILENO, &command, 1) == 1 {
        guard let request = LidCommand(rawValue: command) else { break }
        var reply = lease.perform(request).rawValue
        if write(STDOUT_FILENO, &reply, 1) != 1 { break }
    }
    do { try lease.restore() } catch { return 3 }
    return 0
}

#if DEBUG
// Reproduce an existing "No" snapshot through the actual pipe protocol without changing the Mac.
private struct SimulatedLid: LidDevice {
    func causesSleep() -> Bool? { false }
    func prepareToEnable() {}
    func setDisabled(_ disabled: Bool) {}
    func renew() {}
}

private func simulate() -> Int32 {
    let journal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: journal) }
    var lease = LidLease(device: SimulatedLid(), journal: journal, boot: "simulation")
    return handle(&lease)
}
if CommandLine.arguments.contains("--simulated-lid") { exit(simulate()) }
#endif

exit(run())
