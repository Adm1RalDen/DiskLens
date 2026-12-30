// Малює іконку програми 1024×1024 у PNG:  swift icon.swift AppIcon.png
// Потім ./make-icon.sh перетворює її на AppIcon.icns.

import AppKit

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
let gc = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = gc
let ctx = gc.cgContext

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r / 255, g / 255, b / 255, a])!
}

/// Плитка в стилі macOS: заокруглений квадрат із тінню, градієнтом і м'яким відблиском згори.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

func drawTile(top: CGColor, bottom: CGColor) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(bottom)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [rgb(255, 255, 255, 0.22), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 900), startRadius: 0,
                           endCenter: CGPoint(x: 330, y: 900), endRadius: 640, options: [])
    ctx.restoreGState()

    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 3, dy: 3), cornerWidth: 183, cornerHeight: 183, transform: nil))
    ctx.setStrokeColor(rgb(255, 255, 255, 0.14))
    ctx.setLineWidth(6)
    ctx.strokePath()
}

func save() {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}

// DiskLens: кругова діаграма диска на темній плитці.
drawTile(top: rgb(38, 44, 72), bottom: rgb(12, 14, 26))
let c = CGPoint(x: 512, y: 512)

/// Одне кільце діаграми: частки кола з кольорами, з проміжками між сегментами.
func ring(_ rIn: CGFloat, _ rOut: CGFloat, start: CGFloat, _ parts: [(CGFloat, CGColor)]) {
    var a = start
    for (frac, color) in parts {
        let sweep = frac * 360
        let a0 = (a - 1.6) * .pi / 180, a1 = (a - sweep + 1.6) * .pi / 180
        let p = CGMutablePath()
        p.addArc(center: c, radius: rOut, startAngle: a0, endAngle: a1, clockwise: true)
        p.addArc(center: c, radius: rIn, startAngle: a1, endAngle: a0, clockwise: false)
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color)
        ctx.fillPath()
        a -= sweep
    }
}
let teal = rgb(64, 224, 196), blue = rgb(84, 160, 255), violet = rgb(160, 120, 255)
let pink = rgb(255, 110, 170), orange = rgb(255, 170, 80), yellow = rgb(255, 220, 100)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: rgb(0, 0, 0, 0.45))
ring(128, 214, start: 90, [(0.40, teal), (0.26, blue), (0.20, violet), (0.14, pink)])
ring(226, 300, start: 90, [(0.22, rgb(110, 236, 214)), (0.18, rgb(150, 240, 224)), (0.14, rgb(124, 184, 255)),
                           (0.12, rgb(160, 204, 255)), (0.12, rgb(186, 152, 255)), (0.08, rgb(210, 186, 255)),
                           (0.14, rgb(255, 150, 196))])
ring(312, 370, start: 90, [(0.12, rgb(170, 244, 230)), (0.07, rgb(0, 0, 0, 0)), (0.10, rgb(190, 248, 236)),
                           (0.11, rgb(0, 0, 0, 0)), (0.09, rgb(176, 214, 255)), (0.13, rgb(0, 0, 0, 0)),
                           (0.08, rgb(214, 196, 255)), (0.16, rgb(0, 0, 0, 0)), (0.08, orange), (0.06, yellow)])
ctx.restoreGState()
// Центр: темний диск із тонким світлим обідком, як лінза.
ctx.addEllipse(in: CGRect(x: c.x - 112, y: c.y - 112, width: 224, height: 224))
ctx.setFillColor(rgb(20, 24, 42))
ctx.fillPath()
ctx.addEllipse(in: CGRect(x: c.x - 104, y: c.y - 104, width: 208, height: 208))
ctx.setStrokeColor(rgb(255, 255, 255, 0.22))
ctx.setLineWidth(5)
ctx.strokePath()
ctx.addArc(center: c, radius: 76, startAngle: 2.0, endAngle: 2.9, clockwise: false)
ctx.setStrokeColor(rgb(255, 255, 255, 0.55))
ctx.setLineWidth(12)
ctx.setLineCap(.round)
ctx.strokePath()
save()
