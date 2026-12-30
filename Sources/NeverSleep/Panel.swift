import AppKit
import WakeCore

extension Kind {
    var name: String {
        switch self {
        case .system: "电脑保持运行"
        case .display: "屏幕保持常亮"
        case .disk: "防止硬盘休眠"
        }
    }
    func summary(for visible: Set<Kind>) -> String {
        switch self {
        case .system:
            return visible.contains(.display) ? "无人操作时，下载和导出也能继续" : "屏幕熄灭后，下载和导出也能继续"
        case .display:
            return "演示或阅读时，屏幕不会自动熄灭"
        case .disk:
            return visible == [.disk] ? "只开这一项，电脑仍可能自动休眠" : "录音或剪辑时，减少唤醒硬盘的等待"
        }
    }

    var symbol: String {
        switch self {
        case .system: "laptopcomputer"
        case .display: "display"
        case .disk: "externaldrive"
        }
    }
}

func duration(_ minutes: Int) -> String {
    minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes) 分钟"
}

/// Identity of the content below the clock. A clock tick alone only repaints the clock.
private struct PanelState: Equatable {
    let session, suspended: Session?
    let settings: Preferences
    let battery: PowerSource?
    let lid: LidStatus
    let lidMode: LidMode?
    let trial: LidTrial.Result?
    let sleepSeconds: Int?
    let busy, available, planned, checking, crowded: Bool
    let count: Int?
    let mode: Int
    let warning, message: String?

    @MainActor init(_ m: Model) {
        session = m.session
        suspended = m.suspended
        settings = m.prefs
        battery = m.battery
        lid = m.lidStatus
        lidMode = m.lidMode
        trial = m.lidTrial
        sleepSeconds = m.lidSleepSeconds
        busy = m.lidBusy
        available = m.canChooseLid
        planned = m.lidSwitchOn
        checking = m.checking
        crowded = m.crowded
        count = m.crowded ? m.count : nil
        mode = m.mode
        warning = m.lidWarning
        message = m.message
    }
}

final class Panel: SessionView {
    private let aurora = Aurora()
    private let settings: () -> Void
    private var current: PanelState?
    private let laptop = PowerSource.read() != .noBattery
    private lazy var lidSwitch = ActionSwitch("合盖后继续运行", false) { [weak self] value in
        guard let self else { return }
        self.model.chooseLid(value)
        self.refresh()
    }
    private lazy var minutes: NSTextField = {
        let field = NSTextField()
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.textColor = Palette.foreground
        field.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        field.alignment = .center
        field.setAccessibilityLabel("时长（分钟）")
        field.integerValue = model.minutes
        field.target = self
        field.action = #selector(editMinutes)
        return field
    }()
    private lazy var day = dateField(time: false)
    private lazy var clock = dateField(time: true)

    private func dateField(time: Bool) -> NSDatePicker {
        let field = NSDatePicker()
        field.datePickerStyle = .textField
        field.datePickerElements = time ? [.hourMinute] : [.yearMonthDay]
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.locale = Locale(identifier: "zh_Hans_CN")
        field.presentsCalendarOverlay = !time
        field.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        field.textColor = Palette.foreground
        field.setAccessibilityLabel(time ? "结束时间" : "结束日期")
        field.dateValue = model.end
        field.target = self
        field.action = #selector(editEnd)
        return field
    }

    var resized: ((NSSize) -> Void)?

    init(model: Model, settings: @escaping () -> Void) {
        self.settings = settings
        super.init(model, width: 352)
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    override func refresh() {
        if aurora.counter != model.time {
            aurora.counter = model.time
            aurora.setAccessibilityLabel(model.time.isEmpty ? "未开启" : "剩余时间 " + model.time)
        }
        let state = PanelState(model)
        guard state != current else { return }
        if state.session == nil && state.mode == 2 && (current?.mode != 2 || current?.session != nil) {
            if model.end <= Date() {
                model.end = Date().addingTimeInterval(3600)
            }
            day.dateValue = model.end
            clock.dateValue = model.end
        }
        current = state
        // Keep the switch attached during in-flight requests, including failures.
        subviews.filter { $0 !== lidSwitch }.forEach { $0.removeFromSuperview() }
        label("NeverSleep · 别大睡了！", x: 18, y: 16, width: 256, size: 15, weight: .bold)
        put(CommandButton("", symbol: "gearshape", help: "设置", action: settings), 285, 13, 26, 26)
            .keyEquivalent = ","
        put(CommandButton("", symbol: "power", help: "退出") { NSApp.terminate(nil) }, 312, 13, 26, 26)
            .keyEquivalent = "q"
        let diskOnly = model.prefs.visibleProtections(lidOn: model.lidSwitchOn) == [.disk]
        aurora.diskOnly = diskOnly
        aurora.setAccessibilityElement(true)
        aurora.setAccessibilityRole(.staticText)
        let unlimited = diskOnly ? "只防止硬盘休眠，直到手动停止" : "保持唤醒，直到手动结束"
        aurora.setAccessibilityLabel(model.session == nil ? "未开启" : model.session?.deadline == nil ? unlimited : "剩余时间 " + model.time)
        aurora.session = model.session
        put(aurora, 18, 52, 316, 88)
        var y: CGFloat = 155
        if let old = model.suspended, !old.expired(at: Date()) {
            label("上次运行意外中断", x: 16, y: y+4, width: 178)
            put(CommandButton("忽略", style: .tile) { [model] in model.discard() }, 208, y, 58, 26)
            put(CommandButton("继续", style: .tile) { [model] in model.resume(old) }, 274, y, 60, 26)
            y += 39
        }
        if model.session == nil { addTimeControls(&y) }
        line(18, y, 316)
        y += 15
        label("运行选项", x: 18, y: y, width: 120, size: 12, weight: .medium, color: Palette.muted)
        if case .battery(let battery) = model.battery {
            let charge = label("剩余电量：\(battery.percent)%", x: 173, y: y, width: 161, size: 12, color: Palette.muted)
            charge.alignment = .right
            charge.toolTip = battery.pluggedIn ? "已接电" : "电池供电"
        }
        y += 25
        addProtections(&y)
        if laptop || model.lidStatus.needsCleanup || model.lidBusy { addLid(&y) }
        else { lidSwitch.removeFromSuperview() }
        if model.battery == .unknown { addNote("暂时无法读取电量，低电量保护可能失效。", &y) }
        if model.crowded { addNote("暂时无法开启合盖运行，请保存工作后重启电脑。", &y) }
        if let warning = model.lidWarning { addNote(warning, &y) }
        if let message = model.message {
            put(CommandButton("", symbol: "xmark.circle", help: "关闭提示") { [model] in model.message = nil }, 310, y-2, 23, 21)
            y += notice(message, x: 17, y: y, width: 285, color: Palette.muted) + 12
        }
        if model.session == nil {
            let quick = model.mode == 0
            let start = diskOnly ? (quick ? "持续防止硬盘休眠" : "开始防止硬盘休眠") : (quick ? "一直保持唤醒" : "开始保持唤醒")
            put(CommandButton(start, symbol: quick ? "infinity" : "play.fill",
                              style: .primary) { [weak self] in self?.begin() }, 18, y, 316, 36)
            y += 50
        } else {
            put(CommandButton("停止", symbol: "stop.fill", style: .primary) { [model] in
                // A double click on Start must not immediately stop the session.
                if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
                model.stop()
            }, 18, y, 316, 36)
            y += 50
        }
        let size = NSSize(width: 352, height: y + 4)
        setFrameSize(size)
        resized?(size)
    }

    private func addProtections(_ y: inout CGFloat) {
        let visible = model.prefs.visibleProtections(lidOn: model.lidSwitchOn)
        let group = Surface()
        group.fill = Palette.surface
        group.radius = 12
        let height: CGFloat = 48
        put(group, 18, y, 316, CGFloat(Kind.allCases.count) * height)
        for (index, kind) in Kind.allCases.enumerated() {
            let top = CGFloat(index) * height
            let on = visible.contains(kind)
            let summary = kind.summary(for: visible)
            let row = ActionSwitch(kind.name, on) { [weak self] _ in
                self?.model.toggle(kind)
                self?.refresh()
            }
            row.isEnabled = model.prefs.canToggle(kind, lidOn: model.lidSwitchOn)
            let reason: String?
            if kind == .system && model.lidSwitchOn {
                reason = "合盖运行时必选"
            } else if kind == .system && visible.contains(.display) {
                reason = "屏幕常亮时必选"
            } else {
                reason = row.isEnabled ? nil : "至少保留一项"
            }
            row.setOption(kind, summary: summary, reason: reason)
            if index > 0 { group.line(42, top, 262) }
            group.put(row, 0, top, 316, height)
        }
        y += group.frame.height + 14
    }

    private func addTimeControls(_ y: inout CGFloat) {
        let group = Surface()
        group.fill = Palette.surface
        group.radius = 11
        put(group, 18, y, 316, 34)
        for (index, title) in ["快速开始", "自定时长", "结束时间"].enumerated() {
            let tab = CommandButton(title, style: .segment) { [weak self] in self?.selectMode(index) }
            tab.selected = model.mode == index
            tab.setAccessibilityRole(.radioButton)
            tab.setAccessibilityValue(NSNumber(value: tab.selected))
            put(tab, 21 + CGFloat(index) * 104, y + 3, index == 2 ? 102 : 101, 28)
        }
        y += 44
        switch model.mode {
        case 1:
            put(InputSurface(), 18, y, 316, 36)
            put(CommandButton("", symbol: "minus", help: "减少 1 分钟") { [weak self] in self?.step(-1) }, 22, y+2, 36, 32)
            put(minutes, 130, y+8, 55, 21)
            label("分钟", x: 188, y: y+9, width: 52, size: 13, color: Palette.muted)
            put(CommandButton("", symbol: "plus", help: "增加 1 分钟") { [weak self] in self?.step(1) }, 294, y+2, 36, 32)
            y += 40
        case 2:
            for (field, symbol, x, w) in [(day, "calendar", CGFloat(18), CGFloat(178)),
                                           (clock, "clock", CGFloat(204), CGFloat(130))] {
                let box = InputSurface()
                put(box, x, y, w, 36)
                let focus = CommandButton("", symbol: symbol, help: field === day ? "选择结束日期" : "编辑结束时间") { [weak field] in
                    guard let field else { return }
                    field.window?.makeFirstResponder(field)
                }
                put(focus, x+5, y+2, 30, 32)
                let size = field.fittingSize
                put(field, x+38, y+floor((36-size.height)/2), w-45, size.height)
            }
            y += 40
        default:
            let presets = model.prefs.presets
            let cols = max(1, min(4, presets.count))
            let width = (316 - CGFloat(cols-1)*8) / CGFloat(cols)
            for (i, n) in presets.enumerated() {
                let button = CommandButton(duration(n), style: .tile) { [model] in
                    model.start(until: Date().addingTimeInterval(Double(n) * 60))
                }
                if n > 999 && !n.isMultiple(of: 60) { button.font = .systemFont(ofSize: 10) }
                put(button, 18 + CGFloat(i % cols)*(width+8), y+CGFloat(i / cols)*38, width, 32)
            }
            y += CGFloat((presets.count + cols - 1) / cols)*38 + 2
        }
        y += 8
    }

    private func selectMode(_ next: Int) {
        guard model.mode != next else { return }
        window?.makeFirstResponder(nil)
        if model.mode == 1 { editMinutes() }
        if model.mode == 2 { editEnd() }
        model.mode = next
        refresh()
    }

    @objc private func editEnd() {
        let calendar = Calendar.current
        let time = calendar.dateComponents([.hour, .minute], from: clock.dateValue)
        if let end = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day.dateValue) {
            model.end = end
        }
    }

    @objc private func editMinutes() {
        if let value = Int(minutes.stringValue), (1...10080).contains(value) { model.minutes = value }
    }

    private func step(_ delta: Int) {
        window?.makeFirstResponder(nil)
        editMinutes()
        let value = max(1, min(10080, model.minutes + delta))
        minutes.integerValue = value
        model.minutes = value
    }

    private func begin() {
        window?.makeFirstResponder(nil)
        switch model.mode {
        case 1:
            guard let value = Int(minutes.stringValue), (1...10080).contains(value) else {
                model.message = "请输入 1 至 10080 分钟。"
                return
            }
            model.minutes = value
            model.start(until: Date().addingTimeInterval(Double(value) * 60))
        case 2:
            editEnd()
            model.start(until: model.end)
        default: model.start(until: nil)
        }
    }

    private func addNote(_ text: String, _ y: inout CGFloat) {
        y += notice(text, x: 17, y: y, width: 318, color: .systemOrange) + 12
    }

    private func addLid(_ y: inout CGFloat) {
        let failed = model.lidStatus == .restoreFailed
        let enabled = model.lidSwitchOn
        label("合盖后继续运行", x: 18, y: y+2, width: 182, weight: .medium)
        if failed && !model.lidBusy {
            put(CommandButton("重试关闭", style: .tile) { [model] in model.setLid(.stop) },
                207, y-1, 78, 24).isEnabled = !model.lidBusy
        } else if model.lidBusy {
            label(enabled ? "正在开启…" : "正在关闭…", x: 205, y: y+3, width: 80, size: 12, color: Palette.muted).alignment = .right
        }
        lidSwitch.update(on: enabled, enabled: model.canChooseLid)
        lidSwitch.toolTip = "只对本次生效。请先退出其他防休眠工具，合盖前锁屏并保持通风。"
        lidSwitch.frame = NSRect(x: 298, y: y, width: 37, height: 22)
        if lidSwitch.superview == nil { addSubview(lidSwitch) }
        y += 23
        if !model.lidBusy && !model.checking && model.count == nil {
            addNote("暂时无法检查电源状态，请稍后重试。", &y)
        } else if enabled && !failed {
            if case .slept = model.lidTrial, model.lidOn {
                let detail = model.lidSleepSeconds.map { "休眠了 \($0) 秒" } ?? "发生休眠"
                y += 5
                addNote("上次合盖时电脑\(detail)，请保持开盖。", &y)
            } else {
                let hint: String
                if model.session == nil {
                    hint = "下次开始时生效，合盖前请锁屏。"
                } else if LidMaintenance.usesBattery(model.battery) {
                    hint = model.prefs.lowBattery ? "电量低于 \(model.prefs.threshold)% 时自动结束，请保持通风。" :
                        "低电量保护已关闭，请注意电量和散热。"
                } else {
                    hint = "合盖前请锁屏，保持通风。"
                }
                label(hint, x: 18, y: y+3, width: 316, size: 11, color: Palette.muted)
                y += 20
            }
        }
        y += 13
    }
}
