import AppKit
import WakeCore

private final class PanelCanvas: Surface {
    let panel: Panel
    init(_ panel: Panel) {
        self.panel = panel
        super.init(frame: NSRect(origin: .zero, size: panel.frame.size))
        addSubview(panel)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // In a full-size popover the initial frame can still have the old
        // content dimensions. Fill the actual window, including its arrow.
        if #available(macOS 14, *), let frameView = superview, window != nil,
           frameView.bounds.width >= panel.frame.width, frame != frameView.bounds {
            frame = frameView.bounds
        }
        let origin = safeAreaRect.origin
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }
}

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
        let canvas = PanelCanvas(panel)
        host.view = canvas
        host.preferredContentSize = panel.frame.size
        panel.resized = { [weak popover, weak host, weak canvas] size in
            // AppKit uses the controller's preferred size on later layout passes.
            // Size the canvas with the panel, leaving insets to AppKit.
            canvas?.needsLayout = true
            if host?.preferredContentSize != size { host?.preferredContentSize = size }
            if popover?.contentSize != size { popover?.contentSize = size }
        }
        popover.contentViewController = host
        if #available(macOS 14.0, *) { popover.hasFullSizeContent = true }
        popover.behavior = .transient
        #if DEBUG
        // A click in another application should not dismiss the test fixture.
        if CommandLine.arguments.contains("--check-ui") { popover.behavior = .applicationDefined }
        #endif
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

    /// Use actual button actions and the simulated helper's pipe. The same
    /// switch must stay attached through pending, success, and stop states.
    private func exerciseSwitches(in view: NSView) async -> Bool {
        guard let toggle = view.subviews.compactMap({ $0 as? ActionSwitch }).first else { return false }
        let original = model.prefs.preferSystemLid
        defer { model.stop(); model.prefs.preferSystemLid = original }
        func stable(_ on: Bool) -> Bool {
            toggle.superview === view && toggle.isEnabled && toggle.state == (on ? .on : .off)
            && !view.subviews.compactMap { $0 as? CommandButton }.contains { ["切换模式", "主动接管", "自动跟随", "取消"].contains($0.title) }
        }
        func waitFor(_ mode: LidMode?) async -> Bool {
            for _ in 0..<80 {
                try? await Task.sleep(for: .milliseconds(15))
                if !model.lidBusy && model.lidMode == mode && model.lidOn == (mode != nil) && stable(mode != nil) { return true }
            }
            return false
        }
        guard stable(false) else { return false }
        toggle.performClick(nil)
        guard model.lidForNextSession, model.session == nil, !model.lidOn, stable(true) else { return false }
        guard let preset = view.subviews.compactMap({ $0 as? CommandButton }).first(where: { $0.title == "15 分钟" }) else { return false }
        preset.performClick(nil)
        guard model.lidSwitchOn, model.lidBusy, await waitFor(.takeOver), !model.lidForNextSession else { return false }
        let session = model.session
        for i in 0..<8 {
            toggle.performClick(nil)
            guard toggle.superview === view, await waitFor(nil) else { return false }
            model.prefs.preferSystemLid = i.isMultiple(of: 2) ? true : nil
            toggle.performClick(nil)
            guard toggle.superview === view, await waitFor(i.isMultiple(of: 2) ? .automatic : .takeOver),
                  model.session == session, model.totals.2 == 3 else { return false }
        }
        toggle.performClick(nil)
        guard await waitFor(nil) else { return false }
        toggle.performClick(nil)
        model.stop()
        return await waitFor(nil) && model.session == nil && model.totals.2 == 0 && !model.lidForNextSession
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
            model.history.events.filter { $0.text.contains("重新检查系统设置") }.count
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

    private func exerciseOptions(in panel: Panel) -> Bool {
        let saved = model.prefs.protections
        defer {
            model.prefs.protections = saved
            panel.refresh()
        }
        func row(_ kind: Kind) -> ActionSwitch? {
            panel.subviews.flatMap { $0.subviews }.compactMap { $0 as? ActionSwitch }.first { $0.option == kind }
        }
        func click(_ kind: Kind) -> Bool {
            guard let item = row(kind), item.isEnabled else { return false }
            item.performClick(nil)
            return true
        }
        let title = panel.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "NeverSleep · 别大睡了！" }
        guard let title, title.intrinsicContentSize.width <= title.frame.width,
              title.frame.maxX < 285, panel.effectiveAppearance.name == .darkAqua else { return false }
        for kind in Kind.allCases {
            guard let item = row(kind), !item.summary.isEmpty,
                  item.accessibilityLabel() == kind.name,
                  (item.summary as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width <
                      item.bounds.width - 100 else { return false }
        }
        guard row(.system)?.state == .on, row(.system)?.isEnabled == false,
              row(.system)?.reason == "屏幕常亮时必选", click(.display),
              row(.system)?.summary.contains("屏幕熄灭后") == true, row(.system)?.state == .on,
              click(.disk), click(.system), model.prefs.protections == [.disk],
              row(.disk)?.summary.contains("电脑仍可能自动休眠") == true else { return false }
        snapshotView(panel, "disk-only")
        guard click(.display), row(.system)?.state == .on, row(.system)?.isEnabled == false,
              click(.display), row(.system)?.state == .off else { return false }
        return model.session == nil && !model.prefs.notify && !model.requestingNotifications
    }

    private func exerciseTimeEntry(in panel: Panel) -> Bool {
        func press(_ title: String) -> Bool {
            guard let control = panel.subviews.compactMap({ $0 as? CommandButton })
                    .first(where: { $0.title == title || $0.toolTip == title }) else { return false }
            control.performClick(nil)
            return true
        }
        defer {
            model.stop()
            model.mode = 0
            panel.refresh()
        }
        guard press("自定时长"),
              let field = panel.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }) else { return false }
        field.stringValue = "0"
        guard press("开始保持唤醒"), model.session == nil, model.message != nil else { return false }
        field.stringValue = "89"
        guard press("增加 1 分钟"), field.integerValue == 90, press("开始保持唤醒"),
              let duration = model.session, let end = duration.deadline,
              abs(end.timeIntervalSince(duration.started) - 5400) < 1 else { return false }
        model.stop()
        panel.refresh()
        guard press("结束时间") else { return false }
        let fields = panel.subviews.compactMap { $0 as? NSDatePicker }
        guard let date = fields.first(where: { $0.datePickerElements == [.yearMonthDay] }),
              let time = fields.first(where: { $0.datePickerElements == [.hourMinute] }) else { return false }
        date.dateValue = Date().addingTimeInterval(-86400)
        guard press("开始保持唤醒"), model.session == nil, model.message != nil else { return false }
        let target = Calendar.current.date(bySettingHour: 14, minute: 35, second: 0,
            of: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)!
        date.dateValue = target
        time.dateValue = target
        guard press("开始保持唤醒") else { return false }
        return model.session?.deadline == target
    }

    private func previewPanel(_ panel: Panel, host: NSViewController) async {
        for name in ["idle", "duration", "until", "active", "lid"] {
            switch name {
            case "duration": model.mode = 1
            case "until": model.mode = 2
            case "active": model.start(until: nil)
            case "lid": model.chooseLid(true)
            default: break
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard let window = host.view.window else { break }
            print(name, "window", window.frame, "canvas", host.view.bounds, "safe", host.view.safeAreaRect, "panel", panel.frame)
            snapshotView(panel, name)
            try? Data("\(name) \(window.windowNumber)".utf8).write(to: URL(fileURLWithPath: ".build/ux/preview"), options: .atomic)
            try? await Task.sleep(for: .seconds(1.8))
        }
        model.stop()
    }

    private func checkUI() {
        Task {
            try? await Task.sleep(for: .seconds(1))
            togglePanel()
            try? await Task.sleep(for: .milliseconds(500))
            guard let popover, let host = popover.contentViewController else { NSApp.terminate(nil); return }
            guard let panel = (host.view as? PanelCanvas)?.panel else { NSApp.terminate(nil); return }
            if CommandLine.arguments.contains("--panel-preview") {
                await previewPanel(panel, host: host)
                NSApp.terminate(nil)
                return
            }
            snapshotView(panel, "idle")
            print("clear options:", exerciseOptions(in: panel))
            print("status item:", item.isVisible, "popover:", popover.isShown, "size:", host.view.bounds)
            print("anchor follow:", await exerciseAnchor(popover, host: host))
            let size = panel.bounds.size
            @MainActor func fitsWindow() -> Bool {
                guard let container = panel.superview else { return false }
                return container.safeAreaRect.contains(panel.frame) &&
                    panel.subviews.allSatisfy { panel.bounds.contains($0.frame) }
            }
            var consistent = fitsWindow()
            model.end = Date().addingTimeInterval(-120)
            for mode in 1...2 {
                let title = mode == 1 ? "自定时长" : "结束时间"
                panel.subviews.compactMap { $0 as? CommandButton }.first { $0.title == title }?.performClick(nil)
                try? await Task.sleep(for: .milliseconds(220))
                consistent = consistent && model.mode == mode && panel.frame.size == size && fitsWindow()
                snapshotView(panel, "mode-\(mode)")
            }
            print("stable tabs:", consistent, "fresh deadline:", model.end > Date())
            model.mode = 0
            if !model.prefs.protections.contains(.disk) { model.toggle(.disk) }
            model.start(until: Date().addingTimeInterval(6))
            try? await Task.sleep(for: .seconds(1))
            print("running:", model.totals, "battery:", model.battery != nil, "health:", model.count ?? -1)
            snapshotView(panel, "active")
            print("charge label:", checkChargeLabel(panel))
            model.authorizationResult(.unavailable, requested: true)
            print("notification isolated:", !model.prefs.notify && model.message == nil && model.lidWarning == nil)
            let toggle = panel.subviews.compactMap { $0 as? ActionSwitch }.first
            let start = Date()
            toggle?.performClick(nil)
            for _ in 0..<60 where model.lidBusy { try? await Task.sleep(for: .milliseconds(10)) }
            try? await Task.sleep(for: .milliseconds(50))
            let elapsed = Date().timeIntervalSince(start)
            let direct = model.lidMode == .takeOver && model.lidStatus == .requested && toggle?.superview === panel
            let computer = panel.subviews.flatMap { $0.subviews }.compactMap { $0 as? ActionSwitch }
                .first { $0.option == .system }
            print("lid link:", computer?.reason == "合盖运行时必选" && computer?.state == .on && computer?.isEnabled == false)
            model.simulateLid(closed: true, onBattery: false)
            print("quick close:", elapsed < 1 && direct && model.history.lastSuccess != nil && model.history.closedAt != nil)
            model.simulateLid(closed: false, onBattery: false)
            // The helper reply and AppKit's resize pass complete independently.
            // Capture the rapid lid event first, then check the final window geometry.
            for _ in 0..<30 where !fitsWindow() {
                try? await Task.sleep(for: .milliseconds(20))
            }
            print("one click:", direct, "seconds:", elapsed, "layout:", fitsWindow())
            if !fitsWindow() { print("safe area:", host.view.safeAreaRect, "panel:", panel.frame) }
            snapshotView(panel, "requested")
            try? await Task.sleep(for: .seconds(2))
            print("renewed:", model.renewalCount > 0)
            try? await Task.sleep(for: .seconds(3))
            print("lid stopped:", model.lidStatus == .off && !model.lidBusy)
            print("expired:", model.session == nil, "totals:", model.totals)
            print("time entry:", exerciseTimeEntry(in: panel))
            let switched = await exerciseSwitches(in: panel)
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
let app = NSApplication.shared
app.appearance = NSAppearance(named: .darkAqua)
if CommandLine.arguments.contains("--settings-ui") {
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
let delegate = AppDelegate()
app.delegate = delegate
app.run()
close(lock)
