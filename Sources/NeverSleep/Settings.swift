import SwiftUI
import ServiceManagement
import WakeCore

struct SettingsView: View {
    @ObservedObject var model: Model
    @Environment(\.colorScheme) private var scheme
    private var palette: Palette { Palette(scheme: scheme) }

    var body: some View {
        Form {
            Section("通用") {
                Toggle("登录时启动", isOn: Binding(
                    get: { model.login == .enabled || model.login == .requiresApproval }, set: model.setLogin))
                if model.login == .requiresApproval {
                    Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle("开始和结束时通知",
                       isOn: Binding(get: { model.prefs.notify }, set: model.notifications))
                Toggle("菜单栏显示倒计时", isOn: $model.prefs.showMenuTime)
                Toggle("在程序坞中显示", isOn: $model.prefs.showDock)
                if model.prefs.showDock {
                    Toggle("程序坞显示剩余时间", isOn: $model.prefs.showDockTime)
                }
            }
            Section("电池保护") {
                Toggle("使用电池且电量过低时结束会话", isOn: $model.prefs.lowBattery)
                if model.prefs.lowBattery {
                    Stepper("电量低于 \(model.prefs.threshold)%", value: $model.prefs.threshold, in: 5...95, step: 5)
                }
            }
            Section("快速开始 · 最多 8 个预设") {
                if !model.prefs.presets.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                        ForEach(model.prefs.presets, id: \.self) { n in
                            Button {
                                model.prefs.presets.removeAll { $0 == n }
                            } label: {
                                HStack {
                                    Text(duration(n)).foregroundStyle(palette.accent).lineLimit(1).minimumScaleFactor(0.7)
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(palette.muted)
                                }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderless).help("移除预设")
                        }
                    }
                }
                HStack {
                    TextField("分钟", value: $model.newPreset, format: .number.grouping(.never))
                    Button("添加") {
                        model.prefs.presets = (model.prefs.presets + [model.newPreset]).sorted()
                    }.disabled(!(1...10080).contains(model.newPreset) || model.prefs.presets.contains(model.newPreset) ||
                               model.prefs.presets.count >= 8)
                }
            }
            Section("诊断") {
                LabeledContent("RootDomainUserClient") {
                    Text(model.checking ? "…" : (model.count.map(String.init) ?? "读取失败"))
                    Button { model.checkHealth() } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.checking).help("刷新")
                }
                LabeledContent("断言 · 持有 / 创建 / 释放",
                               value: "\(model.totals.2) / \(model.totals.0) / \(model.totals.1)")
                LabeledContent("本次会话合盖请求补发次数", value: String(model.renewalCount))
                Text("合盖模式仅在当前会话中手动开启。整机连接数达到 900 或无法读取计数时不允许开启。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = model.message, message.hasPrefix("操作未完成") || message.hasPrefix("请在系统设置") {
                Text(message).foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped).frame(width: 465, height: 650)
        .scrollContentBackground(.hidden)
        .background(palette.canvas)
        .tint(palette.control)
        .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
    }
}
