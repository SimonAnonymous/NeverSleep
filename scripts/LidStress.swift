import Foundation
import Darwin

private enum Fault: Error { case blocked }
private let epoch = "test-boot-001"
private let marker = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("journal")
private let controlFile = marker.deletingLastPathComponent().appendingPathComponent("simulated-control-bit")
private var exists: Bool { FileManager.default.fileExists(atPath: marker.path) }
private func require(_ ok: @autoclosure () -> Bool, _ description: @autoclosure () -> String) {
    if !ok() { FileHandle.standardError.write(Data(("FAIL " + description() + "\n").utf8)); exit(1) }
}
private func readControl() -> Bool {
    (try? Data(contentsOf: controlFile)) == Data([1])
}
private func writeControl(_ value: Bool) throws { try Data([value ? 1 : 0]).write(to: controlFile) }
private final class Device: LidDevice {
    var disabled = false
    var secondOwner = false // independent override, not the shared control bit
    var unavailable = false, racing = false, rejectPrepare = false, rejectEnable = false, rejectRenew = false, rejectStop = false
    var reads = 0, prepares = 0, writes = 0, renewals = 0, clears = 0, attempts = 0
    var stale: Bool?
    var crash = ""
    func causesSleep() -> Bool? {
        reads += 1
        if unavailable { return nil }
        return stale ?? !(secondOwner || disabled)
    }
    func prepareToEnable() throws {
        prepares += 1
        if rejectPrepare { throw Fault.blocked }
        if racing { secondOwner.toggle() }
    }
    func setDisabled(_ value: Bool) throws {
        attempts += 1
        if !crash.isEmpty && crash == "before-enable" && value { _exit(91) }
        if value && rejectEnable || !value && rejectStop { throw Fault.blocked }
        disabled = value
        if value { writes += 1 } else { clears += 1 }
        if !crash.isEmpty {
            try writeControl(value)
            if crash == "after-enable" && value || crash == "after-clear" && !value { _exit(91) }
        }
    }
    func renew() throws {
        if rejectRenew { throw Fault.blocked }
        renewals += 1
        disabled = true
    }
}
private func checkRecoveryBoundaries() throws {
    for point in ["before-enable", "after-enable", "after-clear"] {
        require(!exists, "foreign marker")
        try writeControl(false)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = [point]
        try p.run(); p.waitUntilExit()
        require(p.terminationStatus == 91, "wrong injection point")
        let bit = readControl()
        let bytes = try Data(contentsOf: marker)
        require(bytes == Data(epoch.utf8), "expected marker for same boot")
        require(bit == (point == "after-enable"), "crash point did not persist fake bit")
        // Same-boot peer takes over the shared control bit before restart.
        if !bit { try writeControl(true) }
        let dev = Device()
        dev.disabled = readControl()
        var next = LidLease(device: dev, journal: marker, boot: epoch)
        try next.restore()
        require(!exists, "journal retention after recovery")
        print("CRASH point=\(point) marker=\(String(decoding:bytes,as:UTF8.self)) appOwnsBit=\(bit) peerSet=\(!bit) cleanupWrites=\(dev.clears) bitAfter=\(dev.disabled) result=\((!bit && !dev.disabled) ? "PEER_CLEARED" : "OK")")
        try FileManager.default.removeItem(at: controlFile)
    }
    let dev = Device()
    var lease = LidLease(device: dev, journal: marker, boot: epoch)
    require(lease.perform(.takeOver) == .requested, "takeover")
    dev.rejectStop = true
    require(lease.perform(.stop) == .restoreFailed, "retryable failure")
    dev.rejectStop = false
    // This out-of-contract sequence is sent directly to the lease. The parent normally suppresses .renew.
    let staleRenew = lease.perform(.renew)
    require(staleRenew == .restoreFailed && dev.renewals == 0 && !lease.canRenew, "stale renewal")
    print("POST_STOP_DIRECT failedStopThenRenew status=\(staleRenew) renewalWrites=\(dev.renewals) uiNormallyBlocks=true")
    require(lease.perform(.stop) == .off && !exists, "retry stop")
    require(lease.perform(.automatic) == .requested, "automatic")
    dev.disabled = false  // the system cleared the shared bit

    let preparesBeforePolicy = dev.prepares
    let auto = lease.perform(.automatic)
    require(auto == .requested && dev.disabled && dev.renewals == 1 && !lease.canRenew, "automatic repair")
    dev.disabled = false
    let promoted = lease.perform(.takeOver)
    require(promoted == .requested && dev.disabled && dev.renewals == 2 && lease.canRenew, "promotion repair")
    require(preparesBeforePolicy == dev.prepares, "extra prepare")
    print("CLEARED automaticAgain=\(auto) promoted=\(promoted) renewals=\(dev.renewals) additionalPrepares=\(dev.prepares - preparesBeforePolicy) protectedBeforeFirstRenewal=\(dev.disabled)")
    require(lease.perform(.renew) == .requested && dev.disabled, "first renewal did not restore protection")
    require(lease.perform(.stop) == .off && !exists, "final cleanup")
}
private func injectedCrash(_ point: String) throws {
    let dev = Device()
    dev.crash = point
    var lease = LidLease(device: dev, journal: marker, boot: epoch)
    _ = lease.perform(.takeOver)
    _ = lease.perform(.stop)
    exit(93)
}
@main private struct Bench {
    static func main() throws {
        // Never use a real application support directory as the simulated device.
        guard ProcessInfo.processInfo.environment["NEVERSLEEP_STRESS_DIR"] == FileManager.default.currentDirectoryPath else {
            print("Run scripts/stress-lid.sh to allocate an isolated directory.")
            exit(2)
        }
        if CommandLine.arguments.count == 2 { try injectedCrash(CommandLine.arguments[1]) }
        try checkRecoveryBoundaries()
        try renewAndQueue()
        try randomTransitions()
        try randomFaults()
    }
}

private struct Stream {
    var seed: UInt64
    mutating func pick(_ n: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 32) % UInt64(n))
    }
}
private enum Mode {
    case off, following, automatic, explicit
    var writes: Bool { self == .automatic || self == .explicit }
    var receipt: LidStatus { self == .off ? .off : self == .following ? .following : .requested }
}

// Test oracle: compare the *allowed effects* of each transition to an
// independent policy model. A second owner simulates an independent override.
// No calendar time elapses in this loop and no real power control is imported.
private func randomTransitions() throws {
    var cases = 0, switched = 0, followers = 0, enables = 0, cancels = 0
    var ignored = 0, accepted = 0, eof = 0, reconnects = 0
    for seed in 1...16 {
        let dev = Device()
        var stream = Stream(seed: UInt64(seed))
        var mode: Mode = .off
        var lease = LidLease(device: dev, journal: marker, boot: epoch)
        for step in 0..<2500 {
            let k = stream.pick(100)
            if stream.pick(5) == 0 { dev.secondOwner.toggle() }
            let whereAt = "seed=\(seed) step=\(step) input=\(k) mode=\(mode) independent=\(dev.secondOwner)"
            cases += 1
            let old = mode
            let oldWrites = dev.writes, oldClears = dev.clears, oldRenewals = dev.renewals, oldAttempts = dev.attempts
            var add = 0, remove = 0, renew = 0
            var got = LidStatus.off
            switch k {
            case 0..<23:
                mode = dev.secondOwner && old != .automatic ? .following : .automatic
                // If in explicit mode withdraw once to observe external policy.
                if old == .explicit { remove = 1; switched += 1 }
                if mode == .automatic && old != .automatic { add = 1 }
                if mode == .following { followers += 1 }
                got = lease.perform(.automatic)
            case 23..<46:
                mode = .explicit
                if !old.writes { add = 1 }
                if old == .automatic { renew = 1 }
                if old == .following || old == .automatic { switched += 1 }
                got = lease.perform(.takeOver)
            case 46..<74:
                if old == .explicit { renew = 1 } else { ignored += 1 }
                got = lease.perform(.renew)
            case 74..<94:
                mode = .off
                if old.writes { remove = 1 }
                got = lease.perform(.stop)
            case 94..<97:
                eof += 1
                mode = .off
                if old.writes { remove = 1 }
                try lease.restore() // EOF branch in the helper.
                got = lease.status
            default:
                reconnects += 1
                mode = .off
                if old.writes { remove = 1 }
                // Abrupt helper loss without cleanup; restore with same boot ID.
                lease = LidLease(device: dev, journal: marker, boot: epoch)
                try lease.restore()
                got = lease.status
            }
            require(lease.canRenew == (mode == .explicit), "canRenew \(whereAt)")
            require(got == mode.receipt, "receipt \(whereAt) got=\(got)")
            require(dev.writes - oldWrites == add && dev.clears - oldClears == remove, "write budget \(whereAt)")
            require(dev.renewals - oldRenewals == renew && dev.attempts - oldAttempts == add+remove, "call budget \(whereAt)")
            require(dev.disabled == mode.writes && lease.active == mode.writes && exists == mode.writes, "state or marker \(whereAt)")
            enables += add; cancels += remove; accepted += renew
        }
        if mode.writes { cancels += 1 }
        try lease.restore()
        try lease.restore()
        require(!exists && !dev.disabled && !lease.active && dev.writes == dev.clears, "end \(seed)")
    }
    print("PASS randomTransitions seeds=1...16 steps=\(cases) modeSwitches=\(switched) followReceipts=\(followers) enable=\(enables) clear=\(cancels) renewal=\(accepted) ignoredRenewal=\(ignored) eofRestore=\(eof) restart=\(reconnects)")
}

private func randomFaults() throws {
    var stream = Stream(seed: 20261230)
    var counts = [Int](repeating: 0, count: 14)
    for i in 0..<2800 {
        let dev = Device()
        var lease = LidLease(device: dev, journal: marker, boot: epoch)
        let k = stream.pick(counts.count)
        counts[k] += 1
        let cmd: LidCommand = stream.pick(2) == 0 ? .automatic : .takeOver
        let why = "fault=\(k) round=\(i)"
        require(!exists, "isolated \(why)")
        switch k {
        case 0:
            dev.unavailable = true
            require(lease.perform(cmd) == .unavailable && dev.attempts == 0 && dev.prepares == 0, why)
        case 1:
            dev.racing = true
            require(lease.perform(cmd) == .changed && dev.attempts == 0, why)
        case 2:
            dev.rejectPrepare = true
            require(lease.perform(cmd) == .rejected && dev.attempts == 0, why)
        case 3:
            dev.rejectEnable = true
            require(lease.perform(cmd) == .rejected && dev.writes == 0 && dev.attempts == 1, why)
        case 4:
            require(lease.perform(.takeOver) == .requested, why)
            dev.rejectRenew = true
            require(lease.perform(.renew) == .renewalFailed && dev.clears == 1, why)
        case 5:
            require(lease.perform(.takeOver) == .requested, why)
            dev.rejectRenew = true; dev.rejectStop = true
            require(lease.perform(.renew) == .restoreFailed && lease.active && exists, why)
            dev.rejectStop = false
            require(lease.perform(.stop) == .off && dev.clears == 1, why)
        case 6:
            require(lease.perform(cmd) == .requested, why)
            dev.rejectStop = true
            require(lease.perform(.stop) == .restoreFailed && exists, why)
            var restarted = LidLease(device: dev, journal: marker, boot: epoch)
            require(restarted.perform(.stop) == .restoreFailed && exists, why)
            dev.rejectStop = false; try restarted.restore()
            require(dev.clears == 1, why)
        case 7:
            try Data("old-boot".utf8).write(to: marker)
            try lease.restore()
            require(dev.attempts == 0, why)
        case 8:
            dev.stale = true
            require(lease.perform(cmd) == .snapshotPending && lease.active && exists, why)
            try lease.restore()
            require(dev.clears == 1, why)
        case 9:
            dev.secondOwner = true
            require(lease.perform(.automatic) == .following, why)
            _ = lease.perform(.renew)
            try lease.restore()
            require(dev.attempts == 0 && dev.renewals == 0 && dev.prepares == 0, why)
        case 10:
            require(lease.perform(.takeOver) == .requested, why)
            dev.rejectStop = true
            require(lease.perform(.automatic) == .restoreFailed && lease.active && exists, why)
            dev.rejectStop = false
            try lease.restore()
            require(dev.clears == 1, why)
        case 11:
            let invalidJournal = marker.appendingPathComponent("missing-parent")
            var missing = LidLease(device: dev, journal: invalidJournal, boot: epoch)
            require(missing.perform(cmd) == .rejected && dev.attempts == 0, why)
        case 12:
            require(lease.perform(.takeOver) == .requested, why)
            dev.rejectEnable = true
            require(lease.perform(.automatic) == .rejected && !lease.active && dev.clears == 1, why)
        case 13:
            try Data().write(to: marker)
            try lease.restore()
            require(dev.attempts == 0, why)
        default: exit(2)
        }
        require(!exists && !dev.disabled, "residual \(why)")
    }
    print("PASS faultInjection seed=20261230 cases=\(counts.reduce(0,+)) counts=\(counts) residualMarks=0")
}

private func renewAndQueue() throws {
    let dev = Device()
    var lease = LidLease(device: dev, journal: marker, boot: epoch)
    require(lease.perform(.takeOver) == .requested, "acquire")
    let reads = dev.reads
    for _ in 0..<1_000_000 {
        require(lease.perform(.renew) == .requested, "renew")
    }
    require(dev.prepares == 1 && dev.reads == reads && dev.renewals == 1_000_000 && dev.writes == 1, "acquisitions")
    try lease.restore()
    require(dev.clears == 1 && !exists, "clear")
    print("PASS renewLoop simulatedCalls=\(dev.renewals) prepare=\(dev.prepares) extraSensorReads=\(dev.reads-reads) clear=\(dev.clears)")
    var stream = Stream(seed: 1234)
    var queue = LidReplies()
    var sends = 0
    for _ in 0..<10000 {
        let size = stream.pick(20)+1
        var final = LidCommand.stop
        for _ in 0..<size {
            final = LidCommand(rawValue: UInt8(stream.pick(4)))!
            queue.sent(final); sends += 1
        }
        for i in 1...size {
            let visible = queue.acknowledged()
            require(visible == (i == size ? final : nil) && queue.waiting == (i != size), "ordering")
        }
        require(queue.acknowledged() == nil, "stale")
    }
    print("PASS replyQueue seed=1234 bursts=10000 sent=\(sends) leakedOldReplies=0")
}
