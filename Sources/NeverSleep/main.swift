import AppKit
import WakeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var popover: NSPopover?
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
        guard let button = item.button else { return }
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
    }

    private func openSettings() {
        popover?.performClose(nil)
        settings.open(model)
    }

    func popoverDidClose(_ note: Notification) {
        guard let closed = note.object as? NSPopover, closed === popover else { return }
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

    private func checkUI() {
        Task {
            try? await Task.sleep(for: .seconds(1))
            togglePanel()
            try? await Task.sleep(for: .milliseconds(500))
            guard let popover, let host = popover.contentViewController else { NSApp.terminate(nil); return }
            snapshotView(host.view, "idle")
            print("status item:", item.isVisible, "popover:", popover.isShown, "size:", host.view.bounds)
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
            model.authorizationResult(.unavailable, requested: true)
            print("notification isolated:", !model.prefs.notify && model.message == nil && model.lidWarning == nil)
            let toggle = host.view.subviews.compactMap { $0 as? ActionSwitch }.first
            toggle?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(120))
            snapshotView(host.view, "choose-lid")
            print("lid choice:", host.view.subviews.contains { ($0 as? CommandButton)?.title == "主动接管" })
            host.view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == "自动跟随" }?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(500))
            print("follow:", model.lidStatus == .following, "monitor:", model.trackingAvailable)
            snapshotView(host.view, "following")
            host.view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == "主动接管" }?.performClick(nil)
            host.view.subviews.compactMap { $0 as? CommandButton }.first { $0.title == "主动接管" }?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(500))
            print("takeover:", model.lidStatus == .requested)
            snapshotView(host.view, "requested")
            try? await Task.sleep(for: .seconds(2))
            print("renewed:", model.renewalCount > 0)
            try? await Task.sleep(for: .seconds(3))
            print("lid stopped:", model.lidStatus == .off && !model.lidBusy)
            print("expired:", model.session == nil, "totals:", model.totals)
            openSettings()
            for _ in 0..<50 where !settings.visible {
                try? await Task.sleep(for: .milliseconds(100))
            }
            print("settings:", settings.visible)
            settings.close()
            model.chooseReminder(.menu)
            model.prefs.showMenuTime = false
            model.prefs.showDock = false
            model.start(until: Date().addingTimeInterval(1.5))
            print("menu start:", item.button?.title.contains("已开始") == true)
            print("clock hidden:", !model.countdownRunning && model.session != nil)
            try? await Task.sleep(for: .seconds(2))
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
