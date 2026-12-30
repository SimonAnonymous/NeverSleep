import Testing
@testable import WakeCore

@Test func screenAndLidKeepTheComputerRunningWithoutRewritingSavedChoices() {
    var p = Preferences()
    p.protections = [.disk]
    #expect(p.visibleProtections(lidOn: true) == [.system, .disk])
    #expect(!p.canToggle(.system, lidOn: true))
    #expect(p.visibleProtections(lidOn: false) == [.disk])
    p.protections = [.display, .disk]
    #expect(p.visibleProtections(lidOn: false) == Set(Kind.allCases))
    #expect(!p.canToggle(.system, lidOn: false))
    #expect(p.protections == [.display, .disk])
}

@Test func existingScreenOnlyPreferenceCanSwitchToScreenOff() {
    var p = Preferences()
    p.protections = [.display]
    #expect(p.canToggle(.display, lidOn: false))
    p.toggleProtection(.display, lidOn: false)
    #expect(p.protections == [.system])
    #expect(!p.canToggle(.system, lidOn: false))
}

@Test func allProtectionCombinationsShowActualEffectsAndKeepOneSelection() {
    for mask in 1...7 {
        for lid in [false, true] {
            var prefs = Preferences()
            prefs.protections = Set(Kind.allCases.enumerated().compactMap { mask & (1 << $0.offset) != 0 ? $0.element : nil })
            let visible = prefs.visibleProtections(lidOn: lid)
            #expect(visible.contains(.system) == (lid || mask & 3 != 0))
            #expect(visible.contains(.display) == (mask & 2 != 0))
            #expect(visible.contains(.disk) == (mask & 4 != 0))
            for kind in Kind.allCases {
                var changed = prefs
                changed.toggleProtection(kind, lidOn: lid)
                #expect(!changed.protections.isEmpty)
                if prefs.canToggle(kind, lidOn: lid) {
                    #expect(changed.visibleProtections(lidOn: lid).contains(kind) != visible.contains(kind))
                } else {
                    #expect(changed == prefs)
                }
            }
        }
    }
}
