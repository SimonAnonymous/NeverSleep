import AppKit
import ServiceManagement
import WakeCore

@MainActor
final class Model: NSObject, ObservableObject {
    @Published private(set) var session: Session?
    @Published private(set) var suspended: Session?
    @Published private(set) var time = ""
    @Published private(set) var count: Int?
    @Published private(set) var checking = false
    @Published private(set) var battery: PowerSource?
    @Published private(set) var lidStatus: LidStatus = .off
    @Published private(set) var lidTrial: LidTrial.Result?
    @Published private(set) var lidSleepSeconds: Int?
    @Published private(set) var renewalCount = 0
    @Published private(set) var batteryRenewalCount = 0
    private var pendingBatteryRenewal = false
    @Published private(set) var lidMode: LidMode?
    @Published private(set) var trackingAvailable = true
    var lidOn: Bool { lidStatus.enabled }
    var lidAllowed: Bool { !crowded && count != nil && session != nil && !lidBusy }
    @Published private(set) var lidBusy = false
    @Published private(set) var login = SMAppService.mainApp.status
    @Published var mode = 0
    @Published var minutes = 45
    @Published var end = Date().addingTimeInterval(3600)
    @Published var message: String?
    @Published var lidWarning: String?
    @Published var prefs: Preferences {
        didSet { update(from: oldValue) }
    }

    var render: (() -> Void)?
    var panelVisible = false {
        didSet { if panelVisible != oldValue { updateCountdown() } }
    }
    private let defaults: UserDefaults
    private let notices = Notices()
    private let lid = LidClient()
    private let lidMonitor = LidMonitor()
    private let monitor = BatteryMonitor()
    private var assertions = Assertions(SystemDriver())
    private var deadlineTimer: Timer?
    private var uiTimer: Timer?
    #if DEBUG
    var countdownRunning: Bool { uiTimer?.isValid == true }
    func simulateLid(closed: Bool, onBattery: Bool) {
        guard CommandLine.arguments.contains("--check-ui"),
              let value = Battery(current: 80, maximum: 100, pluggedIn: !onBattery) else { return }
        lidMonitor.powerChanged(.battery(value))
        lidMonitor.simulateClosed(closed)
    }
    #endif
    private var healthTimer: Timer?
    @Published private(set) var notificationAccess: NoticePermission = .unknown
    @Published private(set) var requestingNotifications = false
    @Published private(set) var settingsError: String?
    private(set) var menuReminderText: String?
    private var clearReminder: Task<Void, Never>?
    private var reminderGeneration = 0
    private var recovering = false
    var totals: (Int, Int, Int) { (assertions.created, assertions.released, assertions.held.count) }
    var crowded: Bool { (count ?? 0) >= Health.caution }

    init(defaults: UserDefaults = .standard, recoverLid: Bool = true) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        var loaded = defaults.data(forKey: "preferences").flatMap {
            try? decoder.decode(Preferences.self, from: $0)
        } ?? Preferences()
        loaded.normalize()
        prefs = loaded
        super.init()
        if let data = defaults.data(forKey: "session"),
           let old = try? decoder.decode(Session.self, from: data), !old.expired(at: Date()) {
            suspended = old
        } else { defaults.removeObject(forKey: "session") }
        lid.onReply = { [weak self] command, status in self?.lidResponse(command, status) }
        lidMonitor.onPolicyChange = { [weak self] sleep in
            guard let self, sleep, self.lidStatus == .following, self.lidAllowed else { return }
            self.setLid(.automatic)
        }
        lidMonitor.onResult = { [weak self] result in
            self?.lidTrial = result
            self?.lidSleepSeconds = nil
        }
        lidMonitor.onSleepEvidence = { [weak self] seconds in
            self?.lidTrial = .slept
            self?.lidSleepSeconds = seconds
        }
        lidMonitor.onRenew = { [weak self] batteryMaintenance in
            guard let self, self.lidMode == .takeOver, self.lidOn, self.lidAllowed, !self.lid.waiting,
                  self.session?.expired(at: Date()) == false else { return }
            self.pendingBatteryRenewal = batteryMaintenance
            self.lid.send(.renew)
        }
        if recoverLid, FileManager.default.fileExists(atPath: Storage.journal.path) {
            recovering = true
            setLid(.stop)
        }
        checkHealth()
    }

    func checkHealth() {
        guard !checking else { return }
        checking = true
        Task {
            count = await Task.detached(priority: .utility) { Health.clientCount() }.value
            checking = false
            if crowded {
                NSLog("RootDomainUserClient high: %d", count ?? -1)
                if lidOn && !lidBusy { setLid(.stop) }
            }
        }
    }

    func setLid(_ command: LidCommand) {
        if command != .stop {
            guard LidMode(command) != nil, lidAllowed, lidStatus != .restoreFailed,
                  session?.expired(at: Date()) == false else { return }
            trackingAvailable = lidMonitor.start()
            if !trackingAvailable && command == .automatic {
                lidWarning = "无法监听合盖状态，请选择主动接管或重新打开应用。"
                return
            }
        } else {
            guard recovering || lidStatus.needsCleanup || lidBusy else { return }
            lidMonitor.checkLastSleep()
            lidMonitor.stop()
        }
        lidMonitor.disableRenewal()
        pendingBatteryRenewal = false
        lidBusy = true
        lidWarning = nil
        lid.send(command)
    }

    private var effectiveProtections: Set<Kind> {
        // A disks-only session also needs idle system protection while the lid is closed.
        lidOn ? prefs.protections.union([.system]) : prefs.protections
    }

    private func lidResponse(_ command: LidCommand?, _ status: LidStatus) {
        if command == .renew && (status == .requested || status == .snapshotPending) {
            renewalCount += 1
            if pendingBatteryRenewal { batteryRenewalCount += 1 }
            pendingBatteryRenewal = false
            return
        }
        pendingBatteryRenewal = false
        lidBusy = false
        recovering = false
        lidStatus = status
        lidMode = status.enabled ? command.flatMap(LidMode.init) : nil
        if !lidOn { lidMonitor.stop() }
        if session != nil && !prefs.lowBattery { configureBattery() }
        if lidMode == .takeOver && session != nil && !lidBusy {
            lidMonitor.powerChanged(battery)
            lidMonitor.enableRenewal()
        }
        switch status {
        case .off, .requested, .following, .snapshotPending: lidWarning = nil
        case .unavailable: lidWarning = "未读到合盖状态。请在带内置显示屏的 Mac 上开盖后重试。"
        case .changed: lidWarning = "合盖策略刚刚变化，请重新开启。"
        case .rejected: lidWarning = "系统未接受本次合盖请求。请检查电源管理连接数，或重开应用。"
        case .renewalFailed: lidWarning = "重新提交合盖请求失败，本次接管已撤销，请保持开盖。"
        case .disconnected: lidWarning = "合盖助手无响应，请保持开盖并重开应用检查恢复情况。"
        case .restoreFailed: lidWarning = "无法确认是否已撤销本次合盖请求，请保持开盖并重试。"
        }
        if let lidWarning { NSLog("%@", lidWarning) }
        if lidOn && (session == nil || crowded) { setLid(.stop); return }
        if session != nil {
            do { try assertions.apply(effectiveProtections) }
            catch { stop(); message = "无法更新防休眠请求，" + error.localizedDescription }
        }
    }

    private func update(from previous: Preferences) {
        guard prefs != previous else { return }
        if let data = try? JSONEncoder().encode(prefs) { defaults.set(data, forKey: "preferences") }
        if session != nil {
            if previous.protections != prefs.protections {
                do { try assertions.apply(effectiveProtections) }
                catch { stop(); message = "操作未完成，" + error.localizedDescription }
            }
            if previous.lowBattery != prefs.lowBattery || previous.threshold != prefs.threshold {
                configureBattery()
            }
        }
        updateCountdown()
        render?()
    }

    func toggle(_ kind: Kind) {
        if prefs.protections.contains(kind) {
            guard prefs.protections.count > 1 else { return }
            prefs.protections.remove(kind)
        } else { prefs.protections.insert(kind) }
    }

    func start(until: Date?) {
        guard session == nil else { return }
        guard let next = Session(now: Date(), until: until) else {
            message = "结束时间已过，请重新选择。"
            return
        }
        begin(next, resuming: false)
    }

    func resume(_ previous: Session) {
        guard session == nil, suspended == previous else { return }
        guard !previous.expired(at: Date()) else { discard(); return }
        begin(previous, resuming: true)
    }

    private func begin(_ next: Session, resuming: Bool) {
        message = nil
        if prefs.lowBattery, case .battery(let reading) = PowerSource.read(), reading.shouldStop(prefs) {
            message = batteryStop
            return
        }
        do { try assertions.apply(effectiveProtections) }
        catch { message = "操作未完成，" + error.localizedDescription; return }
        discard()
        session = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: "session") }
        configureBattery()
        guard session != nil else { return }
        if next.deadline != nil {
            updateCountdown()
            scheduleDeadline()
        }
        healthTimer = timer(300, #selector(refreshHealth), tolerance: 15)
        tick()
        if !resuming { remind("已开始保持唤醒") }
    }

    private var batteryStop: String {
        "电量低于 \(prefs.threshold)%，已停止保持唤醒。"
    }

    private func configureBattery() {
        monitor.stop()
        battery = nil
        // Disabling the low-battery cutoff must not disable power-source tracking.
        guard session != nil, prefs.lowBattery || lidMode == .takeOver else { return }
        monitor.start { [weak self] source in
            guard let self else { return }
            self.battery = source
            if case .battery(let value) = source, value.shouldStop(self.prefs) {
                self.stop(reason: self.batteryStop)
            } else {
                self.lidMonitor.powerChanged(source)
                if source == .unknown { NSLog("Battery data unavailable") }
            }
        }
    }

    private func timer(_ seconds: Double, _ action: Selector, tolerance: Double) -> Timer {
        let timer = Timer(timeInterval: seconds, target: self, selector: action, userInfo: nil, repeats: true)
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    @objc private func refreshHealth() { checkHealth() }

    private func updateCountdown() {
        let showTime = prefs.needsClock(panelVisible: panelVisible)
        if session?.deadline != nil && showTime {
            if uiTimer == nil {
                tick()
                uiTimer = timer(1, #selector(tick), tolerance: 0.15)
            }
        } else {
            uiTimer?.invalidate()
            uiTimer = nil
        }
    }

    @objc private func tick() {
        let value = session?.countdown(at: Date()) ?? ""
        if time != value { time = value }
        render?()
    }

    private func scheduleDeadline() {
        deadlineTimer?.invalidate()
        guard let end = session?.deadline else { return }
        let alarm = Timer(fireAt: end, interval: 0, target: self, selector: #selector(reconcile),
                          userInfo: nil, repeats: false)
        RunLoop.main.add(alarm, forMode: .common)
        deadlineTimer = alarm
    }

    @objc func reconcile() {
        if let old = suspended, old.expired(at: Date()) { discard() }
        guard let session else { return }
        if session.expired(at: Date()) {
            stop(reason: "已到结束时间")
        } else {
            scheduleDeadline()
            lidMonitor.checkLastSleep()
            monitor.sample()
            tick()
        }
    }

    func discard() {
        suspended = nil
        defaults.removeObject(forKey: "session")
    }

    func stop(reason: String? = nil, quitting: Bool = false) {
        let wasRunning = session != nil
        for timer in [uiTimer, deadlineTimer, healthTimer] { timer?.invalidate() }
        uiTimer = nil
        deadlineTimer = nil
        healthTimer = nil
        monitor.stop()
        battery = nil
        if !recovering && (lidStatus.needsCleanup || lidBusy) { setLid(.stop) }
        lidMonitor.stop()
        lidTrial = nil
        lidSleepSeconds = nil
        renewalCount = 0
        batteryRenewalCount = 0
        if !lidStatus.needsCleanup && !lidBusy && lidStatus != .disconnected { lidWarning = nil }
        session = nil
        time = ""
        if wasRunning { discard() }
        message = reason
        do { try assertions.apply([]) }
        catch { message = "操作未完成，" + error.localizedDescription + "，请退出应用" }
        if wasRunning && !quitting { remind(reason ?? "已结束保持唤醒") }
        if quitting { lid.finish() }
        render?()
    }

    func refreshLogin() {
        let status = SMAppService.mainApp.status
        if status != login { login = status }
    }
    func setLogin(_ enabled: Bool) {
        settingsError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { settingsError = "登录项更新失败，请在系统设置的登录项中检查 NeverSleep。" }
        refreshLogin()
    }

    func beginAuthorization() {
        requestingNotifications = true
    }

    func authorizationResult(_ permission: NoticePermission, requested: Bool) {
        requestingNotifications = false
        if notificationAccess != permission { notificationAccess = permission }
        if requested && permission == .allowed {
            chooseReminder(.system)
        } else if permission != .allowed && prefs.notify {
            chooseReminder(.off)
        }
    }

    func chooseReminder(_ route: ReminderRoute) {
        reminderGeneration += 1
        clearReminder?.cancel()
        menuReminderText = nil
        requestingNotifications = false
        prefs.selectReminder(route, permission: notificationAccess)
        render?()
    }

    func remind(_ text: String) {
        switch prefs.reminderRoute {
        case .off: return
        case .system:
            let generation = reminderGeneration
            Task {
                let result = await notices.post(text)
                guard generation == reminderGeneration else { return }
                if result != .allowed { authorizationResult(result, requested: false) }
            }
        case .menu:
            clearReminder?.cancel()
            menuReminderText = text
            render?()
            clearReminder = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.menuReminderText = nil
                self?.render?()
            }
        }
    }
}
