import Foundation
import Testing
@testable import WakeCore

private enum Fault: Error { case refused }

private final class Fake: AssertionDriver, LidDevice {
    var creates: [Kind] = []
    var releases: [UInt32] = []
    var changes: [Bool] = []
    var sleeps: Bool? = true
    var refuse: Kind?
    var stuck: UInt32?
    var restoreFails = false
    var changedWhileConnecting = false
    func prepareToEnable() { if changedWhileConnecting { sleeps = false } }

    func create(_ kind: Kind) throws -> UInt32 {
        if refuse == kind { throw Fault.refused }
        creates.append(kind)
        return UInt32(creates.count)
    }
    func release(_ id: UInt32) throws {
        if stuck == id { throw Fault.refused }
        releases.append(id)
    }
    func causesSleep() -> Bool? { sleeps }
    func setDisabled(_ disabled: Bool) throws {
        if !disabled && restoreFails { throw Fault.refused }
        changes.append(disabled)
        sleeps = !disabled
    }
}

@Test func twoHoursOfTicksArePure() throws {
    let start = Date(timeIntervalSince1970: 1000)
    let s = try #require(Session(now: start, until: start.addingTimeInterval(7200)))
    let fake = Fake()
    var assertions = Assertions(fake)
    try assertions.apply(Set(Kind.allCases))
    for second in 0..<7200 {
        let now = start.addingTimeInterval(Double(second))
        _ = s.countdown(at: now)
        try assertions.apply(Set(Kind.allCases))
    }
    #expect(fake.creates.count == 3)
    #expect(fake.releases.isEmpty)
    #expect(s.countdown(at: start) == "2:00:00")
    #expect(s.countdown(at: start.addingTimeInterval(7199.9)) == "00:01")
    #expect(s.expired(at: start.addingTimeInterval(7200)))
    #expect(s.countdown(at: start.addingTimeInterval(8000)) == "00:00")
    try assertions.apply([])
    try assertions.apply([])
    #expect(Set(fake.releases) == [1, 2, 3])
    #expect(assertions.released == 3)
}

@Test func diffAndReleaseFailure() throws {
    let f = Fake()
    var a = Assertions(f)
    try a.apply([.system, .display])
    try a.apply([.display, .disk])
    #expect(a.held == [.display: 2, .disk: 3])
    f.stuck = 2
    #expect(throws: Fault.self) { try a.apply([]) }
    #expect(a.held == [.display: 2])
    f.stuck = nil
    try a.apply([])
    #expect(f.releases == [1, 3, 2])
}

@Test func rollbackPartialRequest() {
    let fake = Fake()
    fake.refuse = .display
    var a = Assertions(fake)
    #expect(throws: Fault.self) { try a.apply(Set(Kind.allCases)) }
    #expect(a.held.isEmpty)
    #expect(fake.releases == [1])
}

@Test func deadlineAndRecovery() throws {
    let now = Date()
    #expect(Session(now: now, until: now) == nil)
    #expect(Session(now: now, until: now.addingTimeInterval(-1)) == nil)
    let session = try #require(Session(now: now, until: nil))
    #expect(!session.expired(at: .distantFuture))
    #expect(session.countdown(at: now) == "∞")
    let decoded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
    #expect(decoded == session)
}

@Test func batteryThreshold() throws {
    var settings = Preferences()
    let low = try #require(Battery(current: 19, maximum: 100, pluggedIn: false))
    #expect(low.shouldStop(settings))
    #expect(Battery(current: 19, maximum: 100, pluggedIn: true)?.shouldStop(settings) == false)
    #expect(Battery(current: 10, maximum: 50, pluggedIn: false)?.shouldStop(settings) == false)
    #expect(Battery(current: 1, maximum: 0, pluggedIn: false) == nil)
    #expect(Battery(current: 101, maximum: 100, pluggedIn: false) == nil)
    settings.lowBattery = false
    #expect(!low.shouldStop(settings))
}

@Test func damagedPreferences() {
    var p = Preferences()
    p.protections = []
    p.threshold = 105
    p.presets = [-1, 0, 5, 1, 5, 10081]
    p.normalize()
    #expect(p.protections == [.system])
    #expect(p.threshold == 95)
    #expect(p.presets == [1, 5])
}

@Test func diagnosticsFailClosed() {
    #expect(Health.parseCount("RootDomainUserClient = 1020\n") == 1020)
    #expect(Health.parseCount("Other = 123") == nil)
    #expect(Health.parseCount("RootDomainUserClient = -1") == nil)
    #expect(Health.parseCount("") == nil)
}

private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}

@Test func lidDeduplication() throws {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "same")
    for _ in 0..<100 {
        try lease.enable()
        try lease.enable()
        try lease.restore()
        try lease.restore()
    }
    #expect(fake.changes == Array(repeating: [true, false], count: 100).flatMap { $0 })
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func existingOverrideAndUnknownAreUntouched() throws {
    let fake = Fake()
    let file = temporaryFile()
    var lease = LidLease(device: fake, journal: file, boot: "same")
    for state in [false, nil] {
        fake.sleeps = state
        #expect(throws: (any Error).self) { try lease.enable() }
        try lease.restore()
    }
    #expect(fake.changes.isEmpty)
}

@Test func recoveryAfterCrash() throws {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var old = LidLease(device: fake, journal: file, boot: "first")
    try old.enable()
    fake.restoreFails = true
    #expect(throws: Fault.self) { try old.restore() }
    #expect(FileManager.default.fileExists(atPath: file.path))
    fake.restoreFails = false
    var restarted = LidLease(device: fake, journal: file, boot: "first")
    try restarted.restore()
    #expect(fake.changes == [true, false])
    try restarted.enable()
    var rebooted = LidLease(device: fake, journal: file, boot: "second")
    try rebooted.restore()
    #expect(fake.changes == [true, false, true])
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func concurrentLidChangeIsNeverClaimed() throws {
    let fake = Fake()
    fake.changedWhileConnecting = true
    let file = temporaryFile()
    var lease = LidLease(device: fake, journal: file, boot: "same")
    #expect(throws: (any Error).self) { try lease.enable() }
    try lease.restore()
    #expect(fake.changes.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}
