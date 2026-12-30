// A flat sunrise, two orbital ribbons and a four-point star. Keep small Dock sizes legible.
import AppKit

func drawMark(pixels: Int) {
    func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    func sparkle(_ x: Double, _ y: Double, _ r: Double, fill: Int) {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: x, y: y + r))
        let h = 0.90 * r
        for (a, b) in [(1.0, 0.0), (0.0, -1.0), (-1.0, 0.0), (0.0, 1.0)] {
            path.curve(to: CGPoint(x: x + a*h, y: y + b*r),
                       controlPoint1: CGPoint(x: x - b*h*0.26, y: y + a*r*0.26),
                       controlPoint2: CGPoint(x: x + a*h*0.26, y: y + b*r*0.26))
        }
        path.close()
        color(fill).setFill()
        path.fill()
    }

    let tile = NSBezierPath(roundedRect: NSRect(x: 88, y: 88, width: 848, height: 848),
                            xRadius: 198, yRadius: 198)
    color(0x111330).setFill()
    tile.fill()

    let dawn = NSBezierPath()
    dawn.move(to: .init(x: 286, y: 470))
    dawn.curve(to: .init(x: 704, y: 584), controlPoint1: .init(x: 286, y: 690),
               controlPoint2: .init(x: 558, y: 766))
    dawn.curve(to: .init(x: 286, y: 470), controlPoint1: .init(x: 556, y: 599),
               controlPoint2: .init(x: 450, y: 418))
    dawn.close()
    color(0x71EDFF).setFill()
    dawn.fill()

    let crest = NSBezierPath()
    crest.move(to: .init(x: 193, y: 453))
    crest.curve(to: .init(x: 834, y: 513), controlPoint1: .init(x: 445, y: 276),
                controlPoint2: .init(x: 553, y: 652))
    crest.curve(to: .init(x: 193, y: 453), controlPoint1: .init(x: 612, y: 545),
                controlPoint2: .init(x: 421, y: 167))
    crest.close()
    color(0x9092FF).setFill()
    crest.fill()

    let trail = NSBezierPath()
    trail.move(to: .init(x: 359, y: 278))
    trail.curve(to: .init(x: 789, y: 466), controlPoint1: .init(x: 482, y: 254),
                controlPoint2: .init(x: 640, y: 478))
    trail.curve(to: .init(x: 359, y: 278), controlPoint1: .init(x: 689, y: 415),
                controlPoint2: .init(x: 556, y: 159))
    trail.close()
    color(0x7655FF).setFill()
    trail.fill()

    sparkle(691, 735, pixels < 48 ? 102 : 96, fill: 0xF8FAFF)
    if pixels >= 48 { sparkle(792, 657, 39, fill: 0xAD98FF) }
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: Double(pixels) / 1024, y: Double(pixels) / 1024)
        drawMark(pixels: pixels)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
