import Foundation
import IOKit.pwr_mgt
import WakeCore

// The helper owns at most ONE connection for its entire lifetime. A failed
// open is terminal. Never retry a slow root-domain operation on a timer.
private final class LidDeviceIO: LidDevice {
    enum Failure: Error { case unavailable, rejected }
    private var port: io_connect_t = 0
    private var attempted = false
    private(set) var lastCode: Int32?
    func resetCode() { lastCode = nil }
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
        if lastCode == nil || lastCode == 0 { lastCode = status }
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
    let device = LidDeviceIO()
    var lease = LidLease(device: device, journal: Storage.journal, boot: boot)
    do { try lease.restore() } catch { return 2 }
    return handle(&lease, device: device)
}

private func handle<D: LidDevice>(_ lease: inout LidLease<D>, device: LidDeviceIO? = nil) -> Int32 {
    // The parent owns the session, deadline and battery policy. Cover only brief
    // stalls, allowing a little slack for its normal one-second timer.
    let interval = LidMaintenance.interval
    let grace: TimeInterval = 0.20
    let maximumSilence: TimeInterval = 5
    var nextRenewal: TimeInterval = 0
    var expires: TimeInterval = 0
    var result: Int32 = 0
    var command: UInt8 = 0
    while true {
        if lease.canRenew {
            let remaining = min(nextRenewal, expires) - ProcessInfo.processInfo.systemUptime
            let timeout = Int32((max(0, remaining) * 1000).rounded(.up))
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, timeout)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { result = 4; break }
            if ready == 0 {
                // No synthetic replies. If protection can no longer be held,
                // close the pipe so the parent invalidates the active state.
                let now = ProcessInfo.processInfo.systemUptime
                guard now < expires else { result = 4; break }
                guard now >= nextRenewal else { continue }
                device?.resetCode()
                guard lease.perform(.renew).enabled, lease.canRenew else { result = 4; break }
                nextRenewal = ProcessInfo.processInfo.systemUptime + interval
                continue
            }
        }
        // A pending command or EOF always takes precedence over a fallback write.
        guard read(STDIN_FILENO, &command, 1) == 1, let request = LidCommand(rawValue: command) else { break }
        device?.resetCode()
        let status = lease.perform(request)
        if lease.canRenew {
            let now = ProcessInfo.processInfo.systemUptime
            expires = now + maximumSilence
            nextRenewal = now + interval + grace
        }
        var code = device?.lastCode
        #if DEBUG
        if device == nil && status == .requested { code = 0 }
        #endif
        let reply = LidReceipt(status, code: code).bytes
        let sent = reply.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        if sent != reply.count { break }
    }
    do { try lease.restore() } catch { return 3 }
    return result
}

#if DEBUG
// Simulate an existing override or a stale sleep policy without changing the Mac.
private struct SimulatedLid: LidDevice {
    func causesSleep() -> Bool? { CommandLine.arguments.contains("--stale-policy") }
    func prepareToEnable() {}
    private func trace(_ event: String) {
        guard CommandLine.arguments.contains("--trace-lid") else { return }
        let line = "\(ProcessInfo.processInfo.systemUptime) \(event)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
    func setDisabled(_ disabled: Bool) { trace(disabled ? "enable" : "clear") }
    func renew() throws {
        trace("renew")
        if CommandLine.arguments.contains("--fail-renewal") { throw LidDeviceIO.Failure.rejected }
    }
}

private func simulate() -> Int32 {
    let journal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: journal) }
    var lease = LidLease(device: SimulatedLid(), journal: journal, boot: "simulation")
    return handle(&lease)
}
#endif

/// The GUI uses a separate helper executable. The CLI uses the same pipe
/// protocol in a second instance of its own executable only for lid sessions.
package func runLidHelper() -> Int32 {
    #if DEBUG
    if CommandLine.arguments.contains("--simulated-lid") { return simulate() }
    #endif
    return run()
}
