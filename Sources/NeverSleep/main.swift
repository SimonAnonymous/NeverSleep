import AppKit
import SwiftUI
import WakeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: Model = {
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui"), let sandbox = UserDefaults(suiteName: "io.github.SimonAnonymous.NeverSleep.UITest") {
            sandbox.removePersistentDomain(forName: "io.github.SimonAnonymous.NeverSleep.UITest")
            return Model(defaults: sandbox, recoverLid: false)
        }
        #endif
        return Model()
    }()
    private var settings: NSWindow?
    private var lastDock: Bool?
    private var lastActive: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui") {
            if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
            if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        }
        #endif
        let panel = Panel(model: model, settings: { [weak self] in self?.openSettings() })
        let host = NSHostingController(rootView: panel)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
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
        if ProcessInfo.processInfo.arguments.contains("--check-ui") { checkUI(host: host) }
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
        item.button?.title = countdown && model.prefs.showMenuTime ? " " + model.time : ""
        let badge = model.prefs.showDock && model.prefs.showDockTime && active ? model.time : nil
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
    }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        model.reconcile()
        NSApp.activate(ignoringOtherApps: true)
        popover.appearance = NSApp.effectiveAppearance
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func openSettings() {
        popover.performClose(nil)
        model.refreshLogin()
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = "NeverSleep 设置"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) { model.refreshLogin() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { togglePanel() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { model.stop(quitting: true) }

    #if DEBUG
    private func checkUI(host: NSHostingController<Panel>) {
        Task {
            try? await Task.sleep(for: .seconds(1))
            togglePanel()
            try? await Task.sleep(for: .milliseconds(500))
            snapshot(host.view, "idle")
            print("status item:", item.isVisible, "popover:", popover.isShown, "size:", host.view.bounds)
            for mode in 1...2 {
                model.mode = mode
                try? await Task.sleep(for: .milliseconds(220))
                snapshot(host.view, "mode-\(mode)")
            }
            model.mode = 0
            if !model.prefs.protections.contains(.disk) { model.toggle(.disk) }
            model.start(until: Date().addingTimeInterval(6))
            try? await Task.sleep(for: .seconds(1))
            print("running:", model.totals, "battery:", model.battery != nil, "health:", model.count ?? -1)
            snapshot(host.view, "active")
            model.setLid(.automatic)
            try? await Task.sleep(for: .milliseconds(500))
            print("follow:", model.lidStatus == .following, "monitor:", model.trackingAvailable)
            snapshot(host.view, "following")
            model.setLid(.takeOver)
            try? await Task.sleep(for: .milliseconds(500))
            print("takeover:", model.lidStatus == .requested)
            snapshot(host.view, "requested")
            try? await Task.sleep(for: .seconds(2))
            print("renewed:", model.renewalCount > 0)
            try? await Task.sleep(for: .seconds(3))
            print("lid stopped:", model.lidStatus == .off && !model.lidBusy)
            print("expired:", model.session == nil, "totals:", model.totals)
            openSettings()
            try? await Task.sleep(for: .milliseconds(500))
            if let view = settings?.contentView { snapshot(view, "settings") }
            print("settings:", settings?.isVisible == true)
            NSApp.terminate(nil)
        }
    }
    private func snapshot(_ view: NSView, _ name: String) {
        let size = view.bounds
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
}

#if DEBUG
let instanceFile = CommandLine.arguments.contains("--check-ui") ? "ui-test.lock" : "instance.lock"
#else
let instanceFile = "instance.lock"
#endif
guard let lock = Storage.lock(instanceFile) else { exit(0) }
signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
close(lock)
