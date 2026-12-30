import AppKit
import WakeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var popover: NSPopover?
    private var anchor: MenuBarAnchor?
    private let model: Model = {
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui"), let sandbox = UserDefaults(suiteName: "io.github.SimonAnonymous.NeverSleep.UITest") {
            sandbox.removePersistentDomain(forName: "io.github.SimonAnonymous.NeverSleep.UITest")
            return Model(defaults: sandbox, recoverLid: false)
        }
        #endif
        return Model()
    }()
    private let settings = SettingsBridge()
    private var lastDock: Bool?
    private var lastActive: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui") {
            if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
            if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        }
        #endif
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        model.render = { [weak self] in self?.render() }
        NSWorkspace.shared.notificationCenter.addObserver(
            model, selector: #selector(Model.reconcile), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            model, selector: #selector(Model.reconcile), name: .NSSystemClockDidChange, object: nil)
        render()
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui") {
            if CommandLine.arguments.contains("--profile-ui") { profileUI() }
            else { checkUI() }
        }
        #endif
    }

    private func render() {
        let active = model.session != nil
        if lastDock != model.prefs.showDock {
            lastDock = model.prefs.showDock
            NSApp.setActivationPolicy(model.prefs.showDock ? .regular : .accessory)
        }
        if lastActive != active {
            lastActive = active
            let image = NSImage(systemSymbolName: active ? "sun.max.fill" : "moon.zzz",
                                accessibilityDescription: "NeverSleep")
            image?.isTemplate = true
            item.button?.image = image
            item.button?.toolTip = active ? "正在保持唤醒" : "NeverSleep"
        }
        let countdown = model.session?.deadline != nil
        let counter = countdown && model.prefs.showMenuTime ? " " + model.time : ""
        let title = model.menuReminderText.map { " " + $0 } ?? counter
        if item.button?.title != title { item.button?.title = title }
        let badge = model.prefs.showDock && model.prefs.showDockTime && active ? model.time : nil
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
    }

    @objc private func togglePanel() {
        if let popover, popover.isShown { popover.performClose(nil); return }
        guard let button = item.button, button.window != nil else { return }
        model.reconcile()
        model.panelVisible = true
        let popover = NSPopover()
        self.popover = popover
        popover.delegate = self
        popover.animates = false
        let panel = Panel(model: model, settings: { [weak self] in self?.openSettings() })
        let host = NSViewController()
        host.view = panel
        host.preferredContentSize = panel.frame.size
        panel.resized = { [weak popover, weak host] size in
            // AppKit uses the controller's preferred size on later layout passes.
            // Updating only the popover can clip the mode chooser or the end button.
            if host?.preferredContentSize != size { host?.preferredContentSize = size }
            if popover?.contentSize != size { popover?.contentSize = size }
        }
        popover.contentViewController = host
        popover.behavior = .transient
        NSApp.activate(ignoringOtherApps: true)
        popover.appearance = NSApp.effectiveAppearance
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if popover.isShown {
            anchor = MenuBarAnchor(button: button, popover: popover)
        } else {
            model.panelVisible = false
            self.popover = nil
        }
    }

    private func openSettings() {
        popover?.performClose(nil)
        settings.open(model)
    }

    func popoverDidClose(_ note: Notification) {
        guard let closed = note.object as? NSPopover, closed === popover else { return }
        anchor = nil
        model.panelVisible = false
        closed.contentViewController = nil
        popover = nil
    }

    func applicationDidBecomeActive(_ notification: Notification) { model.refreshLogin() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { togglePanel() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        settings.close()
        model.stop(quitting: true)
    }

    #if DEBUG
    private func profileUI() {
        Task {
            while model.checking { try? await Task.sleep(for: .milliseconds(25)) }
            if !model.prefs.protections.contains(.disk) { model.toggle(.disk) }
            model.start(until: nil)
            model.setLid(.takeOver)
            try? await Task.sleep(for: .seconds(1))
            for _ in 0..<3 {
                togglePanel()
                try? await Task.sleep(for: .milliseconds(500))
                openSettings()
                try? await Task.sleep(for: .milliseconds(500))
                settings.close()
                try? await Task.sleep(for: .milliseconds(500))
            }
            print("closed:", !settings.visible, popover == nil)
            try? await Task.sleep(for: .seconds(65))
            print("active:", model.totals, "renewed:", model.renewalCount)
            NSApp.terminate(nil)
        }
    }

    /// Exercise AppKit controls and the real pipe against the simulated lid device.
    private func exerciseSwitches(in view: NSView) async -> Bool {
        func button(_ title: String) -> CommandButton? {
            view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == title }
        }
        func press(_ title: String) -> Bool {
            guard let item = button(title), item.isEnabled else { return false }
            item.performClick(nil)
            return true
        }
        func waitFor(_ mode: LidMode?) async -> Bool {
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(20))
                if !model.lidBusy && model.lidMode == mode && model.lidOn == (mode != nil) {
                    return mode == nil || button("切换模式") != nil
                }
            }
            return false
        }
        func choices(_ current: LidMode?) -> Bool {
            let controls = ["主动接管", "自动跟随", "取消"].compactMap(button)
            guard controls.count == 3, controls.allSatisfy({ $0.isEnabled }) else { return false }
            let values = controls.map { $0.accessibilityValue() as? String }
            return values[0] == (current == .takeOver ? "当前模式" : "可选择")
                && values[1] == (current == .automatic ? "当前模式" : "可选择")
                && controls[0].frame.maxX < controls[1].frame.minX
                && controls[1].frame.maxX < controls[2].frame.minX
        }
        func toggle() -> Bool {
            guard let item = view.subviews.compactMap({ $0 as? LidSwitch }).first, item.isEnabled else { return false }
            item.performClick(nil)
            return true
        }

        model.start(until: nil)
        defer { model.stop() }
        let session = model.session
        try? await Task.sleep(for: .milliseconds(100))
        guard toggle(), choices(nil), press("取消"), !model.lidOn, !model.lidBusy,
              toggle(), press("自动跟随"), await waitFor(.automatic) else { return false }
        for index in 0..<8 {
            guard press("切换模式"), choices(.automatic) else { return false }
            if index == 0 {
                snapshotView(view, "switch-following")
                guard press("取消"), model.lidMode == .automatic, !model.lidBusy,
                      press("切换模式"), press("自动跟随"), !model.lidBusy,
                      press("切换模式"), choices(.automatic) else { return false }
            }
            guard let takeover = button("主动接管") else { return false }
            takeover.performClick(nil)
            // Repeat a queued click on the old control before the helper replies.
            takeover.performClick(nil)
            guard await waitFor(.takeOver), press("切换模式"), choices(.takeOver) else { return false }
            if index == 0 {
                snapshotView(view, "switch-takeover")
                guard press("取消"), model.lidMode == .takeOver, !model.lidBusy,
                      press("切换模式"), press("主动接管"), !model.lidBusy,
                      press("切换模式"), choices(.takeOver) else { return false }
            }
            guard press("自动跟随"), await waitFor(.automatic), model.lidStatus == .following,
                  model.session == session, model.totals.2 == 3 else { return false }
        }
        guard toggle(), await waitFor(nil), toggle(), choices(nil), press("主动接管") else { return false }
        model.stop()
        return await waitFor(nil) && model.session == nil && model.totals.2 == 0
    }

    /// Deliver a policy change synchronously before the previous reply can be read.
    private func exercisePolicyReplay() async -> Bool {
        model.start(until: nil)
        defer { model.stop() }
        model.setLid(.automatic)
        model.simulateLid(closed: false, onBattery: false)
        model.simulatePolicy(false)
        model.simulatePolicy(true)
        for _ in 0..<100 where model.lidBusy { try? await Task.sleep(for: .milliseconds(15)) }
        func rechecks() -> Int {
            model.history.events.filter { $0.text.contains("复核自动跟随策略") }.count
        }
        guard model.lidStatus == .following, rechecks() == 1 else { return false }
        for _ in 0..<100 { model.simulatePolicy(true) }
        guard rechecks() == 1 else { return false }
        model.simulatePolicy(false)
        model.setLid(.takeOver)
        model.simulatePolicy(true)
        for _ in 0..<20 where model.renewalCount == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        guard model.lidMode == .takeOver, model.renewalCount == 1,
              model.history.lastSuccess?.text.contains("策略变化") == true else { return false }
        model.setLid(.automatic)
        model.simulatePolicy(false)
        model.simulatePolicy(true)
        model.simulatePolicy(false)
        for _ in 0..<100 where model.lidBusy { try? await Task.sleep(for: .milliseconds(15)) }
        return model.lidStatus == .following && rechecks() == 1
    }

    private func exerciseBattery() async -> Bool {
        let original = model.prefs.lowBattery
        model.prefs.lowBattery = false
        defer { model.stop(); model.prefs.lowBattery = original }
        model.start(until: nil)
        model.setLid(.takeOver)
        try? await Task.sleep(for: .milliseconds(350))
        guard model.lidOn, model.battery != nil else { return false }
        // Four phases must all renew. Only the closed-on-battery phase
        // contributes to the battery subcounter. Repeated state reports must
        // not create extra timers.
        for (closed, battery) in [(false, true), (true, true), (true, false), (false, false)] {
            model.simulateLid(closed: closed, onBattery: battery)
            try? await Task.sleep(for: .milliseconds(250))
            let before = model.renewalCount
            let subset = model.batteryRenewalCount
            try? await Task.sleep(for: .milliseconds(2250))
            let delta = model.renewalCount - before
            let tracked = model.batteryRenewalCount - subset
            print("phase:", closed ? "closed" : "open", battery ? "battery" : "AC", "receipts:", delta, "subset:", tracked)
            guard delta >= 2, tracked == (closed && battery ? delta : 0) else { return false }
        }
        guard model.history.lastSuccess != nil else { return false }
        model.setLid(.automatic)
        try? await Task.sleep(for: .milliseconds(350))
        let stopped = model.renewalCount
        try? await Task.sleep(for: .milliseconds(1300))
        return model.lidMode == .automatic && model.renewalCount == stopped
    }

    /// Move only the test app's own status window, leaving the user's item order intact.
    private func exerciseAnchor(_ shown: NSPopover, host: NSViewController) async -> Bool {
        guard let button = item.button, let window = button.window, let screen = window.screen,
              let panel = host.view.window else { return false }
        let origin = window.frame.origin
        let title = button.title
        defer {
            button.title = title
            window.setFrameOrigin(origin)
        }
        let target = screen.frame.minX + screen.frame.width * (origin.x > screen.frame.midX ? 0.32 : 0.68)
        window.setFrameOrigin(NSPoint(x: target, y: origin.y))
        try? await Task.sleep(for: .milliseconds(200))
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let offset = abs(panel.frame.midX - icon.midX)
        print("anchor shift:", abs(window.frame.minX - origin.x), "error:", offset)
        let moved = abs(window.frame.minX - origin.x) > 100 && offset <= 1
        window.setFrameOrigin(origin)
        try? await Task.sleep(for: .milliseconds(180))
        button.title = " 01:23:45"
        try? await Task.sleep(for: .milliseconds(250))
        let expanded = button.bounds.width > icon.width && shown.positioningRect == button.bounds
        button.title = title
        try? await Task.sleep(for: .milliseconds(250))
        let restored = shown.positioningRect == button.bounds && button.bounds.width == icon.width
        print("anchor resize:", expanded, restored)
        return moved && expanded && restored && popover === shown && shown.isShown &&
            shown.contentViewController === host && host.view.window === panel && model.panelVisible
    }

    private func checkChargeLabel(_ view: NSView) -> Bool {
        guard case .battery(let reading) = model.battery else { return model.battery == .noBattery }
        let labels = view.subviews.compactMap { $0 as? NSTextField }
        guard let label = labels.first(where: { $0.stringValue == "剩余电量：\(reading.percent)%" }) else { return false }
        return label.alignment == .right && label.intrinsicContentSize.width <= label.frame.width &&
            !view.subviews.contains { $0 is NSImageView }
    }

    private func checkUI() {
        Task {
            try? await Task.sleep(for: .seconds(1))
            togglePanel()
            try? await Task.sleep(for: .milliseconds(500))
            guard let popover, let host = popover.contentViewController else { NSApp.terminate(nil); return }
            snapshotView(host.view, "idle")
            print("status item:", item.isVisible, "popover:", popover.isShown, "size:", host.view.bounds)
            print("anchor follow:", await exerciseAnchor(popover, host: host))
            for mode in 1...2 {
                model.mode = mode
                try? await Task.sleep(for: .milliseconds(220))
                snapshotView(host.view, "mode-\(mode)")
            }
            model.mode = 0
            if !model.prefs.protections.contains(.disk) { model.toggle(.disk) }
            model.start(until: Date().addingTimeInterval(6))
            try? await Task.sleep(for: .seconds(1))
            print("running:", model.totals, "battery:", model.battery != nil, "health:", model.count ?? -1)
            snapshotView(host.view, "active")
            print("charge label:", checkChargeLabel(host.view))
            model.authorizationResult(.unavailable, requested: true)
            print("notification isolated:", !model.prefs.notify && model.message == nil && model.lidWarning == nil)
            let toggle = host.view.subviews.compactMap { $0 as? LidSwitch }.first
            toggle?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(120))
            snapshotView(host.view, "choose-lid")
            print("lid choice:", host.view.subviews.contains { ($0 as? CommandButton)?.title == "主动接管" })
            host.view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == "自动跟随" }?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(500))
            print("follow:", model.lidStatus == .following, "monitor:", model.trackingAvailable)
            snapshotView(host.view, "following")
            host.view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == "切换模式" }?.performClick(nil)
            host.view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == "主动接管" }?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(500))
            print("takeover:", model.lidStatus == .requested)
            snapshotView(host.view, "requested")
            try? await Task.sleep(for: .seconds(2))
            print("renewed:", model.renewalCount > 0)
            try? await Task.sleep(for: .seconds(3))
            print("lid stopped:", model.lidStatus == .off && !model.lidBusy)
            print("expired:", model.session == nil, "totals:", model.totals)
            let switched = await exerciseSwitches(in: host.view)
            print("switch loop:", switched)
            let replay = await exercisePolicyReplay()
            print("policy replay:", replay)
            for _ in 0..<100 where model.lidBusy { try? await Task.sleep(for: .milliseconds(15)) }
            let battery = await exerciseBattery()
            print("battery transitions:", battery)
            try? await Task.sleep(for: .milliseconds(200))
            print("history retained:", model.history.ended != nil && model.history.events.contains { $0.text.contains("合盖前最后成功") })
            openSettings()
            for _ in 0..<50 where !settings.visible {
                try? await Task.sleep(for: .milliseconds(100))
            }
            print("settings:", settings.visible)
            let settingsProcess = settings.previewProcess
            settings.close()
            model.chooseReminder(.menu)
            model.prefs.showMenuTime = false
            model.prefs.showDock = false
            model.start(until: Date().addingTimeInterval(1.5))
            print("menu start:", item.button?.title.contains("已开始") == true)
            print("clock hidden:", !model.countdownRunning && model.session != nil)
            try? await Task.sleep(for: .seconds(2))
            print("settings exited:", settingsProcess?.isRunning == false)
            print("menu end:", item.button?.title.contains("已到结束时间") == true)
            print("hidden expired:", model.session == nil && model.totals.2 == 0)
            NSApp.terminate(nil)
        }
    }
    #endif
}

#if DEBUG
@MainActor
func snapshotView(_ view: NSView, _ name: String) {
    let size = view.bounds
    if view is Panel {
        let bottom = view.subviews.map { $0.frame.maxY }.max() ?? 0
        print("panel bounds:", name, size.height, bottom, "fits:", bottom <= size.height)
    }
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: size) else { return }
    view.cacheDisplay(in: size, to: bitmap)
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
        NSColor.windowBackgroundColor.setFill()
        size.fill(using: .destinationOver)
    }
    NSGraphicsContext.restoreGraphicsState()
    try? bitmap.representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
}
#endif

signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.contains("--settings-ui") {
    let app = NSApplication.shared
    let settings = SettingsDelegate()
    app.delegate = settings
    app.run()
    exit(0)
}

#if DEBUG
let instanceFile = CommandLine.arguments.contains("--check-ui") ? "ui-test.lock" : "instance.lock"
#else
let instanceFile = "instance.lock"
#endif
guard let lock = Storage.lock(instanceFile) else { exit(0) }
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
close(lock)
