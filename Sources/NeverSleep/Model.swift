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
    @Published private(set) var lidOn = false
    @Published private(set) var lidBusy = false
    @Published private(set) var login = SMAppService.mainApp.status
    @Published var settingsTab = 0
    @Published var mode = 0
    @Published var minutes = 45
    @Published var end = Date().addingTimeInterval(3600)
    @Published var confirmLid = false
    @Published var newPreset = 45
    @Published var message: String?
    @Published var lidWarning: String?
    @Published var prefs: Preferences {
        didSet { update(from: oldValue) }
    }

    var render: (() -> Void)?
    private let defaults: UserDefaults
    private let notices = Notices()
    private let lid = LidClient()
    private let monitor = BatteryMonitor()
    private var assertions = Assertions(SystemDriver())
    private var deadlineTimer: Timer?
    private var uiTimer: Timer?
    private var healthTimer: Timer?
    private var settingsTask: Task<Void, Never>?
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
        lid.onReply = { [weak self] code in self?.lidResponse(code) }
        if recoverLid, FileManager.default.fileExists(atPath: Storage.journal.path) {
            recovering = true
            setLid(false)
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
                if lidOn && !lidBusy { setLid(false) }
            }
        }
    }

    func setLid(_ value: Bool) {
        #if DEBUG
        if CommandLine.arguments.contains("--check-ui") { return }
        #endif
        if value {
            guard session != nil, !lidBusy, let count, count < Health.caution else { return }
        }
        guard value || recovering || lidOn || lidBusy else { return }
        lidBusy = true
        lidWarning = nil
        lid.set(value)
    }

    private func lidResponse(_ code: UInt8) {
        lidBusy = false
        recovering = false
        lidOn = code == 1 || code == 3
        switch code {
        case 0, 1: lidWarning = nil
        case 5: lidWarning = "系统当前已设置合盖不触发休眠，本应用未改动原设置。"
        case 2: lidWarning = "合盖模式不可用，已保留系统原有设置。"
        default: lidWarning = "无法确认合盖状态，请退出并重新打开应用检查恢复情况。"
        }
        if let lidWarning { NSLog("%@", lidWarning) }
        if code == 1 && (session == nil || crowded) { setLid(false) }
    }

    private func update(from previous: Preferences) {
        guard prefs != previous else { return }
        if let data = try? JSONEncoder().encode(prefs) { defaults.set(data, forKey: "preferences") }
        if session != nil {
            if previous.protections != prefs.protections {
                do { try assertions.apply(prefs.protections) }
                catch { stop(); message = "操作未完成，" + error.localizedDescription }
            }
            if previous.lowBattery != prefs.lowBattery || previous.threshold != prefs.threshold {
                configureBattery()
            }
        }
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
        message = nil
        if prefs.lowBattery, case .battery(let reading) = PowerSource.read(), reading.shouldStop(prefs) {
            message = batteryStop
            return
        }
        do { try assertions.apply(prefs.protections) }
        catch { message = "操作未完成，" + error.localizedDescription; return }
        discard()
        session = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: "session") }
        configureBattery()
        guard session != nil else { return }
        if next.deadline != nil {
            uiTimer = timer(1, #selector(tick), tolerance: 0.15)
            scheduleDeadline()
        }
        healthTimer = timer(300, #selector(refreshHealth), tolerance: 15)
        tick()
        if prefs.notify { notices.post("已开始保持唤醒") }
    }

    private var batteryStop: String {
        "电量低于 \(prefs.threshold)%，已停止保持唤醒。"
    }

    private func configureBattery() {
        monitor.stop()
        battery = nil
        guard prefs.lowBattery, session != nil else { return }
        monitor.start { [weak self] source in
            guard let self else { return }
            self.battery = source
            if case .battery(let value) = source, value.shouldStop(self.prefs) {
                self.stop(reason: self.batteryStop)
            } else if source == .unknown { NSLog("Battery data unavailable") }
        }
    }

    private func timer(_ seconds: Double, _ action: Selector, tolerance: Double) -> Timer {
        let timer = Timer(timeInterval: seconds, target: self, selector: action, userInfo: nil, repeats: true)
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    @objc private func refreshHealth() { checkHealth() }

    @objc private func tick() {
        time = session?.countdown(at: Date()) ?? ""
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
        confirmLid = false
        for timer in [uiTimer, deadlineTimer, healthTimer] { timer?.invalidate() }
        uiTimer = nil
        deadlineTimer = nil
        healthTimer = nil
        monitor.stop()
        battery = nil
        if !recovering && (lidOn || lidBusy) { setLid(false) }
        session = nil
        time = ""
        if wasRunning { discard() }
        message = reason
        do { try assertions.apply([]) }
        catch { message = "操作未完成，" + error.localizedDescription + "，请退出应用" }
        if wasRunning && prefs.notify && !quitting { notices.post(reason ?? "已结束保持唤醒") }
        if quitting { lid.finish() }
        render?()
    }

    func refreshLogin() { login = SMAppService.mainApp.status }
    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { message = "操作未完成，" + error.localizedDescription }
        refreshLogin()
    }

    func notifications(_ enabled: Bool) {
        settingsTask?.cancel()
        if !enabled { prefs.notify = false; return }
        settingsTask = Task {
            do {
                let allowed = try await notices.request()
                guard !Task.isCancelled else { return }
                prefs.notify = allowed
                if !allowed { message = "请在系统设置中允许通知。" }
            } catch { message = "操作未完成，" + error.localizedDescription }
        }
    }
}
