import AppKit
import Combine
import WakeCore

extension NSColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
}

enum Palette {
    static let canvas = NSColor(rgb: 0x101122)
    static let foreground = NSColor(rgb: 0xF0F1FF)
    static let muted = NSColor(rgb: 0xADB4D5)
    static let accent = NSColor(rgb: 0xB4ADFF)
    static let border = NSColor(rgb: 0x323552)
    static let surface = NSColor(rgb: 0x1B1E36)
    static let selection = NSColor(rgb: 0x2B2854)
    static let selectedText = NSColor(rgb: 0xCECAFF)
    static let selectedSymbol = NSColor(rgb: 0x83EAFF)
    static let ice = NSColor(rgb: 0x80F2FF)
    static let lilac = NSColor(rgb: 0xCABFFF)
}

class Surface: NSView {
    override var isFlipped: Bool { true }
    var fill = Palette.canvas
    var radius: CGFloat = 0
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class InputSurface: Surface {
    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Palette.surface.setFill()
        box.fill()
        Palette.border.setStroke()
        box.stroke()
    }
}

final class CommandButton: NSButton {
    enum Style { case flat, tile, primary, segment }
    var style: Style = .flat
    var selected = false
    private var actionBlock: () -> Void = {}

    convenience init(_ title: String, symbol: String? = nil, style: Style = .flat,
                     help: String? = nil, action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.style = style
        actionBlock = action
        target = self
        self.action = #selector(pressed)
        isBordered = false
        setButtonType(.momentaryChange)
        font = .systemFont(ofSize: style == .primary ? 13 : 12, weight: style == .primary ? .semibold : .medium)
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        }
        toolTip = help
        setAccessibilityLabel(title.isEmpty ? (help ?? "") : title)
    }

    @objc private func pressed() { actionBlock() }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9)
        switch style {
        case .primary:
            NSGradient(colors: [NSColor(rgb: 0x405BDA), NSColor(rgb: 0x6046DF), NSColor(rgb: 0x7940CC)])?
                .draw(in: shape, angle: 0)
        case .tile:
            (selected ? Palette.selection : Palette.surface).setFill()
            shape.fill()
            (selected ? Palette.accent.withAlphaComponent(0.45) : Palette.border).setStroke()
            shape.stroke()
        case .segment:
            if selected {
                Palette.selection.setFill()
                shape.fill()
                Palette.accent.withAlphaComponent(0.42).setStroke()
                shape.stroke()
            }
        case .flat: break
        }
        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            shape.fill()
        }
        let ink: NSColor = style == .primary ? .white : selected ? Palette.selectedText :
            style == .segment ? Palette.muted : Palette.foreground
        let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 12),
                                                      .foregroundColor: isEnabled || selected ? ink : Palette.muted]
        let text = title as NSString
        let size = text.size(withAttributes: attrs)
        let width: CGFloat = image == nil ? 0 : 17
        let gap: CGFloat = image != nil && !title.isEmpty ? 6 : 0
        let x = floor((bounds.width - size.width - width - gap) / 2)
        if let image {
            let tint: NSColor = style == .primary ? .white : selected ? Palette.selectedSymbol : Palette.muted
            drawSymbol(image, tint: tint, in: NSRect(x: x, y: bounds.midY - 8.5, width: 17, height: 17))
        }
        text.draw(at: NSPoint(x: x + width + gap, y: floor((bounds.height - size.height) / 2)), withAttributes: attrs)
    }
}

@MainActor
private func drawSymbol(_ image: NSImage, tint: NSColor, in rect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let scale = min(rect.width / max(1, image.size.width), rect.height / max(1, image.size.height))
    let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
    let area = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    context.saveGState()
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    image.draw(in: area, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    tint.setFill()
    area.fill(using: .sourceIn)
    context.endTransparencyLayer()
    context.restoreGState()
}

/// Only visible views observe the session. Merge synchronous mutations into one layout pass.
class SessionView: Surface {
    let model: Model
    private var observation: AnyCancellable?
    private var pending = false

    init(_ model: Model, width: CGFloat) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        observation = model.objectWillChange.sink { [weak self] in
            guard let self, !self.pending else { return }
            self.pending = true
            DispatchQueue.main.async { [weak self] in
                self?.pending = false
                self?.refresh()
            }
        }
    }
    required init?(coder: NSCoder) { nil }
    func refresh() {}
}

extension Surface {
    @discardableResult
    func put<T: NSView>(_ view: T, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> T {
        view.frame = NSRect(x: x, y: y, width: w, height: h)
        addSubview(view)
        return view
    }

    @discardableResult
    func label(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat = 13,
               weight: NSFont.Weight = .regular, color: NSColor = Palette.foreground) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return put(field, x, y, width, ceil(size * 1.55))
    }

    func notice(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, color: NSColor) -> CGFloat {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.textColor = color
        field.preferredMaxLayoutWidth = width
        let h = max(18, ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 500)).height ?? 20))
        put(field, x, y, width, h)
        return h
    }

    func line(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
        let box = NSBox()
        box.boxType = .separator
        put(box, x, y, w, 1)
    }
}

/// Show the confirmed state even when the popover isn't the key window.
/// Changing focus must not make an active session look disabled.
final class ActionSwitch: NSButton {
    private(set) var option: Kind?
    private(set) var summary = ""
    private(set) var reason: String?
    private var confirmed = false
    private var handler: (Bool) -> Void = { _ in }

    convenience init(_ name: String, _ on: Bool, _ handler: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        self.handler = handler
        confirmed = on
        title = ""
        isBordered = false
        setButtonType(.toggle)
        state = on ? .on : .off
        target = self
        action = #selector(change)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(name)
        setAccessibilityValue(NSNumber(value: on))
    }

    func setOption(_ kind: Kind, summary: String, reason: String?) {
        option = kind
        self.summary = summary
        self.reason = reason
        image = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        var help = summary
        if let reason { help += "。" + reason }
        if kind == .disk { help += "。仅适用于支持此功能的硬盘，可能增加耗电。" }
        toolTip = help
        setAccessibilityLabel(kind.name)
        setAccessibilityHelp(help)
    }

    private func drawOption(_ kind: Kind) {
        if isHighlighted {
            Palette.accent.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 9, yRadius: 9).fill()
        }
        if let image {
            drawSymbol(image, tint: confirmed ? Palette.selectedSymbol : Palette.muted,
                       in: NSRect(x: 12, y: bounds.midY - 10, width: 20, height: 20))
        }
        let name = kind.name as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Palette.foreground
        ]
        name.draw(at: NSPoint(x: 42, y: 6), withAttributes: attrs)
        if let reason {
            (reason as NSString).draw(at: NSPoint(x: 50 + name.size(withAttributes: attrs).width, y: 8),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Palette.muted])
        }
        (summary as NSString).draw(at: NSPoint(x: 42, y: 25),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: Palette.muted])
    }

    func update(on: Bool, enabled: Bool) {
        confirmed = on
        state = on ? .on : .off
        setAccessibilityValue(NSNumber(value: on))
        isEnabled = enabled
        needsDisplay = true
    }

    @objc private func change() {
        state = confirmed ? .on : .off
        guard isEnabled, superview != nil else { return }
        handler(!confirmed)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let option { drawOption(option) }
        let track = option == nil ? bounds.insetBy(dx: 1, dy: 1)
            : NSRect(x: bounds.maxX - 47, y: bounds.midY - 10, width: 35, height: 20)
        let color = confirmed ? NSColor(rgb: 0x6752DB, alpha: isEnabled ? 1 : 0.6) : Palette.muted.withAlphaComponent(0.46)
        color.setFill()
        NSBezierPath(roundedRect: track, xRadius: 10, yRadius: 10).fill()
        let size = track.height - 4
        let x = confirmed ? track.maxX - size - 2 : track.minX + 2
        NSColor.white.withAlphaComponent(isHighlighted ? 0.8 : 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: track.minY+2, width: size, height: size)).fill()
    }
}

final class Aurora: Surface {
    var diskOnly = false
    var session: Session? { didSet { needsDisplay = true } }
    var counter = "" { didSet { needsDisplay = true } }
    private var dateText = ""
    private var dateValue: Date?
    private var dateIsToday = false

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds, w = rect.width, h = rect.height
        let shape = NSBezierPath(roundedRect: rect, xRadius: 15, yRadius: 15)
        let active = session != nil
        let tint = active ? Palette.ice : Palette.lilac
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        shape.addClip()
        NSGradient(colors: [NSColor(rgb: 0x131630), NSColor(rgb: 0x252058), NSColor(rgb: 0x393189)])?
            .draw(in: rect, angle: 0)
        func halo(_ color: NSColor, x: CGFloat, y: CGFloat, r: CGFloat) {
            NSGradient(starting: color, ending: color.withAlphaComponent(0))?
                .draw(fromCenter: .init(x: x, y: y), radius: 0, toCenter: .init(x: x, y: y), radius: r, options: [])
        }
        halo(NSColor(rgb: 0x764BFF, alpha: 0.62), x: 0.82*w, y: 1.15*h, r: 102)
        halo(NSColor(rgb: 0x26DFFF, alpha: active ? 0.46 : 0.28), x: 1.04*w, y: 0.06*h, r: 94)
        if let context = NSGraphicsContext.current?.cgContext {
            for i in 0...15 {
                let t = CGFloat(i) / 15
                context.saveGState()
                context.move(to: CGPoint(x: w*0.51, y: h*(1.04 - t*0.33)))
                context.addCurve(to: CGPoint(x: w + 2, y: h*(0.1 + t*0.55)),
                                 control1: CGPoint(x: w*0.75, y: h*(0.96 + t*0.3)),
                                 control2: CGPoint(x: w*0.81, y: h*(0.04 + t*0.94)))
                context.setLineWidth(i == 0 ? 1.15 : 0.65)
                context.replacePathWithStrokedPath()
                context.clip()
                let violet = NSColor(rgb: 0xAE8BFF)
                context.setAlpha(0.75 - t*0.48)
                NSGradient(colors: [violet.withAlphaComponent(0), violet, Palette.ice])?
                    .draw(from: CGPoint(x: w*(active ? 0.78 : 0.56), y: 0),
                          to: CGPoint(x: w, y: 0), options: [])
                context.restoreGState()
            }
        }
        if let star = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) {
            drawSymbol(star, tint: .white, in: NSRect(x: w-75, y: 13, width: 16, height: 16))
        }
        halo(tint.withAlphaComponent(0.22), x: 44, y: 44, r: 30)
        let ring = NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 56, height: 56))
        ring.lineWidth = 2
        tint.withAlphaComponent(0.42).setStroke()
        ring.stroke()
        if let session {
            let total = session.deadline?.timeIntervalSince(session.started) ?? 1
            let left = session.deadline?.timeIntervalSinceNow ?? 1
            let arc = NSBezierPath()
            arc.appendArc(withCenter: .init(x: 44, y: 44), radius: 28, startAngle: -90,
                          endAngle: -90 + 360 * max(0, min(1, left / max(0.001, total))))
            arc.lineWidth = 3
            arc.lineCapStyle = .round
            tint.setStroke()
            arc.stroke()
        }
        if let symbol = NSImage(systemSymbolName: active ? "sun.max.fill" : "moon.stars.fill",
                                accessibilityDescription: nil) {
            drawSymbol(symbol, tint: tint, in: NSRect(x: 30, y: 30, width: 28, height: 28))
        }
        let title = active ? counter : "未开启"
        let font = active ? NSFont.monospacedDigitSystemFont(ofSize: 27, weight: .semibold)
                          : NSFont.systemFont(ofSize: 18, weight: .bold)
        (title as NSString).draw(at: .init(x: 88, y: active ? 17 : 20),
                                 withAttributes: [.font: font, .foregroundColor: NSColor.white])
        if let date = session?.deadline, date != dateValue || dateIsToday != Calendar.current.isDateInToday(date) {
            dateValue = date
            dateIsToday = Calendar.current.isDateInToday(date)
            let format = DateFormatter()
            format.locale = Locale(identifier: "zh_Hans_CN")
            format.dateFormat = dateIsToday ? "'今天' HH:mm '结束'" : "M月d日 HH:mm '结束'"
            dateText = format.string(from: date)
        }
        let unlimited = diskOnly ? "只防止硬盘休眠，直到手动停止" : "保持唤醒，直到手动结束"
        let subtitle = active ? (session?.deadline == nil ? unlimited : dateText) : "电脑会按系统设置休眠"
        (subtitle as NSString).draw(at: .init(x: 88, y: active ? 53 : 49),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(rgb: 0xDBDFFD)])
    }
}
