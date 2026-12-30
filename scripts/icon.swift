// Original, resolution-independent sunrise mark for the macOS app bundle.
import AppKit

func drawMark() {
    let square = NSBezierPath(roundedRect: NSRect(x: 88, y: 88, width: 848, height: 848),
                              xRadius: 198, yRadius: 198)
    NSColor(srgbRed: 0.045, green: 0.29, blue: 0.29, alpha: 1).setFill()
    square.fill()
    let amber = NSColor(srgbRed: 1, green: 0.73, blue: 0.24, alpha: 1)
    func line(_ x: Double, _ y: Double, _ X: Double, _ Y: Double, _ color: NSColor) {
        let path = NSBezierPath()
        path.move(to: .init(x: x, y: y))
        path.line(to: .init(x: X, y: Y))
        path.lineWidth = 49
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }
    for i in 0...6 {
        let a = .pi * Double(i) / 6
        line(512 + 245 * cos(a), 476 + 245 * sin(a),
             512 + 313 * cos(a), 476 + 313 * sin(a), amber)
    }
    let sun = NSBezierPath()
    sun.appendArc(withCenter: NSPoint(x: 512, y: 455), radius: 173, startAngle: 0, endAngle: 180)
    sun.close()
    amber.setFill()
    sun.fill()
    line(280, 370, 744, 370, .white)
    line(400, 275, 624, 275, .white.withAlphaComponent(0.65))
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
        drawMark()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
