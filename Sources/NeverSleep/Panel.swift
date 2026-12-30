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

struct Panel: View {
    @ObservedObject var model: Model
    let settings: () -> Void
    @Environment(\.colorScheme) private var scheme
    private let cn = Locale(identifier: "zh_Hans_CN")
    private var palette: Palette { Palette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("NeverSleep").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(palette.foreground)
                Spacer()
                Button(action: settings) { Image(systemName: "gearshape") }
                    .help("设置").keyboardShortcut(",")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .help("退出").keyboardShortcut("q")
            }
            .buttonStyle(.plain).foregroundStyle(palette.muted)
            hero
            if let old = model.suspended, !old.expired(at: Date()) {
                HStack {
                    Text("上次会话意外中断")
                    Spacer()
                    Button("忽略") { model.discard() }
                    Button("继续") { model.start(until: old.deadline) }
                }.controlSize(.small)
            }
            if model.session == nil { startControls }
            Divider().overlay(palette.border)
            HStack {
                Text("保持唤醒").font(.subheadline.weight(.medium)).foregroundStyle(palette.muted)
                Spacer()
                if case .battery(let battery) = model.battery {
                    Label("\(battery.percent)%", systemImage: battery.pluggedIn ? "powerplug" : "battery.75")
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                ForEach(Kind.allCases, id: \.self) { kind in
                    let required = model.lidOn && kind == .system
                    let selected = required || model.prefs.protections.contains(kind)
                    Button { model.toggle(kind) } label: {
                        Label {
                            Text(kind.name)
                        } icon: {
                            Image(systemName: kind.symbol)
                                .foregroundStyle(selected ? palette.selectedSymbol : palette.muted)
                        }
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(PanelButton(selected: selected))
                    .disabled(required)
                    .accessibilityValue(required ? "合盖时保持开启" : (selected ? "开" : "关"))
                    .help(required ? "合盖期间需要系统保持唤醒。关闭合盖选项后恢复原选择。" : kind == .disk ? "请求磁盘保持运转，包括支持此功能的外置盘。" : "至少保留一项。显示器保持唤醒时，系统也会保持唤醒。")
                }
            }
            if model.session != nil || model.lidStatus.needsCleanup || model.lidBusy { lidControl }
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
            if model.session != nil {
                Button { model.stop() } label: {
                    Label("结束会话", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }.buttonStyle(SessionButton())
            }
        }
        .padding(18).frame(width: 352).fixedSize(horizontal: false, vertical: true)
        .background(palette.canvas)
        .tint(palette.control)
        .environment(\.locale, cn)
    }

    private var lidControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("合盖保持唤醒").font(.body.weight(.medium))
                Spacer()
                if model.lidBusy {
                    ProgressView().controlSize(.small)
                } else if model.lidStatus == .restoreFailed {
                    Button("重试撤销") { model.setLid(.stop) }.controlSize(.small)
                } else if model.lidStatus == .following {
                    Button("主动接管") { model.confirmLid = true }.controlSize(.small)
                } else if !model.lidOn {
                    Text("实验性").font(.caption).foregroundStyle(palette.muted)
                }
                if model.lidStatus != .restoreFailed {
                    Toggle("合盖保持唤醒", isOn: Binding(get: { model.lidOn }, set: { enabled in
                        if enabled { model.confirmLid = true } else { model.setLid(.stop) }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(model.lidBusy || (!model.lidOn && !model.lidAllowed))
                }
            }
            if model.lidOn && !model.lidBusy {
                Label(model.lidStatus == .following ? "跟随系统 · 尚未接管" : "已提交合盖防休眠请求",
                      systemImage: model.lidStatus == .following ? "eye" : "laptopcomputer")
                    .font(.callout.weight(.medium)).foregroundStyle(palette.selectedText)
                switch model.lidTrial {
                case .slept:
                    if let seconds = model.lidSleepSeconds {
                        note("上次合盖期间系统睡眠了 \(seconds) 秒。请保持开盖，检查供电和其他防休眠工具。")
                    } else { note("上次合盖期间检测到系统睡眠。请保持开盖并检查供电。") }
                case .noSleepObserved(let seconds):
                    Label("上次合盖 \(seconds) 秒，未检测到系统睡眠。", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(palette.selectedSymbol)
                case .tooShort:
                    Text("合盖时间较短。请合盖至少 10 秒再打开。").font(.callout).foregroundStyle(palette.muted)
                case nil:
                    Text(model.trackingAvailable ? "合盖至少 10 秒再打开，可在这里查看是否睡眠。" : "合盖事件不可用，无法验证实际效果。")
                        .font(.callout).foregroundStyle(palette.muted)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .alert("本次会话如何保持合盖唤醒？", isPresented: $model.confirmLid) {
            Button("主动接管") { model.setLid(.takeOver) }
            if model.lidStatus != .following {
                Button("自动跟随") { model.setLid(.automatic) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("主动接管会在操作暂停或屏幕状态变化后补发合盖请求，结束时清除这一共享设置，可能影响其他工具。请先退出同类工具。\n\n自动跟随仅在系统报告合盖会睡眠时接管。合盖前请锁屏、保持通风，切勿装包。")
        }
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.callout)
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.orange)
    }

    private var hero: some View {
        HStack(spacing: 16) {
            ZStack {
                let tint = model.session == nil ? Palette.lilac : Palette.ice
                Circle().fill(RadialGradient(colors: [tint.opacity(0.21), tint.opacity(0.035)],
                                             center: .center, startRadius: 0, endRadius: 30))
                Circle().stroke(LinearGradient(colors: [tint.opacity(0.7), Color(rgb: 0x756FFF).opacity(0.28)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                if let s = model.session {
                    let total = s.deadline?.timeIntervalSince(s.started) ?? 1
                    let left = s.deadline?.timeIntervalSinceNow ?? 1
                    Circle().trim(from: 0, to: max(0, min(1, left / total)))
                        .stroke(AngularGradient(colors: [Palette.ice, Color(rgb: 0x9484FF), Palette.ice], center: .center), style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                Image(systemName: model.session == nil ? "moon.stars.fill" : "sun.max.fill")
                    .font(.system(size: 24)).foregroundStyle(tint).shadow(color: tint.opacity(0.32), radius: 7)
            }.frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                if let session = model.session {
                    Text(model.time).font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                    if let date = session.deadline {
                        Text("结束于 " + date.formatted(.dateTime.year().month().day().hour().minute().locale(cn)))
                    } else { Text("保持唤醒，直到手动结束") }
                } else {
                    Text("待机中").font(.title2.bold())
                    Text("遵循系统休眠设置").foregroundStyle(Color(rgb: 0xCBD0F6))
                }
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(16).foregroundStyle(.white)
        .background(Aurora(active: model.session != nil))
    }

    private var startControls: some View {
        VStack(spacing: 12) {
            Picker("", selection: $model.mode) {
                Text("快速开始").tag(0)
                Text("定时").tag(1)
                Text("指定时间").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            if model.mode == 0, !model.prefs.presets.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: min(4, model.prefs.presets.count))) {
                    ForEach(model.prefs.presets, id: \.self) { n in
                        Button { model.start(until: Date().addingTimeInterval(Double(n) * 60)) } label: {
                            Text(duration(n)).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }.buttonStyle(PanelButton())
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
                          systemImage: model.mode == 0 ? "infinity" : "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(SessionButton())
            }
        }
    }
}
