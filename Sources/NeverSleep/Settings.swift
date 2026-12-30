import SwiftUI
import ServiceManagement
import WakeCore

struct SettingsView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Tabs(titles: ["通用", "预设", "诊断"], selection: $model.settingsTab)
            if model.settingsTab == 0 {
                general
            } else if model.settingsTab == 1 {
                presets
            } else {
                diagnostics
            }
            if let message = model.message, message.hasPrefix("操作未完成") || message.hasPrefix("请在系统设置") {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).toggleStyle(.switch).controlSize(.small).tint(Color.sea)
        .padding(.horizontal, 24).padding(.vertical, 14)
        .frame(width: 430, height: 400, alignment: .topLeading)
        .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
    }

    private func option(_ label: String, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            HStack { Text(label); Spacer() }
        }
    }

    private var general: some View {
        VStack(spacing: 14) {
            option("登录时启动", Binding(
                get: { model.login == .enabled || model.login == .requiresApproval }, set: model.setLogin))
            if model.login == .requiresApproval {
                Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
            }
            option("开始和结束时通知", Binding(get: { model.prefs.notify }, set: model.notifications))
            option("菜单栏显示倒计时", $model.prefs.showMenuTime)
            option("在程序坞中显示", $model.prefs.showDock)
            if model.prefs.showDock { option("程序坞显示剩余时间", $model.prefs.showDockTime) }
            Divider()
            option("使用电池且电量过低时结束会话", $model.prefs.lowBattery)
            if model.prefs.lowBattery {
                HStack {
                    Text("停止阈值")
                    Spacer()
                    Text("低于 \(model.prefs.threshold)%").monospacedDigit()
                    Stepper("", value: $model.prefs.threshold, in: 5...95, step: 5).labelsHidden()
                }
            }
        }
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("最多添加 8 个常用时长，点击 × 移除。").foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                ForEach(model.prefs.presets, id: \.self) { n in
                    HStack {
                        Text(duration(n)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer()
                        Button { model.prefs.presets.removeAll { $0 == n } } label: {
                            Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help("移除预设")
                    }
                    .padding(10).background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            Divider()
            HStack {
                TextField("分钟", value: $model.newPreset, format: .number.grouping(.never))
                    .controlSize(.regular).textFieldStyle(.roundedBorder).frame(width: 94)
                Text("分钟")
                Spacer()
                Button("添加预设") { model.prefs.presets = (model.prefs.presets + [model.newPreset]).sorted() }
                    .controlSize(.regular).disabled(!(1...10080).contains(model.newPreset) ||
                        model.prefs.presets.contains(model.newPreset) || model.prefs.presets.count >= 8)
            }
            Text("支持 1 至 10080 分钟，重复时长无需再添加。").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("系统电源管理连接")
                Spacer()
                Text(model.checking ? "…" : (model.count.map(String.init) ?? "读取失败"))
                Button { model.checkHealth() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.checking).help("刷新")
            }
            Text("RootDomainUserClient 是整机计数，包含其他程序。达到 900 或读数不可用时，无法开启合盖模式。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack { Text("当前持有的防休眠断言"); Spacer(); Text(String(model.totals.2)).monospacedDigit() }
            HStack { Text("本次运行已创建"); Spacer(); Text(String(model.totals.0)).monospacedDigit() }
            HStack { Text("本次运行已释放"); Spacer(); Text(String(model.totals.1)).monospacedDigit() }
            Divider()
            Text("合盖模式仅在当前会话中手动开启。普通会话不会改动合盖设置。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
