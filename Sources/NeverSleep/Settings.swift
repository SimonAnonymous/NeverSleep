import AppKit
import ServiceManagement
import WakeCore

final class SettingsView: Surface {
    private let newPreset = NSTextField()
    private let renewals = NSTextField(labelWithString: "")
    private var model: SettingsSnapshot
    private let send: (SettingsEdit) -> Void
    private var showInputError = false

    init(snapshot: SettingsSnapshot, send: @escaping (SettingsEdit) -> Void) {
        self.model = snapshot
        self.send = send
        super.init(frame: NSRect(x: 0, y: 0, width: 465, height: 1))
        newPreset.integerValue = 45
        newPreset.placeholderString = "1 至 10080"
        newPreset.setAccessibilityLabel("分钟")
        newPreset.target = self
        newPreset.action = #selector(addPreset)
        renewals.alignment = .right
        renewals.textColor = Palette.muted
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    private func group(_ title: String, _ y: CGFloat, _ height: CGFloat) -> CGFloat {
        label(title, x: 20, y: y, width: 390, size: 13, weight: .semibold)
        let surface = Surface()
        surface.fill = Palette.surface
        surface.radius = 10
        put(surface, 20, y+25, 425, height)
        return y+25
    }

    func update(_ snapshot: SettingsSnapshot) {
        let prior = model
        model = snapshot
        renewals.stringValue = "\(snapshot.renewals) / \(snapshot.batteryRenewals)"
        if prior.prefs != snapshot.prefs || prior.launchAtLogin != snapshot.launchAtLogin ||
            prior.access != snapshot.access || prior.requesting != snapshot.requesting ||
            prior.approval != snapshot.approval || prior.message != snapshot.message ||
            prior.checking != snapshot.checking || prior.count != snapshot.count || prior.totals != snapshot.totals {
            refresh()
        }
    }

    private func refresh() {
        renewals.stringValue = "\(model.renewals) / \(model.batteryRenewals)"
        let editing = newPreset.currentEditor() != nil
        if editing { window?.makeFirstResponder(nil) }
        subviews.forEach { $0.removeFromSuperview() }
        let extra: CGFloat = model.prefs.showDock ? 1 : 0
        let approval: CGFloat = model.approval ? 1 : 0
        let fallback = model.access == .blocked || model.access == .unavailable || model.prefs.menuReminder == true
        let more: CGFloat = fallback && !model.requesting ? 65 : 0
        var y = group("通用", 18, (4 + extra + approval)*34 + more)
        func option(_ text: String, value: Bool, action: @escaping (Bool) -> Void) {
            label(text, x: 30, y: y+8, width: 340)
            put(ActionSwitch(text, value, action), 395, y+6, 39, 22)
            y += 34
        }
        option("登录时启动", value: model.launchAtLogin) { [send] in send(.login($0)) }
        if approval == 1 {
            put(CommandButton("在系统设置中允许登录项", style: .tile) { SMAppService.openSystemSettingsLoginItems() }, 31, y+2, 230, 28)
            y += 34
        }
        label("开始和结束时通知", x: 30, y: y+8, width: 190)
        if model.requesting {
            label("等待系统授权…", x: 242, y: y+9, width: 191, size: 12, color: Palette.muted).alignment = .right
        } else {
            if model.prefs.notify {
                put(CommandButton("测试通知", style: .tile) { [send] in send(.previewReminder) }, 300, y+4, 83, 26)
            }
            put(ActionSwitch("开始和结束时通知", model.prefs.notify) { [send] value in send(.notify(value)) },
                395, y+6, 39, 22)
        }
        y += 34
        if more > 0 {
            let menu = model.prefs.menuReminder == true
            let text = menu ? "已改用菜单栏文字提醒。可用上方开关重新申请系统通知。" :
                model.access == .blocked ? "系统未允许通知。请在系统设置中允许 NeverSleep 通知。" :
                "系统未能完成授权。可重新开启，或改用菜单栏文字提醒。"
            _ = notice(text, x: 30, y: y, width: 405, color: Palette.muted)
            put(CommandButton("打开通知设置", style: .tile) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }, 30, y+29, 114, 26)
            put(CommandButton(menu ? "关闭菜单栏提醒" : "改用菜单栏提醒", style: .tile) { [send] in
                send(.menuReminder(!menu))
            }, 155, y+29, 130, 26)
            if menu {
                put(CommandButton("测试提醒", style: .tile) { [send] in send(.previewReminder) }, 296, y+29, 91, 26)
            }
            y += more
        }
        option("菜单栏显示倒计时", value: model.prefs.showMenuTime) { [send] in send(.menuTime($0)) }
        option("在程序坞中显示", value: model.prefs.showDock) { [send] in send(.dock($0)) }
        if model.prefs.showDock {
            option("程序坞显示剩余时间", value: model.prefs.showDockTime) { [send] in send(.dockTime($0)) }
        }
        y = group("电池保护", y+15, model.prefs.lowBattery ? 68 : 34)
        option("使用电池且电量过低时结束会话", value: model.prefs.lowBattery) { [send] in send(.lowBattery($0)) }
        if model.prefs.lowBattery {
            label("电量低于 \(model.prefs.threshold)%", x: 30, y: y+8, width: 320)
            let spin = NSStepper()
            spin.minValue = 5
            spin.maxValue = 95
            spin.increment = 5
            spin.valueWraps = false
            spin.integerValue = model.prefs.threshold
            spin.target = self
            spin.action = #selector(threshold(_:))
            spin.setAccessibilityLabel("电池阈值")
            put(spin, 413, y+3, 18, 28)
            y += 34
        }
        let rows = CGFloat((model.prefs.presets.count+3)/4)
        y = group("快速开始 · 最多 8 个预设", y+15, 45+rows*30)
        for (i,n) in model.prefs.presets.enumerated() {
            let button = CommandButton(duration(n) + "  ×", help: "移除预设") { [send] in
                send(.remove(n))
            }
            button.selected = true
            put(button, 25+CGFloat(i%4)*103, y+5+CGFloat(i/4)*30, 103, 27)
        }
        y += rows*30
        label("分钟", x: 30, y: y+13, width: 42)
        put(newPreset, 82, y+9, 78, 25)
        if showInputError { label("请填 1 至 10080 的新时长", x: 168, y: y+14, width: 170, size: 11, color: Palette.muted) }
        let add = CommandButton("添加", style: .tile) { [weak self] in self?.addPreset() }
        add.isEnabled = model.prefs.presets.count < 8
        put(add, 361, y+9, 71, 25)
        y += 45
        y = group("诊断", y+15, 158)
        label("RootDomainUserClient", x: 30, y: y+9, width: 270)
        let count = model.checking ? "…" : (model.count.map(String.init) ?? "读取失败")
        label(count, x: 296, y: y+9, width: 100, color: Palette.muted).alignment = .right
        put(CommandButton("", symbol: "arrow.clockwise", help: "刷新") { [send] in send(.refresh) },
            403, y+4, 27, 27).isEnabled = !model.checking
        label("断言 · 持有 / 创建 / 释放", x: 30, y: y+40, width: 257)
        label(model.totals, x: 290, y: y+40,
              width: 142, color: Palette.muted).alignment = .right
        label("合盖补发 · 总计 / 电池合盖期间", x: 30, y: y+69, width: 258)
        put(renewals, 290, y+69, 142, 20)
        put(CommandButton("查看合盖记录", style: .tile) { [weak self] in
            guard let self, let window = self.window, window.attachedSheet == nil else { return }
            HistoryView { [weak self] in self?.model.history ?? LidHistory() }.present(in: window)
        }, 30, y+100, 126, 30)
        _ = notice("整机连接数达到 900 或无法读取计数时，不允许开启合盖模式。",
                   x: 170, y: y+99, width: 260, color: Palette.muted)
        y += 167
        if let message = model.message {
            y += notice(message, x: 22, y: y, width: 420, color: .systemOrange)
        }
        setFrameSize(NSSize(width: 465, height: y+14))
        if editing { window?.makeFirstResponder(newPreset) }
    }

    @objc private func threshold(_ spin: NSStepper) { send(.threshold(spin.integerValue)) }
    @objc private func addPreset() {
        guard model.prefs.presets.count < 8 else { return }
        if let n = Int(newPreset.stringValue), (1...10080).contains(n), !model.prefs.presets.contains(n) {
            showInputError = false
            send(.add(n))
        } else {
            showInputError = true
            refresh()
        }
    }
}
