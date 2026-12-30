import AppKit
import WakeCore

extension Kind {
    var name: String {
        switch self {
        case .system: "系统"
        case .display: "显示器"
        case .disk: "磁盘"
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
    let busy, available, tracking, crowded: Bool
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
        available = m.lidAllowed
        tracking = m.trackingAvailable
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
    private var confirming: Session?
    private lazy var minutes: NSTextField = {
        let field = NSTextField()
        field.alignment = .center
        field.setAccessibilityLabel("持续分钟数")
        field.integerValue = model.minutes
        field.target = self
        field.action = #selector(editMinutes)
        return field
    }()
    private lazy var picker: NSDatePicker = {
        let view = NSDatePicker()
        view.datePickerStyle = .textFieldAndStepper
        view.datePickerElements = [.yearMonthDay, .hourMinute]
        view.locale = Locale(identifier: "zh_Hans_CN")
        view.dateValue = model.end
        view.target = self
        view.action = #selector(editEnd)
        return view
    }()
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
            aurora.setAccessibilityLabel(model.time.isEmpty ? "待机中" : "剩余时间 " + model.time)
        }
        let state = PanelState(model)
        guard state != current else { return }
        current = state
        if confirming != model.session || model.lidStatus == .restoreFailed { confirming = nil }
        subviews.forEach { $0.removeFromSuperview() }
        label("NeverSleep", x: 16, y: 16, width: 200, size: 15, weight: .bold)
        put(CommandButton("", symbol: "gearshape", help: "设置", action: settings), 285, 13, 26, 26)
            .keyEquivalent = ","
        put(CommandButton("", symbol: "power", help: "退出") { NSApp.terminate(nil) }, 312, 13, 26, 26)
            .keyEquivalent = "q"
        aurora.setAccessibilityElement(true)
        aurora.setAccessibilityRole(.staticText)
        aurora.setAccessibilityLabel(model.session == nil ? "待机中" : model.session?.deadline == nil ? "保持唤醒，直到手动结束" : "剩余时间 " + model.time)
        aurora.session = model.session
        put(aurora, 18, 52, 316, 88)
        var y: CGFloat = 155
        if let old = model.suspended, !old.expired(at: Date()) {
            label("上次会话意外中断", x: 16, y: y+4, width: 178)
            put(CommandButton("忽略", style: .tile) { [model] in model.discard() }, 208, y, 58, 26)
            put(CommandButton("继续", style: .tile) { [model] in model.resume(old) }, 274, y, 60, 26)
            y += 39
        }
        if model.session == nil { addStartControls(&y) }
        line(18, y, 316)
        y += 15
        label("保持唤醒", x: 16, y: y, width: 120, size: 12, weight: .medium, color: Palette.muted)
        if case .battery(let battery) = model.battery {
            let icon = battery.pluggedIn ? "powerplug" : "battery.75"
            let batteryView = NSImageView()
            batteryView.image = NSImage(systemSymbolName: icon, accessibilityDescription: battery.pluggedIn ? "已接电" : "电池")
            batteryView.contentTintColor = Palette.muted
            put(batteryView, 266, y-1, 21, 18)
            label("\(battery.percent)%", x: 288, y: y, width: 47, size: 12, color: Palette.muted).alignment = .right
        }
        y += 29
        for (i, kind) in Kind.allCases.enumerated() {
            let required = model.lidOn && kind == .system
            let help = required ? "合盖期间需要系统保持唤醒。关闭合盖选项后恢复原选择。" :
                kind == .disk ? "请求磁盘保持运转，包括支持此功能的外置盘。" : "至少保留一项。显示器保持唤醒时，系统也会保持唤醒。"
            let tile = CommandButton(kind.name, symbol: kind.symbol, style: .tile, help: help) { [model] in model.toggle(kind) }
            tile.selected = required || model.prefs.protections.contains(kind)
            tile.isEnabled = !required
            tile.setAccessibilityValue(required ? "合盖时保持开启" : (tile.selected ? "开" : "关"))
            put(tile, 18 + CGFloat(i)*108, y, 100, 32)
        }
        y += 46
        if model.session != nil || model.lidStatus.needsCleanup || model.lidBusy { addLid(&y) }
        if model.battery == .unknown { addNote("电池读数不可用，低电量保护和供电分类暂不可用。", &y) }
        if model.crowded { addNote("电源管理资源紧张（\(model.count ?? 0)），合盖功能已停用。请保存工作并重启。", &y) }
        if let warning = model.lidWarning { addNote(warning, &y) }
        if let message = model.message {
            put(CommandButton("", symbol: "xmark.circle", help: "关闭提示") { [model] in model.message = nil }, 310, y-2, 23, 21)
            y += notice(message, x: 17, y: y, width: 285, color: Palette.muted) + 12
        }
        if model.session != nil {
            put(CommandButton("结束会话", symbol: "stop.fill", style: .primary) { [model] in
                // A newly repositioned button must not catch the second click of a mode change.
                if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
                model.stop()
            }, 18, y, 316, 35)
            y += 49
        }
        let size = NSSize(width: 352, height: y + 4)
        setFrameSize(size)
        resized?(size)
    }

    private func addStartControls(_ y: inout CGFloat) {
        let mode = NSSegmentedControl(labels: ["快速开始", "定时", "指定时间"], trackingMode: .selectOne,
                                      target: self, action: #selector(selectMode(_:)))
        mode.selectedSegment = model.mode
        mode.selectedSegmentBezelColor = NSColor(rgb: 0x6452D8)
        mode.segmentDistribution = .fillEqually
        mode.segmentStyle = .rounded
        put(mode, 16, y-3, 320, 26)
        y += 32
        switch model.mode {
        case 1:
            label("持续", x: 66, y: y+5, width: 36)
            put(minutes, 106, y+1, 80, 25)
            label("分钟", x: 194, y: y+5, width: 46)
            let spin = NSStepper()
            spin.minValue = 1
            spin.maxValue = 10080
            spin.valueWraps = false
            spin.integerValue = model.minutes
            spin.target = self
            spin.action = #selector(step(_:))
            put(spin, 248, y, 17, 27)
            y += 40
        case 2:
            label("结束于", x: 16, y: y+5, width: 58)
            put(picker, 75, y, 259, 26)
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
                put(button, 18 + CGFloat(i % cols)*(width+8), y+CGFloat(i / cols)*36, width, 28)
            }
            y += CGFloat((presets.count + cols - 1) / cols)*36 + 4
        }
        let quick = model.mode == 0
        put(CommandButton(quick ? "无限期保持唤醒" : "开始保持唤醒", symbol: quick ? "infinity" : "play.fill",
                          style: .primary) { [weak self] in self?.begin() }, 18, y, 316, 35)
        y += 50
    }

    @objc private func selectMode(_ sender: NSSegmentedControl) {
        window?.makeFirstResponder(nil)
        if model.mode == 1 { editMinutes() }
        if model.mode == 2 { editEnd() }
        model.mode = sender.selectedSegment
    }
    @objc private func editEnd() { model.end = picker.dateValue }
    @objc private func editMinutes() {
        if let value = Int(minutes.stringValue), (1...10080).contains(value) {
            model.minutes = value
            subviews.compactMap { $0 as? NSStepper }.first?.integerValue = value
        }
    }
    @objc private func step(_ sender: NSStepper) {
        minutes.integerValue = sender.integerValue
        model.minutes = sender.integerValue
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
        if confirming != nil {
            let currentMode = model.lidMode
            let title = currentMode == nil ? "请选择本次合盖模式" : "切换合盖模式"
            label(title, x: 16, y: y+3, width: 170, weight: .semibold, color: Palette.selectedText)
            if let mode = currentMode {
                let text = mode == .takeOver ? "当前：主动接管" : "当前：自动跟随"
                label(text, x: 190, y: y+4, width: 144, size: 12, color: Palette.muted).alignment = .right
            }
            y += 29
            for (i, mode) in [LidMode.takeOver, .automatic].enumerated() {
                let title = mode == .takeOver ? "主动接管" : "自动跟随"
                let selected = mode == currentMode
                let button = CommandButton(title, symbol: selected ? "checkmark" : nil,
                    style: selected || (currentMode == nil && mode == .takeOver) ? .primary : .tile) { [weak self] in
                        self?.choose(mode)
                    }
                button.setAccessibilityValue(selected ? "当前模式" : "可选择")
                button.isEnabled = model.lidAllowed
                put(button, 18 + CGFloat(i)*113, y, 105, 30)
            }
            let cancel = CommandButton("取消", style: .tile) { [weak self] in self?.dismissChoice() }
            cancel.keyEquivalent = "\u{1b}"
            put(cancel, 244, y, 90, 30)
            y += 39
            let warning = "主动接管在开盖、合盖时均持续补发，结束时清除共享请求。请先退出同类工具。自动跟随仅按系统状态接管。合盖前请锁屏、保持通风，切勿装包。"
            y += notice(warning, x: 16, y: y, width: 318, color: Palette.muted) + 12
            return
        }
        label("合盖保持唤醒", x: 16, y: y+3, width: 175, weight: .medium)
        if model.lidStatus == .restoreFailed {
            put(CommandButton("重试撤销", style: .tile) { [model] in model.setLid(.stop) }, 244, y, 90, 24)
        } else {
            if model.lidOn && !model.lidBusy {
                let change = CommandButton("切换模式", style: .tile) { [weak self] in self?.confirm() }
                change.isEnabled = model.lidAllowed
                put(change, 212, y, 76, 23)
            } else {
                label(model.lidBusy ? "处理中" : model.checking ? "检测中" : "选择模式", x: 210, y: y+4, width: 78, size: 12, color: Palette.muted).alignment = .right
            }
            let toggle = LidSwitch(model.lidOn) { [weak self] enabled in
                if enabled { self?.confirm() } else { self?.model.setLid(.stop) }
            }
            toggle.isEnabled = !model.lidBusy && (model.lidOn || model.lidAllowed)
            put(toggle, 297, y+1, 37, 22)
        }
        y += 34
        if !model.lidOn && !model.lidBusy && !model.checking && model.count == nil {
            addNote("电源连接数暂不可用，请在设置的诊断区刷新后重试。", &y)
        }
        if model.lidOn && !model.lidBusy {
            let mode = model.lidMode == .takeOver ? "主动接管" : "自动跟随"
            let result = model.lidStatus == .following ? "沿用系统设置" :
                model.lidMode == .takeOver ? "持续补发中" : "已提交合盖防休眠请求"
            label(mode + " · " + result, x: 16, y: y, width: 316, size: 12,
                  weight: .medium, color: Palette.selectedText)
            y += 23
            if model.lidMode == .takeOver && LidMaintenance.usesBattery(model.battery) {
                let cutoff = model.prefs.lowBattery ? "低于 \(model.prefs.threshold)% 自动停止" : "低电量保护已关闭"
                label("电池供电 · " + cutoff, x: 16, y: y, width: 318, size: 12, color: Palette.muted)
                y += 23
            }
            switch model.lidTrial {
            case .slept:
                let detail = model.lidSleepSeconds.map { "系统睡眠了 \($0) 秒" } ?? "检测到系统睡眠"
                addNote("上次合盖期间\(detail)。请保持开盖并检查供电。", &y)
            case .noSleepObserved(let seconds):
                y += notice("上次合盖 \(seconds) 秒，未检测到系统睡眠。", x: 16, y: y, width: 318, color: Palette.selectedSymbol) + 10
            default:
                let hint = model.lidTrial == .tooShort ? "合盖时间较短。请合盖至少 10 秒再打开。" :
                    model.trackingAvailable ? "开盖后可查看是否睡眠，详情见设置里的合盖记录。" : "合盖事件不可用，无法验证实际效果。"
                y += notice(hint, x: 16, y: y, width: 318, color: Palette.muted) + 10
            }
        }
    }

    private func confirm() {
        guard confirming == nil, model.lidAllowed else { return }
        confirming = model.session
        current = nil
        refresh()
    }

    private func dismissChoice() {
        guard confirming != nil else { return }
        confirming = nil
        current = nil
        refresh()
    }

    private func choose(_ mode: LidMode) {
        guard let confirming, confirming == model.session, model.lidAllowed else { return }
        if mode == model.lidMode { dismissChoice(); return }
        self.confirming = nil
        model.setLid(mode.command)
        current = nil
        refresh()
    }
}
