import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

struct Palette {
    let scheme: ColorScheme

    private func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(rgb: scheme == .dark ? dark : light)
    }

    var canvas: Color { adaptive(0xF7F8FF, 0x101122) }
    var foreground: Color { adaptive(0x181C38, 0xF0F1FF) }
    var muted: Color { adaptive(0x555C78, 0xADB4D5) }
    var accent: Color { adaptive(0x5741CC, 0xB4ADFF) }
    var control: Color { adaptive(0x6355E7, 0x786AEF) }
    var border: Color { adaptive(0xDBDFF1, 0x323552) }
    var surface: Color { adaptive(0xFFFFFF, 0x1B1E36) }
    var selection: Color { adaptive(0xEBE9FF, 0x2B2854) }
    var selectedText: Color { adaptive(0x4936BB, 0xCECAFF) }
    var selectedSymbol: Color { adaptive(0x5440C6, 0x83EAFF) }
    static let ice = Color(rgb: 0x80F2FF)
    static let lilac = Color(rgb: 0xCABFFF)
}

// A static vector illustration. Changes of the counter do not drive any animation.
struct Aurora: View {
    let active: Bool
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(rgb: 0x131630), Color(rgb: 0x252058), Color(rgb: 0x393189)],
                           startPoint: .leading, endPoint: .trailing)
            RadialGradient(colors: [Color(rgb: 0x764BFF).opacity(0.62), .clear],
                           center: UnitPoint(x: 0.82, y: 1.15), startRadius: 0, endRadius: 102)
            RadialGradient(colors: [Color(rgb: 0x26DFFF).opacity(active ? 0.46 : 0.28), .clear],
                           center: UnitPoint(x: 1.04, y: 0.06), startRadius: 0, endRadius: 94)
            Canvas { context, size in
                let w = size.width, h = size.height
                let violet = Color(rgb: 0xAE8BFF)
                let ribbon = Gradient(colors: [violet.opacity(0), violet, Palette.ice])
                for index in 0...15 {
                    let t = CGFloat(index) / 15
                    var path = Path()
                    path.move(to: CGPoint(x: w * 0.51, y: h * (1.04 - t * 0.33)))
                    path.addCurve(to: CGPoint(x: w + 2, y: h * (0.1 + t * 0.55)),
                                  control1: CGPoint(x: w * 0.75, y: h * (0.96 + t * 0.3)),
                                  control2: CGPoint(x: w * 0.81, y: h * (0.04 + t * 0.94)))
                    context.opacity = 0.75 - t * 0.48
                    context.stroke(path, with: .linearGradient(ribbon,
                        startPoint: CGPoint(x: w * 0.56, y: h), endPoint: CGPoint(x: w, y: 0)),
                                   lineWidth: index == 0 ? 1.15 : 0.65)
                }
            }
            .mask {
                LinearGradient(colors: [.clear, .white],
                               startPoint: UnitPoint(x: active ? 0.79 : 0.54, y: 0.5),
                               endPoint: UnitPoint(x: active ? 0.94 : 0.75, y: 0.5))
            }
            .accessibilityHidden(true)
            .overlay(alignment: .topTrailing) {
                Image(systemName: "sparkles").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88)).padding(.top, 13).padding(.trailing, 59)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.13), lineWidth: 1))
    }
}

struct SessionButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(minHeight: 35)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(rgb: 0x405BDA), Color(rgb: 0x6046DF), Color(rgb: 0x7940CC)],
                                        startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.20), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.78 : 1)
            .contentShape(Rectangle())
    }
}

struct PanelButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = Palette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .foregroundStyle(selected ? palette.selectedText : palette.foreground)
            .background(selected ? palette.selection : palette.surface, in: shape)
            .overlay(shape.strokeBorder(selected ? palette.accent.opacity(0.45) : palette.border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.66 : 1)
            .contentShape(Rectangle())
    }
}
