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
    private var pendingCause: RenewalSchedule.Cause?
    private var policyCheckPending = false
    private var requestContext = ""
    private var requestTime: Date?
    private(set) var history = LidHistory()

    private func powerLabel(_ source: PowerSource?) -> String {
        switch source {
        case .battery(let b): (b.pluggedIn ? "接电" : "电池") + " \(b.percent)%"
        case .noBattery: "无电池"
        default: "电源未知"
        }
    }
    private var lidContext: String {
        let position = lidMonitor.isClosed.map { $0 ? "合盖" : "开盖" } ?? "未监测"
        return position + " · " + powerLabel(lidMonitor.source ?? battery)
    }
    @Published private(set) var lidMode: LidMode?
    @Published private(set) var trackingAvailable = true
    var lidOn: Bool { lidStatus.enabled }
    var lidAllowed: Bool {
        !crowded && count != nil && session != nil && !lidBusy &&
            (lidStatus != .disconnected || lid.retryAvailable)
    }
    @Published private(set) var lidForNextSession = false
    @Published private(set) var lidBusy = false
    private var pendingLidOn = false
    var lidSwitchOn: Bool {
        if lidBusy { return pendingLidOn }
        return lidOn || lidForNextSession || lidStatus == .restoreFailed
    }

    var canChooseLid: Bool {
        guard !lidBusy, lidStatus != .restoreFailed else { return false }
        if lidOn || lidForNextSession { return true }
        return !crowded && count != nil && (lidStatus != .disconnected || lid.retryAvailable)
    }

    // A preselection lives only until the next start. It never changes the
    // computer's lid policy while idle or survives quitting the app.
    func chooseLid(_ on: Bool) {
        guard canChooseLid else { return }
        if session == nil {
            lidForNextSession = on
        } else if on != lidOn {
            setLid(on ? prefs.lidCommand : .stop)
        }
    }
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
    func simulatePolicy(_ sleep: Bool) { lidMonitor.simulatePolicy(sleep) }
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
        lid.onReply = { [weak self] command, receipt in self?.lidResponse(command, receipt) }
        lidMonitor.onLid = { [weak self] closed in
            guard let self else { return }
            self.history.lid(closed, context: self.powerLabel(self.lidMonitor.source ?? self.battery))
            self.objectWillChange.send()
        }
        lidMonitor.onWillSleep = { [weak self] in
            guard let self else { return }
            if let last = self.history.lastSuccess {
                self.history.record("睡眠前最近成功 · " + last.text, at: last.time)
            }
            self.history.record("收到系统将睡眠通知 · " + self.lidContext)
            self.objectWillChange.send()
        }
        lidMonitor.onWake = { [weak self] in
            self?.history.record("系统已唤醒")
            self?.objectWillChange.send()
        }
        lidMonitor.onKernelRecord = { [weak self] record in
            guard let seconds = record.lidSleep(since: 0) else { return }
            self?.history.slept(at: Date(timeIntervalSince1970: record.sleep), seconds: seconds)
        }
        lidMonitor.onPolicyChange = { [weak self] sleep in
            guard let self else { return }
            self.history.record("系统读数 · " + (sleep ? "合盖会睡眠" : "合盖不触发睡眠") + " · " + self.lidContext)
            self.objectWillChange.send()
            // An event may arrive while the helper is acknowledging a different
            // command. Keep only the latest observation until that reply arrives.
            self.policyCheckPending = sleep && (self.lidOn || self.lidBusy)
            self.checkPendingPolicy()
        }
        lidMonitor.onResult = { [weak self] result in
            self?.lidTrial = result
            self?.lidSleepSeconds = nil
            switch result {
            case .slept: self?.history.record("合盖期间检测到系统睡眠")
            case .noSleepObserved(let seconds): self?.history.record("合盖 \(seconds) 秒，未检测到系统睡眠")
            case .tooShort: self?.history.record("合盖少于 10 秒，无法判定")
            }
        }
        lidMonitor.onSleepEvidence = { [weak self] seconds in
            self?.lidTrial = .slept
            self?.lidSleepSeconds = seconds
        }
        lidMonitor.onRenew = { [weak self] cause, batteryClosed in
            guard let self, self.lidMode == .takeOver, self.lidOn, self.lidAllowed, !self.lid.waiting,
                  self.session?.expired(at: Date()) == false else { return false }
            self.pendingCause = cause
            self.pendingBatteryRenewal = batteryClosed
            self.requestContext = self.lidContext
            self.requestTime = Date()
            self.lid.send(.renew)
            return true
        }
        if recoverLid, FileManager.default.fileExists(atPath: Storage.journal.path) {
            recovering = true
            setLid(.stop)
        }
        checkHealth()
    }

    private func checkPendingPolicy() {
        guard policyCheckPending, lidAllowed, !lid.waiting, lidOn, let lidMode,
              session?.expired(at: Date()) == false else { return }
        policyCheckPending = false
        switch lidMode {
        case .automatic: setLid(.automatic, rechecking: true)
        case .takeOver: lidMonitor.renewForPolicyChange()
        }
    }

    func checkHealth() {
        guard !checking else { return }
        checking = true
        Task {
            var reading = await Task.detached(priority: .utility) { Health.clientCount() }.value
            if reading == nil && lidOn {
                // A single failed diagnostic must not tear down an active lease.
                try? await Task.sleep(for: .milliseconds(250))
                reading = await Task.detached(priority: .utility) { Health.clientCount() }.value
            }
            count = reading
            checking = false
            if crowded || count == nil {
                NSLog("RootDomainUserClient high or unavailable: %d", count ?? -1)
                if lidOn && !lidBusy { setLid(.stop) }
            }
        }
    }

    func setLid(_ command: LidCommand, rechecking: Bool = false) {
        if command != .stop {
            guard LidMode(command) != nil, lidAllowed, lidStatus != .restoreFailed,
                  session?.expired(at: Date()) == false else { return }
            if lidStatus == .disconnected && !lid.prepareManualRetry() {
                lidWarning = "合盖功能正在恢复，请保持开盖，稍后再试。"
                return
            }
            trackingAvailable = lidMonitor.start()
            guard trackingAvailable else {
                lidWarning = "无法识别开合盖状态，请保持开盖并重启应用。"
                history.record("无法监听合盖状态")
                return
            }
            if lidMonitor.source == nil { lidMonitor.powerChanged(battery ?? PowerSource.read()) }
            requestContext = lidContext
            lidMonitor.disableRenewal()
        } else {
            guard recovering || lidStatus.needsCleanup || lidBusy else { return }
            requestContext = lidContext
            lidMonitor.checkLastSleep()
            lidMonitor.stop()
        }
        policyCheckPending = false
        pendingCause = rechecking ? .policy : nil
        let action = rechecking ? "重新检查系统设置" :
            command == .stop ? "请求撤销" : command == .takeOver ? "开启合盖运行" : "优先沿用系统设置"
        history.record(action + " · " + requestContext)
        pendingBatteryRenewal = false
        pendingLidOn = command != .stop
        lidBusy = true
        lidWarning = nil
        requestTime = Date()
        lid.send(command)
    }

    private var effectiveProtections: Set<Kind> {
        // A disks-only session also needs idle system protection while the lid is closed.
        lidOn ? prefs.protections.union([.system]) : prefs.protections
    }

    private func lidResponse(_ command: LidCommand?, _ receipt: LidReceipt) {
        let status = receipt.status
        defer {
            if !lidOn { policyCheckPending = false }
            else { checkPendingPolicy() }
        }
        history.response(receipt, to: command, cause: pendingCause, context: requestContext, sent: requestTime)
        requestTime = nil
        pendingCause = nil
        if command == .renew && (status == .requested || status == .snapshotPending) {
            guard receipt.code == 0 else { return }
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
        case .unavailable: lidWarning = "无法读取合盖状态，请开盖后重试。"
        case .changed: lidWarning = "系统设置已变化，请重新打开合盖开关。"
        case .rejected: lidWarning = "合盖运行未开启，请保持开盖并重试。"
        case .renewalFailed: lidWarning = "合盖运行已中断，请保持开盖并重新开启。"
        case .disconnected:
            lidWarning = lid.retryAvailable
                ? "合盖运行已中断，请保持开盖，再打开一次开关。"
                : "合盖运行不可用，请保持开盖并重启应用。"
        case .restoreFailed: lidWarning = "未能关闭合盖运行，请保持开盖并重试。"
        }
        if let lidWarning { NSLog("%@", lidWarning) }
        if lidOn && (session == nil || crowded || count == nil) { setLid(.stop); return }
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
        history.begin(at: Date())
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
        if lidForNextSession {
            lidForNextSession = false
            if lidAllowed { setLid(prefs.lidCommand) }
            else { lidWarning = "合盖运行未开启，请保持开盖并重试。" }
        }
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
            let old = self.battery
            self.battery = source
            if old == nil || LidMaintenance.usesBattery(old) != LidMaintenance.usesBattery(source) {
                self.history.record("供电更新 · " + self.powerLabel(source))
            }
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
        lidForNextSession = false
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
        if wasRunning {
            history.finish(reason ?? (quitting ? "退出应用" : "手动结束会话"))
            discard()
        }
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
