import AppKit
import Combine
import ServiceManagement
import WakeCore

/// The settings process is a view only. It cannot issue power or lid commands.
/// The foreground window asks macOS for permission. The resident process owns all session state.
struct SettingsSnapshot: Equatable, Codable {
    let prefs: Preferences
    let launchAtLogin, approval, checking: Bool
    let count: Int?
    let renewals: Int
    let batteryRenewals: Int
    let totals: String
    let history: LidHistory
    let message: String?
    let access: NoticePermission
    let requesting: Bool

    @MainActor init(_ m: Model) {
        prefs = m.prefs
        launchAtLogin = m.login == .enabled || m.login == .requiresApproval
        approval = m.login == .requiresApproval
        checking = m.checking
        count = m.count
        renewals = m.renewalCount
        batteryRenewals = m.batteryRenewalCount
        history = m.history
        totals = "\(m.totals.2) / \(m.totals.0) / \(m.totals.1)"
        message = m.settingsError
        access = m.notificationAccess
        requesting = m.requestingNotifications
    }
}

enum SettingsEdit: Codable {
    case login(Bool), notify(Bool), menuTime(Bool), dock(Bool), dockTime(Bool)
    case requesting, permission(NoticePermission, Bool), menuReminder(Bool), previewReminder
    case lowBattery(Bool), threshold(Int), add(Int), remove(Int), refresh, activated, ready
    case preferSystemLid(Bool)

    @MainActor func apply(to model: Model) {
        switch self {
        case .login(let v): model.setLogin(v)
        case .notify(let v): if !v { model.chooseReminder(.off) }
        case .requesting: model.beginAuthorization()
        case .permission(let grant, let requested): model.authorizationResult(grant, requested: requested)
        case .menuReminder(let enabled): model.chooseReminder(enabled ? .menu : .off)
        case .previewReminder: model.remind("提醒测试成功")
        case .menuTime(let v): model.prefs.showMenuTime = v
        case .dock(let v): model.prefs.showDock = v
        case .dockTime(let v): model.prefs.showDockTime = v
        case .lowBattery(let v): model.prefs.lowBattery = v
        case .preferSystemLid(let v): model.prefs.preferSystemLid = v ? true : nil
        case .threshold(let v): if (5...95).contains(v) { model.prefs.threshold = v }
        case .add(let v):
            guard (1...10080).contains(v), model.prefs.presets.count < 8, !model.prefs.presets.contains(v) else { return }
            model.prefs.presets = (model.prefs.presets + [v]).sorted()
        case .remove(let v): model.prefs.presets.removeAll { $0 == v }
        case .refresh: model.checkHealth()
        case .activated: model.refreshLogin()
        case .ready: break
        }
    }
}

private enum SettingsPacket: Codable {
    case update(SettingsSnapshot), activate, close
}

private func writeLine<T: Encodable>(_ object: T, to pipe: FileHandle) throws {
    var data = try JSONEncoder().encode(object)
    data.append(10)
    try pipe.write(contentsOf: data)
}

@MainActor
final class SettingsBridge {
    private var task: Process?
    private var input: FileHandle?
    private var observer: AnyCancellable?
    private var previous: SettingsSnapshot?
    private var ready = false
    var visible: Bool { task?.isRunning == true && ready }
    #if DEBUG
    var previewProcess: Process? { task }
    #endif

    func open(_ model: Model) {
        model.refreshLogin()
        if task?.isRunning == true { send(.activate); return }
        if task != nil { detach() }
        guard let executable = Bundle.main.executableURL else { return }
        let child = Process()
        let commands = Pipe(), edits = Pipe()
        child.executableURL = executable
        child.arguments = ["--settings-ui"]
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui") {
            child.arguments?.append("--preview")
        }
        #endif
        child.standardInput = commands
        child.standardOutput = edits
        do { try child.run() } catch { model.message = "无法打开设置，" + error.localizedDescription; return }
        task = child
        ready = false
        input = commands.fileHandleForWriting
        let reader = edits.fileHandleForReading
        Task { [weak self, weak model] in
            do {
                for try await line in reader.bytes.lines {
                    guard let self, let model, self.task === child else { break }
                    let edit = try JSONDecoder().decode(SettingsEdit.self, from: Data(line.utf8))
                    if case .ready = edit { self.ready = true }
                    edit.apply(to: model)
                }
            } catch { NSLog("读取设置操作失败：%@", error.localizedDescription) }
            if let self, self.task === child {
                self.detach()
                if let model, model.requestingNotifications {
                    model.authorizationResult(.unavailable, requested: false)
                }
            }
        }
        observer = model.objectWillChange.sink { [weak self, weak model] in
            DispatchQueue.main.async {
                if let model { self?.publish(model) }
            }
        }
        previous = nil
        publish(model)
    }

    private func publish(_ model: Model) {
        guard task != nil else { return }
        let state = SettingsSnapshot(model)
        guard state != previous else { return }
        previous = state
        send(.update(state))
    }

    private func send(_ packet: SettingsPacket) {
        guard let input else { return }
        do { try writeLine(packet, to: input) } catch { detach() }
    }

    func close() { send(.close); detach() }

    private func detach() {
        observer = nil
        try? input?.close()
        input = nil
        task = nil
        previous = nil
        ready = false
    }
}

@MainActor
final class SettingsDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var form: SettingsView?
    private var authorization: Task<Void, Never>?
    private var wanted = false
    private var requestInFlight = false
    private var preview: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--preview")
        #else
        return false
        #endif
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Task {
            do {
                for try await line in FileHandle.standardInput.bytes.lines {
                    let packet = try JSONDecoder().decode(SettingsPacket.self, from: Data(line.utf8))
                    switch packet {
                    case .update(let snapshot): update(snapshot)
                    case .activate: show()
                    case .close: parentClosed()
                    }
                }
            } catch { NSLog("读取设置状态失败：%@", error.localizedDescription) }
            // The resident process exited, even if it could not send a close command.
            parentClosed()
        }
    }

    // AppKit can postpone termination while a sheet is being presented.
    // This process owns no settings or power requests. Once the parent has
    // closed the channel, the sheet must not keep a detached window alive.
    private func parentClosed() -> Never {
        authorization?.cancel()
        if let window, let sheet = window.attachedSheet { window.endSheet(sheet) }
        window?.orderOut(nil)
        exit(EXIT_SUCCESS)
    }

    private func update(_ snapshot: SettingsSnapshot) {
        if let form { form.update(snapshot); return }
        let form = SettingsView(snapshot: snapshot) { [weak self] in self?.edit($0) }
        self.form = form
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 465, height: min(form.frame.height, 620)))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Palette.canvas
        scroll.documentView = form
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.contentView = scroll
        window.initialFirstResponder = form.subviews.first { $0 is ActionSwitch }
        window.title = "NeverSleep 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        show()
        checkPermission(request: false)
        #if DEBUG
        if CommandLine.arguments.contains("--preview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                @MainActor func button(_ title: String) -> CommandButton? {
                    form.subviews.compactMap { $0 as? CommandButton }.first { $0.title == title }
                }
                @MainActor func hasDetails() -> Bool {
                    form.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "RootDomainUserClient" }
                }
                guard !hasDetails(), button("查看合盖记录") != nil,
                      form.effectiveAppearance.name == .darkAqua else { return }
                snapshotView(scroll, "settings")
                button("技术详情")?.performClick(nil)
                guard hasDetails(), button("查看合盖记录") != nil else { return }
                snapshotView(form, "settings-advanced")
                button("技术详情")?.performClick(nil)
                guard !hasDetails() else { return }
                button("查看合盖记录")?.performClick(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    if let sheet = window.attachedSheet, let view = sheet.contentView as? HistoryView,
                       view.effectiveAppearance.name == .darkAqua {
                        snapshotView(view, "lid-history")
                        // Leave the sheet open for the parent-disconnect regression.
                        self?.send(.ready)
                    }
                }
            }
            return
        }
        #endif
        send(.ready)
    }

    private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    private func send(_ edit: SettingsEdit) {
        do { try writeLine(edit, to: .standardOutput) }
        catch { parentClosed() }
    }

    private func edit(_ edit: SettingsEdit) {
        switch edit {
        case .notify(true):
            // A click during the initial status check must not be discarded.
            guard !requestInFlight else { return }
            authorization?.cancel()
            authorization = nil
            wanted = true
            send(.requesting)
            checkPermission(request: true)
        case .notify(false), .menuReminder:
            wanted = false
            requestInFlight = false
            authorization?.cancel()
            authorization = nil
            send(edit)
        default: send(edit)
        }
    }

    private func checkPermission(request: Bool) {
        guard authorization == nil else { return }
        requestInFlight = request
        authorization = Task { [weak self] in
            guard let self else { return }
            let permission: NoticePermission
            if preview { permission = request ? .unavailable : .unknown }
            else if request { permission = await Notices.request() }
            else { permission = await Notices.permission() }
            guard !Task.isCancelled else { return }
            authorization = nil
            requestInFlight = false
            if !request && permission == .unknown && wanted { return }
            send(.permission(permission, wanted))
            if permission == .allowed { wanted = false }
        }
    }

    func applicationDidBecomeActive(_ note: Notification) {
        send(.activated)
        if form != nil { checkPermission(request: false) }
    }
    func windowWillClose(_ note: Notification) { NSApp.terminate(nil) }
}
