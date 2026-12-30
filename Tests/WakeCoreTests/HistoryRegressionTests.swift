import Foundation
import Testing
@testable import WakeCore

@Test func laterBriefCloseKeepsLastConfirmedLidFailureWindow() throws {
    let t = Date(timeIntervalSince1970: 1_750_000_000)
    var history = LidHistory()
    history.begin(at: t)
    history.lid(true, context: "接电", at: t.addingTimeInterval(3))
    history.slept(at: t.addingTimeInterval(7), seconds: 22)
    history.lid(false, context: "接电", at: t.addingTimeInterval(30))
    history.lid(true, context: "接电", at: t.addingTimeInterval(600))
    history.lid(false, context: "接电", at: t.addingTimeInterval(601))
    let span = try #require(history.evidenceWindow(at: t.addingTimeInterval(604)))
    #expect(span.contains(t.addingTimeInterval(7)))
    #expect(span.duration <= 300)
    #expect(history.openAt == t.addingTimeInterval(601))
    history.slept(at: t.addingTimeInterval(710), seconds: 2)
    history.slept(at: t.addingTimeInterval(7), seconds: 22)
    history.finish("结束", at: t.addingTimeInterval(730))
    let latest = try #require(history.evidenceWindow(at: t.addingTimeInterval(1000)))
    #expect(latest.contains(t.addingTimeInterval(710)))
    #expect(!latest.contains(t.addingTimeInterval(7)))
    history.begin(at: t.addingTimeInterval(1100))
    #expect(history.sleepTime == nil)
}

@Test func updateRestartAndDarkWakeDoNotImplyFullSleep() {
    let t = "2026-12-30 19:35:25.309 Df "
    let restart = "logoutType:2 - Restart, subLogoutType:1 - SoftwareUpdate"
    let dark = "Entering DarkWake state due to 'Clamshell Sleep'"
    #expect(LidEvidence(t + "loginwindow[407:1] " + restart)?.kind == .updateRestart)
    #expect(LidEvidence(t + "powerd[348:1] " + dark)?.kind == .darkWake)
    #expect(LidEvidence(t + "kernel[0:1] PMRD: dark wake entry")?.kind == .darkWake)
    #expect(LidEvidence(t + "loginwindow[407:1] logoutType:2 - Restart") == nil)
    #expect(LidEvidence(t + "other[10:1] " + dark) == nil)
    #expect(LidEvidence(t + "other[10:1] " + restart) == nil)
}
