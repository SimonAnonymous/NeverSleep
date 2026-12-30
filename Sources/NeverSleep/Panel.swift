import SwiftUI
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

extension Color {
    static let sea = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.36, green: 0.84, blue: 0.74, alpha: 1)
        }
        return NSColor(srgbRed: 0.02, green: 0.44, blue: 0.40, alpha: 1)
    })
}

struct Tabs: View {
    let titles: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(titles.indices, id: \.self) { i in
                Button { selection = i } label: {
                    Text(titles[i])
                        .font(.system(size: 13, weight: selection == i ? .semibold : .regular))
                        .foregroundStyle(selection == i ? Color.sea : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(selection == i ? Color.sea : Color.secondary.opacity(0.18))
                                .frame(height: selection == i ? 2 : 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == i ? .isSelected : [])
            }
        }
    }
}

struct SessionAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(Color(red: 0.025, green: 0.44, blue: 0.40), in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(Rectangle())
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    let settings: () -> Void
    private let cn = Locale(identifier: "zh_Hans_CN")

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("NeverSleep").font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer()
                Button(action: settings) { Image(systemName: "gearshape") }
                    .help("设置").keyboardShortcut(",")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .help("退出").keyboardShortcut("q")
            }.buttonStyle(.plain)
            status.padding(.vertical, 4)
            if let old = model.suspended, !old.expired(at: Date()) {
                HStack {
                    Text("上次会话意外中断")
                    Spacer()
                    Button("忽略") { model.discard() }
                    Button("继续") { model.start(until: old.deadline) }
                }.controlSize(.small)
            }
            if model.session == nil {
                startControls
            } else {
                Button { model.stop() } label: { Label("结束会话", systemImage: "stop.fill") }
                    .buttonStyle(SessionAction())
            }
            Divider()
            HStack {
                Text("保持唤醒").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if case .battery(let battery) = model.battery {
                    Label("\(battery.percent)%", systemImage: battery.pluggedIn ? "powerplug" : "battery.75")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(Kind.allCases, id: \.self) { kind in
                Toggle(isOn: Binding(get: { model.prefs.protections.contains(kind) },
                                     set: { _ in model.toggle(kind) })) {
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbol).frame(width: 18).foregroundStyle(.secondary)
                        Text(kind.name)
                        Spacer()
                    }
                }
                .disabled(model.prefs.protections == [kind])
                .help(kind == .disk ? "请求磁盘保持运转，包括支持此功能的外置盘。" : "至少保留一项。显示器保持唤醒时，系统也会保持唤醒。")
            }
            if model.session != nil || model.lidOn || model.lidBusy { lidControl }
            if model.battery == .unknown { note("电池读数不可用，低电量保护暂时失效。") }
            if model.crowded { note("电源管理资源紧张（\(model.count ?? 0)），已停用合盖功能。请保存工作并重启。") }
            if let warning = model.lidWarning { note(warning) }
            if let message = model.message {
                HStack {
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.message = nil } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain)
                }
            }
        }
        .toggleStyle(.switch).controlSize(.small).font(.system(size: 13)).tint(Color.sea)
        .padding(20).frame(width: 336).fixedSize(horizontal: false, vertical: true)
        .environment(\.locale, cn)
    }

    private var lidControl: some View {
        Toggle(isOn: Binding(get: { model.lidOn }, set: { enabled in
            if enabled { model.confirmLid = true } else { model.setLid(false) }
        })) {
            HStack(spacing: 10) {
                Image(systemName: "macbook.and.iphone").frame(width: 18).foregroundStyle(.secondary)
                Text("合盖保持唤醒")
                Text(model.lidBusy ? "处理中" : "实验性").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .disabled(model.lidBusy || (!model.lidOn && (model.crowded || model.count == nil)))
        .alert("本次会话允许合盖运行？", isPresented: $model.confirmLid) {
            Button("取消", role: .cancel) {}
            Button("仅本次开启") { model.setLid(true) }
        } message: {
            Text("合盖前请手动锁屏，保持通风，切勿装包。此选项会临时影响全机合盖行为，系统可能覆盖它。")
        }
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.callout)
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.orange)
    }

    private var status: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Color.sea.opacity(0.2), lineWidth: 2.5)
                if let s = model.session {
                    let total = s.deadline?.timeIntervalSince(s.started) ?? 1
                    let left = s.deadline?.timeIntervalSinceNow ?? 1
                    Circle().trim(from: 0, to: max(0, min(1, left / total)))
                        .stroke(Color.sea, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: model.session == nil ? "moon.stars.fill" : "sun.max.fill")
                    .font(.system(size: 22)).foregroundStyle(Color.sea)
            }.frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                if let session = model.session {
                    Text(session.deadline == nil ? "保持唤醒中" : model.time)
                        .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                    if let date = session.deadline {
                        Text("结束于 " + date.formatted(.dateTime.month().day().hour().minute().locale(cn)))
                            .foregroundStyle(.secondary)
                    } else { Text("直到手动结束").foregroundStyle(.secondary) }
                } else {
                    Text("待机中").font(.system(size: 21, weight: .semibold))
                    Text("遵循系统休眠设置").foregroundStyle(.secondary)
                }
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    private var startControls: some View {
        VStack(spacing: 13) {
            Tabs(titles: ["快速开始", "定时", "指定时间"], selection: $model.mode)
            if model.mode == 0, !model.prefs.presets.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: min(4, model.prefs.presets.count))) {
                    ForEach(model.prefs.presets, id: \.self) { n in
                        Button { model.start(until: Date().addingTimeInterval(Double(n) * 60)) } label: {
                            Text(duration(n)).font(.system(size: 12, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 30)
                                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            } else if model.mode == 1 {
                Stepper(value: $model.minutes, in: 1...10080) {
                    HStack {
                        Text("持续")
                        TextField("", value: $model.minutes, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder).frame(width: 76)
                        Text("分钟")
                    }
                }
            } else if model.mode == 2 {
                DatePicker("结束于", selection: $model.end, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.field).controlSize(.regular)
            }
            if model.mode == 1 && !(1...10080).contains(model.minutes) {
                note("请输入 1 至 10080 分钟。")
            } else {
                Button {
                    let date = model.mode == 1 ? Date().addingTimeInterval(Double(model.minutes) * 60) : model.end
                    model.start(until: model.mode == 0 ? nil : date)
                } label: {
                    Label(model.mode == 0 ? "无限期保持唤醒" : "开始保持唤醒",
                          systemImage: model.mode == 0 ? "infinity" : "play.fill")
                }.buttonStyle(SessionAction())
            }
        }
    }
}
