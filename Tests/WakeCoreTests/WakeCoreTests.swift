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
    var stale = false
    var refused = false
    var connects = 0
    var changedWhileConnecting = false
    func prepareToEnable() { connects += 1; if changedWhileConnecting { sleeps = false } }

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
    var renewFails = false
    var renewals = 0
    func renew() throws {
        renewals += 1
        if renewFails { throw Fault.refused }
        try setDisabled(true)
    }
    func setDisabled(_ disabled: Bool) throws {
        if refused || (!disabled && restoreFails) { throw Fault.refused }
        changes.append(disabled)
        if !stale { sleeps = !disabled }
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

@Test func missingLidSensorNeverWrites() throws {
    let fake = Fake()
    let file = temporaryFile()
    var lease = LidLease(device: fake, journal: file, boot: "same")
    fake.sleeps = nil
    #expect(lease.perform(.automatic) == .unavailable)
    #expect(lease.perform(.takeOver) == .unavailable)
    try lease.restore()
    #expect(fake.connects == 0)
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
@Test func existingSystemPolicyCanBeFollowedWithoutOwningIt() throws {
    let fake = Fake()
    fake.sleeps = false
    let file = temporaryFile()
    var lease = LidLease(device: fake, journal: file, boot: "same")
    try lease.enable()
    #expect(lease.status == .following)
    #expect(lease.status.enabled)
    #expect(!lease.active)
    #expect(fake.connects == 0)
    #expect(fake.changes.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try lease.restore()
    #expect(fake.changes.isEmpty)
}

@Test func activeTakeoverWorksWithExistingNoAndStaleSnapshot() {
    let fake = Fake()
    fake.sleeps = false
    fake.stale = true
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.automatic) == .following)
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.active)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(fake.changes == [true])
    #expect(lease.perform(.stop) == .off)
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes == [true, false])
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func automaticFollowsPolicyTransitionOnce() {
    let fake = Fake()
    fake.sleeps = false
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.automatic) == .following)
    fake.sleeps = true
    for _ in 0..<30 { #expect(lease.perform(.automatic) == .requested) }
    #expect(fake.connects == 1)
    #expect(fake.changes == [true])
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes == [true, false])
}

@Test func staleYesDoesNotUndoAcceptedRequest() {
    let fake = Fake()
    fake.stale = true
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.automatic) == .snapshotPending)
    #expect(fake.changes == [true])
    fake.restoreFails = true
    #expect(lease.perform(.stop) == .restoreFailed)
    #expect(lease.active)
    fake.restoreFails = false
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes == [true, false])
}

@Test func rejectedRequestLeavesNoMarker() {
    let fake = Fake()
    fake.refused = true
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.takeOver) == .rejected)
    #expect(!lease.active)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes.isEmpty)
}

@Test func physicalTrialDistinguishesSleepAndShortCloses() {
    var trial = LidTrial()
    func sample(_ time: Double, awake: Double? = nil) -> LidTrial.Sample {
        .init(elapsed: time, awake: awake ?? time)
    }
    #expect(trial.update(closed: false, at: sample(0)) == nil)
    #expect(trial.update(closed: true, at: sample(1)) == nil)
    #expect(trial.update(closed: false, at: sample(4)) == .tooShort)
    #expect(trial.update(closed: true, at: sample(6)) == nil)
    #expect(trial.update(closed: true, at: sample(11)) == nil)
    #expect(trial.update(closed: false, at: sample(17)) == .noSleepObserved(seconds: 11))
    #expect(trial.update(closed: true, at: sample(25)) == nil)
    trial.sleep()
    #expect(trial.update(closed: false, at: sample(45)) == .slept)
    #expect(trial.update(closed: true, at: sample(50)) == nil)
    #expect(trial.update(closed: false, at: sample(80, awake: 60)) == .slept)
}

@Test func lastInputAfterPowerdResetRenewsBeforeClose() {
    // Relative times of the last input burst, powerd clearing the bit, and lid close.
    var gate = LidRefresh()
    #expect(gate.due(at: 0, idle: 0) == false)
    #expect(gate.due(at: 0.2, idle: 0.2) == false)
    #expect(gate.due(at: 0.5, idle: 0.5) == true)
    #expect(gate.due(at: 1.15, idle: 1.15) == false)
    for n in 2...7200 { #expect(gate.due(at: Double(n), idle: Double(n)) == false) }
}

@Test func inputBurstsAndSystemEventsAreCoalesced() {
    var ramp = LidRefresh()
    for n in 0...20 { #expect(ramp.due(at: Double(n) / 10, idle: 0) == false) }
    ramp.changed(at: 2.05)
    ramp.changed(at: 2.1)
    #expect(ramp.due(at: 2.3, idle: 0.3) == false)
    #expect(ramp.due(at: 2.6, idle: 0.6) == true)
    #expect(ramp.due(at: 3.2, idle: 1.2) == false)
}

@Test func renewIsRestrictedToLiveExplicitTakeover() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.renew) == .off)
    #expect(lease.perform(.automatic) == .requested)
    #expect(lease.perform(.renew) == .requested)
    #expect(fake.changes == [true])
    #expect(lease.perform(.stop) == .off)
    #expect(lease.perform(.takeOver) == .requested)
    fake.sleeps = true
    #expect(lease.perform(.renew) == .requested)
    #expect(fake.sleeps == false)
    #expect(fake.connects == 2)
    fake.renewFails = true
    #expect(lease.perform(.renew) == .renewalFailed)
    #expect(!lease.active)
    #expect(lease.perform(.renew) == .off)
    #expect(fake.changes == [true, false, true, true, false])
}

@Test func kernelEvidenceRecoversMissedNotification() {
    let sample = SleepEvidence(sleep: 197.510, wake: 211.722, reason: "Clamshell Sleep")
    #expect(sample.lidSleep(since: 81) == 14)
    #expect(sample.lidSleep(since: 243) == nil)
    #expect(SleepEvidence(sleep: 1, wake: 3, reason: "Software Sleep").lidSleep(since: 0) == nil)
    #expect(SleepEvidence(sleep: 3, wake: 1, reason: "Clamshell Sleep").lidSleep(since: 0) == nil)
}

@Test func hiddenCountdownDoesNotNeedATicker() {
    var prefs = Preferences()
    #expect(prefs.needsClock(panelVisible: false))
    prefs.showMenuTime = false
    #expect(!prefs.needsClock(panelVisible: false))
    #expect(prefs.needsClock(panelVisible: true))
    prefs.showDock = true
    #expect(prefs.needsClock(panelVisible: false))
    prefs.showDockTime = false
    #expect(!prefs.needsClock(panelVisible: false))
}

@Test func adaptiveChecksNeverMissTheFirstPauseAfterLongIdle() {
    // Sweep all possible phases of a final input after the slowest sample.
    // Allow the full 25 ms scheduling tolerance on every step.
    for ms in 0...725 {
        var gate = LidRefresh()
        var now = Double(ms) / 1000
        var sends = 0
        while now < 1.15 {
            if gate.due(at: now, idle: now) { sends += 1 }
            now += LidRefresh.samplingDelay(idle: now) + 0.025
        }
        #expect(sends == 1)
    }
}

@Test func idleBackoffDoesNotSuppressFreshChanges() {
    #expect(LidRefresh.samplingDelay(idle: 300) > LidRefresh.fastSample)
    #expect(LidRefresh.samplingDelay(idle: 0.20) == LidRefresh.fastSample)
    #expect(LidRefresh.samplingDelay(idle: nil) == LidRefresh.fastSample)
    #expect(LidRefresh.samplingDelay(idle: .nan) == LidRefresh.fastSample)
    var gate = LidRefresh()
    gate.changed(at: 200)
    #expect(gate.due(at: 200.375, idle: 500) == true)
    gate.changed(at: 200.4)
    #expect(gate.due(at: 200.775, idle: 500) == false)
    #expect(gate.due(at: 200.935, idle: 500) == true)
    #expect(gate.due(at: 400, idle: 700) == false)
}

@Test func notificationPermissionDoesNotImplyConsent() throws {
    var prefs = Preferences()
    for state: NoticePermission in [.unknown, .blocked, .unavailable] {
        prefs.selectReminder(.system, permission: state)
        #expect(prefs.notify == false)
        #expect(prefs.reminderRoute == .off)
    }
    prefs.selectReminder(.system, permission: .allowed)
    #expect(prefs.notify)
    #expect(prefs.reminderRoute == .system)
    prefs.selectReminder(.off, permission: .allowed)
    #expect(prefs.reminderRoute == .off)
}

@Test func menuFallbackIsExplicitAndSurvivesFailedRetry() {
    var prefs = Preferences()
    prefs.selectReminder(.menu, permission: .unavailable)
    #expect(!prefs.notify)
    #expect(prefs.reminderRoute == .menu)
    prefs.selectReminder(.system, permission: .blocked)
    #expect(prefs.reminderRoute == .menu)
    prefs.selectReminder(.system, permission: .allowed)
    #expect(prefs.reminderRoute == .system)
    #expect(prefs.menuReminder == nil)
}

@Test func settingsFrom110RemainReadable() throws {
    var prefs = Preferences()
    prefs.showDock = true
    prefs.threshold = 35
    prefs.presets = [35, 70]
    let data = try JSONEncoder().encode(prefs)
    #expect(!String(decoding: data, as: UTF8.self).contains("menuReminder"))
    let saved = try JSONDecoder().decode(Preferences.self, from: data)
    #expect(saved == prefs)
}

@Test func lidChoiceIsExplicitAndCompatibleWithOlderPreferences() throws {
    var prefs = Preferences()
    let data = try JSONEncoder().encode(prefs)
    #expect(!String(decoding: data, as: UTF8.self).contains("preferSystemLid"))
    let previous = try JSONDecoder().decode(Preferences.self, from: data)
    #expect(previous.lidCommand == .takeOver)
    prefs.preferSystemLid = true
    let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
    #expect(restored.lidCommand == .automatic)
    #expect(restored.threshold == previous.threshold && restored.lowBattery)
}

@Test func switchingFromTakeoverReleasesBeforeFollowing() {
    let fake = Fake()
    fake.sleeps = false
    fake.stale = true
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.perform(.automatic) == .following)
    #expect(!lease.active)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(lease.perform(.renew) == .following)
    #expect(fake.changes == [true, false])
}

@Test func automaticWithOwnedRequestCanBePromoted() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.automatic) == .requested)
    #expect(!lease.canRenew)
    fake.sleeps = true  // The shared policy was cleared before the mode switch.
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.canRenew)
    #expect(fake.sleeps == false)
    #expect(fake.renewals == 1)
    #expect(lease.perform(.takeOver) == .requested)
    #expect(fake.renewals == 1)
    #expect(lease.perform(.renew) == .requested)
    #expect(fake.changes == [true, true, true])
    #expect(fake.connects == 1)
    #expect(lease.perform(.stop) == .off)
    #expect(!lease.canRenew)
}

@Test func automaticRechecksOwnedRequestWithoutStartingPeriodicRenewal() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.automatic) == .requested)
    fake.sleeps = true
    for _ in 0..<300 { #expect(lease.perform(.automatic) == .requested) }
    #expect(fake.sleeps == false)
    #expect(fake.renewals == 1)
    #expect(!lease.canRenew)
    #expect(lease.perform(.renew) == .requested)
    fake.sleeps = nil
    #expect(lease.perform(.automatic) == .snapshotPending)
    #expect(lease.active)
    #expect(fake.connects == 1)
    #expect(fake.renewals == 1)
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes == [true, true, false])
}

@Test func failedPolicyRecheckAndPromotionWithdrawTheOwnedRequest() {
    for command in [LidCommand.automatic, .takeOver] {
        for failRestore in [false, true] {
            let fake = Fake()
            let file = temporaryFile()
            defer { try? FileManager.default.removeItem(at: file) }
            var lease = LidLease(device: fake, journal: file, boot: "test")
            #expect(lease.perform(.automatic) == .requested)
            fake.sleeps = true
            fake.renewFails = true
            fake.restoreFails = failRestore
            #expect(lease.perform(command) == (failRestore ? .restoreFailed : .renewalFailed))
            #expect(!lease.canRenew)
            #expect(lease.active == failRestore)
            #expect(FileManager.default.fileExists(atPath: file.path) == failRestore)
            fake.restoreFails = false
            #expect(lease.perform(.stop) == .off)
            #expect(fake.changes == [true, false])
            #expect(fake.connects == 1)
            #expect(fake.renewals == 1)
        }
    }
}

@Test func failedStopBlocksAllRenewalsUntilCleanupSucceeds() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.canRenew)
    fake.restoreFails = true
    #expect(lease.perform(.stop) == .restoreFailed)
    #expect(lease.active)
    #expect(!lease.canRenew)
    fake.restoreFails = false
    for command in [LidCommand.renew, .automatic, .takeOver] {
        #expect(lease.perform(command) == .restoreFailed)
    }
    #expect(fake.renewals == 0)
    #expect(fake.changes == [true])
    #expect(lease.perform(.stop) == .off)
    #expect(!lease.canRenew)
    #expect(fake.changes == [true, false])
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func oneHundredRoundTripsKeepOnlyTheCurrentMode() {
    let fake = Fake()
    fake.sleeps = false
    fake.stale = true
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    for _ in 0..<100 {
        for _ in 0..<2 { #expect(lease.perform(.automatic) == .following) }
        for _ in 0..<2 { #expect(lease.perform(.takeOver) == .requested) }
        #expect(lease.perform(.automatic) == .following)
        #expect(lease.perform(.renew) == .following)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes == Array(repeating: [true, false], count: 100).flatMap { $0 })
}

@Test func switchingModesWhenAutomaticAlsoNeedsAnAssertion() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.perform(.automatic) == .requested)
    #expect(lease.active)
    let before = fake.changes
    #expect(lease.perform(.renew) == .requested)
    #expect(fake.changes == before)
    #expect(lease.perform(.takeOver) == .requested)
    #expect(lease.perform(.renew) == .requested)
    #expect(fake.changes == before + [true, true])
    #expect(lease.perform(.stop) == .off)
}

@Test func failedWithdrawalDoesNotPretendTheNewModeWasApplied() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    #expect(lease.perform(.takeOver) == .requested)
    fake.restoreFails = true
    #expect(lease.perform(.automatic) == .restoreFailed)
    #expect(lease.active)
    #expect(FileManager.default.fileExists(atPath: file.path))
    fake.restoreFails = false
    #expect(lease.perform(.stop) == .off)
    #expect(!lease.active)
}

@Test func latestModeOrStopSupersedesRenewalInFlight() {
    var replies = LidReplies()
    for next in [LidCommand.automatic, .stop] {
        replies.sent(.renew)
        replies.sent(next)
        #expect(replies.acknowledged() == nil)
        #expect(replies.waiting)
        #expect(replies.acknowledged() == next)
        #expect(!replies.waiting)
        #expect(replies.acknowledged() == nil)
    }
    replies.sent(.takeOver)
    replies.sent(.stop)
    #expect(replies.acknowledged() == nil)
    #expect(replies.acknowledged() == .stop)
}

@Test func explicitTakeoverContinuesAcrossEveryPowerAndLidState() {
    for active in [false, true] {
        for closed in [false, true] {
            for battery in [false, true] {
                var policy = LidMaintenance()
                policy.takeover = active
                policy.closed = closed
                policy.onBattery = battery
                #expect(policy.maintain == active)
            }
        }
    }
    #expect(!LidMaintenance.usesBattery(.unknown))
    #expect(!LidMaintenance.usesBattery(.noBattery))
    #expect(!LidMaintenance.usesBattery(nil))
}

@Test func batteryCutoffIsIndependentOfLidPolicy() throws {
    let low = try #require(Battery(current: 19, maximum: 100, pluggedIn: false))
    let ac = try #require(Battery(current: 19, maximum: 100, pluggedIn: true))
    var prefs = Preferences()
    #expect(LidMaintenance.usesBattery(.battery(low)))
    #expect(!LidMaintenance.usesBattery(.battery(ac)))
    #expect(low.shouldStop(prefs))
    #expect(!ac.shouldStop(prefs))
    prefs.lowBattery = false
    #expect(!low.shouldStop(prefs))
    #expect(LidMaintenance.usesBattery(.battery(low)))
}

@Test func threeMinutesOnBatteryKeepOneAcquisitionAndStopOnModeChange() {
    let fake = Fake()
    fake.sleeps = false
    fake.stale = true
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    var policy = LidMaintenance()
    policy.takeover = true
    policy.closed = true
    policy.onBattery = true
    #expect(lease.perform(.takeOver) == .requested)
    let ticks = Int(180 / LidMaintenance.interval)
    for _ in 0..<ticks where policy.maintain {
        #expect(lease.perform(.renew) == .requested)
    }
    #expect(fake.connects == 1)
    #expect(fake.changes.count == ticks + 1)
    #expect(lease.perform(.automatic) == .following)
    policy.takeover = false
    #expect(!policy.maintain)
    #expect(lease.perform(.renew) == .following)
    #expect(fake.changes.count == ticks + 2)
    #expect(fake.changes.last == false)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func explicitMaintenanceSurvivesOpenCloseAndPowerTransitions() {
    let fake = Fake()
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var lease = LidLease(device: fake, journal: file, boot: "test")
    var policy = LidMaintenance()
    var schedule = RenewalSchedule()
    policy.takeover = true
    #expect(lease.perform(.takeOver) == .requested)
    var count = 0, batteryClosed = 0
    for second in 1...480 {
        policy.closed = second > 120 && second <= 360
        policy.onBattery = second <= 240
        if policy.maintain && schedule.accept(.periodic, at: Double(second)) {
            #expect(lease.perform(.renew) == .requested)
            count += 1
            if policy.batteryClosed { batteryClosed += 1 }
        }
    }
    #expect(count == 480)
    #expect(batteryClosed == 120)
    #expect(fake.connects == 1)
    #expect(lease.perform(.stop) == .off)
    #expect(fake.changes.count == 482)
    #expect(lease.perform(.renew) == .off)
    #expect(fake.changes.count == 482)
}

@Test func adjacentRenewalsDoNotBurstOrBackfill() {
    var schedule = RenewalSchedule()
    #expect(schedule.accept(.periodic, at: 1) == true)
    #expect(schedule.accept(.lid, at: 1.03) == false)
    #expect(schedule.accept(.power, at: 1.07) == false)
    #expect(schedule.accept(.activity, at: 1.4) == true)
    #expect(schedule.accept(.environment, at: 1.5) == false)
    #expect(schedule.accept(.periodic, at: 100) == true)
    #expect(schedule.accept(.periodic, at: 100) == false)
}

@Test func helperReceiptSeparatesNoCallSuccessAndKernelError() {
    for code: Int32? in [nil, 0, Int32(bitPattern: 0xe00002c7), Int32.min, Int32.max] {
        let value = LidReceipt(.requested, code: code)
        #expect(value.bytes.count == LidReceipt.length)
        #expect(LidReceipt(bytes: value.bytes) == value)
    }
    #expect(LidReceipt(bytes: [1]) == nil)
    #expect(LidReceipt(bytes: [255,1,0,0,0,0]) == nil)
    #expect(LidReceipt(bytes: [1,3,0,0,0,0]) == nil)
}

@Test func historyKeepsUsefulEventsAfterManyTicksAndAfterStop() {
    var h = LidHistory()
    let origin = Date(timeIntervalSince1970: 100)
    h.begin(at: origin)
    let receipt = LidReceipt(.requested, code: 0)
    for i in 0..<7200 {
        h.response(receipt, to: .renew, cause: .periodic, context: "开盖", at: origin.addingTimeInterval(Double(i)))
    }
    #expect(h.events.count == 2)
    #expect(h.lastSuccess?.time == origin.addingTimeInterval(7199))
    h.lid(true, context: "电池", at: origin.addingTimeInterval(7200))
    h.response(receipt, to: .renew, cause: .lid, context: "合盖", at: origin.addingTimeInterval(7201))
    h.slept(at: origin.addingTimeInterval(7300), seconds: 27)
    h.finish("定时结束", at: origin.addingTimeInterval(8000))
    h.response(LidReceipt(.off, code: 0), to: .stop, cause: nil, context: "开盖")
    #expect(h.events.contains { $0.text.contains("合盖前最后成功") && $0.time == origin.addingTimeInterval(7199) })
    #expect(h.events.contains { $0.text.contains("27 秒") })
    #expect(h.lastSuccess?.time == origin.addingTimeInterval(7201))
    let span = h.evidenceWindow(at: origin.addingTimeInterval(9000))
    #expect(span?.duration == 300)
    #expect(span?.end == origin.addingTimeInterval(7310))
    for i in 0..<256 { h.record("变更 \(i)") }
    #expect(h.events.count == LidHistory.capacity)
    h.begin(at: Date())
    #expect(h.sleepTime == nil && h.lastSuccess == nil && h.events.count == 1)
}

@Test func systemLogParserOnlyReturnsWhitelistedPowerEvents() {
    let t = "2026-01-02 03:04:05.678 Df "
    #expect(LidEvidence(t + "powerd[1:2] EvaluateClamshell. Disable :  0 because {other}")?.kind == .cleared)
    #expect(LidEvidence(t + "powerd[1:2] EvaluateClamshell. Disable :  1 because {other}")?.kind == .applied)
    #expect(LidEvidence(t + "powerd[1:2] Entering Sleep state due to 'Clamshell Sleep'")?.kind == .slept)
    #expect(LidEvidence(t + "loginwindow[1:a] closed=1, shouldSleepWhenClosed=1")?.kind == .closedSleep)
    #expect(LidEvidence(t + "loginwindow[1:a] closed=1, shouldSleepWhenClosed=0")?.kind == .closedAllow)
    #expect(LidEvidence(t + "loginwindow[1:a] closed=0, shouldSleepWhenClosed=0")?.kind == .opened)
    #expect(LidEvidence(t + "powerd[1:2] Received kIOMessageSystemWillSleep")?.kind == .willSleep)
    #expect(LidEvidence(t + "powerd[1:2] system process unrelated message") == nil)
    #expect(LidEvidence(t + "other[1:2] Entering Sleep state due to 'Clamshell Sleep'") == nil)
}

@Test func unconfirmedOrFailedWriteDoesNotCountAsSuccess() {
    var h = LidHistory()
    h.begin(at: Date())
    h.response(LidReceipt(.following), to: .automatic, cause: nil, context: "开盖")
    #expect(h.lastSuccess == nil)
    h.response(LidReceipt(.renewalFailed, code: Int32(bitPattern: 0xe00002c7)), to: .renew, cause: .periodic, context: "合盖")
    #expect(h.lastSuccess == nil)
    #expect(h.events.last?.text.contains("0xE00002C7") == true)
}

@Test func newSleepPolicyMayFollowAnOrdinaryWriteImmediatelyButCannotLoop() {
    var schedule = RenewalSchedule()
    #expect(schedule.accept(.periodic, at: 101) == true)
    #expect(schedule.accept(.policy, at: 101.133) == true)
    #expect(schedule.accept(.policy, at: 101.134) == false)
    #expect(schedule.accept(.lid, at: 101.15) == false)
    #expect(schedule.accept(.policy, at: 101.5) == false)
    #expect(schedule.accept(.periodic, at: 102.14) == true)
    #expect(schedule.accept(.policy, at: 102.15) == true)
}

@Test func aSkippedRenewalIsNotASuccess() {
    var history = LidHistory()
    history.begin(at: Date())
    history.response(LidReceipt(.requested), to: .renew, cause: .periodic, context: "开盖")
    #expect(history.lastSuccess == nil)
    #expect(!history.events.last!.text.contains("已接受"))
}
