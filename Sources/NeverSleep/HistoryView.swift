import AppKit
import WakeCore

/// A point-in-time view in the short-lived settings process. Opening this
/// sheet does not start a system log query. Users can review and copy locally.
final class HistoryView: Surface {
    private let text = NSTextView()
    private let read: () -> LidHistory
    private var history = LidHistory()
    private var system = ""
    private let clock = DateFormatter()
    private lazy var check = CommandButton("核对系统", style: .tile) { [weak self] in self?.checkSystem() }
    private lazy var reload = CommandButton("刷新", style: .tile) { [weak self] in self?.refreshHistory() }

    init(read: @escaping () -> LidHistory) {
        self.read = read
        super.init(frame: NSRect(x: 0, y: 0, width: 580, height: 472))
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HH:mm:ss.SSS"
        label("合盖记录", x: 18, y: 15, width: 140, size: 16, weight: .semibold)
        put(reload, 290, 14, 62, 29)
        put(check, 360, 14, 98, 29)
        put(CommandButton("复制记录", style: .tile) { [weak self] in self?.copyHistory() }, 466, 14, 94, 29)
        label("仅保留当前或上次会话的最近 48 条事件。主动核对时只查询本机相关记录。",
              x: 18, y: 53, width: 544, size: 12, color: Palette.muted)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.backgroundColor = Palette.surface
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.backgroundColor = Palette.surface
        text.textColor = Palette.foreground
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 9, height: 10)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("合盖事件时间线")
        put(scroll, 18, 82, 544, 326)
        text.frame = scroll.contentView.bounds
        scroll.documentView = text
        put(CommandButton("完成", style: .primary) { [weak self] in
            if let sheet = self?.window { sheet.sheetParent?.endSheet(sheet) }
        }, 471, 423, 91, 32).keyEquivalent = "\r"
        label("请求成功不代表系统不会睡眠。", x: 18, y: 431, width: 360, size: 12, color: Palette.muted)
        refreshHistory()
    }
    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow) {
        let panel = NSPanel(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.contentView = self
        parent.beginSheet(panel)
    }

    private func refreshHistory() {
        history = read()
        system = ""
        check.isEnabled = history.evidenceWindow(at: Date()) != nil
        render()
    }

    private func render() {
        func line(_ event: LidHistory.Event) -> String {
            clock.string(from: event.time) + "  " + event.text
        }
        var lines = [String]()
        if !system.isEmpty { lines += [system, ""] }
        if let start = history.started {
            lines.append(start.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_Hans_CN"))) +
                         (history.ended == nil ? " 开始 · 会话中" : " 开始 · 已结束"))
        }
        if let receipt = history.lastSuccess { lines.append("最近成功  " + line(receipt)) }
        if history.events.isEmpty {
            lines.append("暂无合盖记录。开始会话后可在这里查看。")
        } else {
            lines += ["", "应用事件 · 最新在前"]
            lines += history.events.sorted { $0.time > $1.time }.map(line)
        }
        text.string = lines.joined(separator: "\n")
        text.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    private func copyHistory() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text.string, forType: .string)
    }

    private func checkSystem() {
        history = read()
        guard let interval = history.evidenceWindow(at: Date()) else { refreshHistory(); return }
        check.isEnabled = false
        reload.isEnabled = false
        system = "正在核对系统电源记录…"
        render()
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { SystemEvidence.summary(interval) }.value
            guard let self else { return }
            system = result
            check.isEnabled = true
            reload.isEnabled = true
            render()
        }
    }
}
