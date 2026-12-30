import AppKit
import ServiceManagement
import WakeCore

final class SettingsView: Surface, NSTextFieldDelegate {
    private let newPreset = NSTextField()
    private let renewals = NSTextField(labelWithString: "")
    private var model: SettingsSnapshot
    private let send: (SettingsEdit) -> Void
    private let presetMessage = NSTextField(labelWithString: "")
    private var detailsVisible = false

    init(snapshot: SettingsSnapshot, send: @escaping (SettingsEdit) -> Void) {
        self.model = snapshot
        self.send = send
        super.init(frame: NSRect(x: 0, y: 0, width: 465, height: 1))
        newPreset.integerValue = 45
        newPreset.placeholderString = "1–10080"
        newPreset.setAccessibilityLabel("添加时长，单位为分钟")
        newPreset.isBezeled = false
        newPreset.isBordered = false
        newPreset.drawsBackground = false
        newPreset.textColor = Palette.foreground
        newPreset.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        newPreset.alignment = .center
        newPreset.delegate = self
        presetMessage.font = .systemFont(ofSize: 12)
        presetMessage.textColor = Palette.muted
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
            (detailsVisible && (prior.checking != snapshot.checking || prior.count != snapshot.count ||
                                prior.totals != snapshot.totals)) {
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
        let firstRequest = model.access == .unknown && !model.prefs.notify && !fallback
        let guide = model.requesting || firstRequest
        let more: CGFloat = guide ? 22 : fallback ? 65 : 0
        var y = group("通用", 18, (4 + extra + approval)*34 + more)
        func option(_ text: String, value: Bool, action: @escaping (Bool) -> Void) {
            label(text, x: 30, y: y+8, width: 340)
            put(ActionSwitch(text, value, action), 395, y+6, 39, 22)
            y += 34
        }
        option("登录时启动", value: model.launchAtLogin) { [send] in send(.login($0)) }
        if approval == 1 {
            label("还需在「登录项」中允许 NeverSleep 启动", x: 30, y: y+6, width: 278, size: 12, color: Palette.muted)
            put(CommandButton("打开登录项", style: .tile) { SMAppService.openSystemSettingsLoginItems() },
                318, y+1, 115, 28)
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
        if guide {
            let help = model.requesting ? "要接收提醒，请在系统提示中点「允许」。" :
                "首次开启时，macOS 会询问是否允许通知。"
            label(help, x: 30, y: y-2, width: 405, size: 12, color: Palette.muted)
            y += more
        } else if fallback {
            let menu = model.prefs.menuReminder == true
            let text = menu ? "正在使用菜单栏文字提醒，无需通知权限。" :
                model.access == .blocked ? "在「通知」中选择 NeverSleep，打开「允许通知」。" :
                "暂时无法启用通知，可重试或改用菜单栏提醒。"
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
            option("程序坞显示倒计时", value: model.prefs.showDockTime) { [send] in send(.dockTime($0)) }
        }
        y = group("电池保护", y+15, model.prefs.lowBattery ? 74 : 34)
        option("使用电池时，电量过低自动结束唤醒", value: model.prefs.lowBattery) { [send] in send(.lowBattery($0)) }
        if model.prefs.lowBattery {
            let level = model.prefs.threshold
            label("电量低于", x: 30, y: y+8, width: 194)
            put(InputSurface(), 312, y+1, 122, 30)
            put(CommandButton("", symbol: "minus", help: "降低电量限制") { [send] in
                send(.threshold(max(5, level-5)))
            }, 313, y+2, 32, 28).isEnabled = level > 5
            label("\(level)%", x: 346, y: y+7, width: 54, weight: .medium).alignment = .center
            put(CommandButton("", symbol: "plus", help: "提高电量限制") { [send] in
                send(.threshold(min(95, level+5)))
            }, 401, y+2, 32, 28).isEnabled = level < 95
            y += 40
        }
        y = addPresets(y + 15)
        y = addLidSettings(y + 15)
        if let message = model.message {
            y += notice(message, x: 22, y: y+10, width: 420, color: .systemOrange) + 10
        }
        setFrameSize(NSSize(width: 465, height: y+18))
        if editing && newPreset.isEnabled { window?.makeFirstResponder(newPreset) }
    }

    private func addPresets(_ top: CGFloat) -> CGFloat {
        let rows = CGFloat((model.prefs.presets.count+3)/4)
        var y = group("快速开始", top, 54 + rows*35)
        label("最多 8 个时长", x: 262, y: top+1, width: 182, size: 12, color: Palette.muted).alignment = .right
        for (i, n) in model.prefs.presets.enumerated() {
            let remove = "移除" + duration(n)
            let x = 31 + CGFloat(i%4)*103, row = y + 10 + CGFloat(i/4)*35
            let chip = Surface()
            chip.fill = Palette.selection
            chip.radius = 9
            put(chip, x, row, 94, 28)
            let size: CGFloat = n > 999 && !n.isMultiple(of: 60) ? 10 : 12
            label(duration(n), x: x+2, y: row + (size < 12 ? 6 : 5), width: 66,
                  size: size, weight: .medium, color: Palette.selectedText).alignment = .center
            put(CommandButton("", symbol: "xmark", help: remove) { [send] in
                send(.remove(n))
            }, x+66, row, 27, 28)
        }
        y += rows * 35
        let full = model.prefs.presets.count >= 8
        newPreset.isEnabled = !full
        let input = InputSurface(frame: .zero)
        put(input, 31, y+10, 88, 32)
        input.put(newPreset, 5, 7, 78, 19)
        label("分钟", x: 124, y: y+16, width: 38, size: 12, color: Palette.muted)
        if full {
            label("已满，移除一个时长后可添加", x: 164, y: y+16, width: 184, size: 12, color: Palette.muted)
        } else {
            put(presetMessage, 164, y+16, 184, 20)
        }
        let add = CommandButton("添加", symbol: "plus", style: .tile) { [weak self] in self?.addPreset() }
        add.isEnabled = !full
        put(add, 353, y+10, 81, 32)
        return y + 54
    }

    private func addLidSettings(_ top: CGFloat) -> CGFloat {
        let height: CGFloat = detailsVisible ? 264 : 52
        let y = group("合盖", top, height)
        put(CommandButton("查看合盖记录", symbol: "clock.arrow.circlepath", style: .tile) { [weak self] in
            guard let self, let window = self.window, window.attachedSheet == nil else { return }
            HistoryView { [weak self] in self?.model.history ?? LidHistory() }.present(in: window)
        }, 31, y+10, 136, 32)
        let details = CommandButton("技术详情", symbol: detailsVisible ? "chevron.down" : "chevron.right") { [weak self] in
            guard let self else { return }
            self.detailsVisible.toggle()
            self.refresh()
            self.scrollToVisible(NSRect(x: 0, y: top, width: 445, height: self.bounds.height - top))
        }
        details.setAccessibilityValue(detailsVisible ? "已展开" : "已折叠")
        put(details, 336, y+10, 98, 32)
        guard detailsVisible else { return y + height }

        line(31, y+52, 403)
        let name = "优先沿用系统设置"
        label(name, x: 30, y: y+65, width: 340)
        put(ActionSwitch(name, model.prefs.preferSystemLid == true) { [send] in send(.preferSystemLid($0)) },
            395, y+63, 39, 22)
        _ = notice("下次开启合盖运行时，若系统已经允许合盖运行，就不再重复设置。\n请勿同时使用其他防休眠工具。", x: 30, y: y+90, width: 405, color: Palette.muted)
        line(31, y+135, 403)
        label("RootDomainUserClient", x: 30, y: y+146, width: 270).toolTip = "整台 Mac 的电源管理连接数"
        let count = model.checking ? "…" : (model.count.map(String.init) ?? "读取失败")
        label(count, x: 296, y: y+146, width: 100, color: Palette.muted).alignment = .right
        put(CommandButton("", symbol: "arrow.clockwise", help: "刷新") { [send] in send(.refresh) },
            403, y+142, 27, 27).isEnabled = !model.checking
        label("断言 · 持有 / 创建 / 释放", x: 30, y: y+175, width: 257)
        label(model.totals, x: 290, y: y+175, width: 142, color: Palette.muted).alignment = .right
        label("合盖补发 · 总计 / 电池合盖期间", x: 30, y: y+204, width: 258)
        put(renewals, 290, y+204, 142, 20)
        _ = notice("整机连接数达到 900 或无法读取时，不能开启合盖运行。",
                   x: 30, y: y+234, width: 405, color: Palette.muted)
        return y + height
    }

    func controlTextDidChange(_ notification: Notification) {
        presetMessage.stringValue = ""
    }

    @objc private func addPreset() {
        guard model.prefs.presets.count < 8 else { return }
        guard let n = Int(newPreset.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...10080).contains(n) else {
            presetMessage.stringValue = "请输入 1 至 10080 的整数"
            return
        }
        guard !model.prefs.presets.contains(n) else {
            presetMessage.stringValue = "已添加这个时长"
            return
        }
        presetMessage.stringValue = ""
        newPreset.stringValue = ""
        send(.add(n))
    }
}
