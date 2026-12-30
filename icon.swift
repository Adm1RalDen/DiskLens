import AppKit

// Малює іконку застосунку 1024x1024 у PNG: swift icon.swift out.png
let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.13, green: 0.15, blue: 0.22, alpha: 1),
           ending: NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.10, alpha: 1))!.draw(in: bg, angle: -90)
let c = NSPoint(x: 512, y: 512)
func ring(_ rIn: Double, _ rOut: Double, _ parts: [(Double, Double)]) {
    var a = 90.0
    for (frac, hue) in parts {
        let e = a - frac * 360
        let p = NSBezierPath()
        p.appendArc(withCenter: c, radius: rOut, startAngle: a - 1.5, endAngle: e + 1.5, clockwise: true)
        p.appendArc(withCenter: c, radius: rIn, startAngle: e + 1.5, endAngle: a - 1.5, clockwise: false)
        p.close()
        NSColor(calibratedHue: hue, saturation: 0.62, brightness: 0.95, alpha: 1).setFill()
        p.fill()
        a = e
    }
}
ring(130, 225, [(0.38, 0.58), (0.27, 0.08), (0.2, 0.36), (0.15, 0.78)])
ring(240, 320, [(0.2, 0.60), (0.12, 0.55), (0.06, 0.63), (0.17, 0.10), (0.1, 0.05), (0.12, 0.38), (0.08, 0.33), (0.15, 0.80)])
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
