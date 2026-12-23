import AppKit

let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                           pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// 背景圆角方块
let inset: CGFloat = 92
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let path = NSBezierPath(roundedRect: rect, xRadius: 190, yRadius: 190)

ctx.saveGState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.18)
shadow.shadowBlurRadius = 26
shadow.shadowOffset = NSSize(width: 0, height: -8)
shadow.set()
NSColor.white.setFill()
path.fill()
ctx.restoreGState()

let gradient = NSGradient(colors: [
    NSColor(srgbRed: 0.30, green: 0.46, blue: 0.95, alpha: 1),
    NSColor(srgbRed: 0.13, green: 0.20, blue: 0.55, alpha: 1)
])!
gradient.draw(in: path, angle: -75)

// 顶部柔光
ctx.saveGState()
path.addClip()
let glow = NSGradient(colors: [
    NSColor(white: 1, alpha: 0.22),
    NSColor(white: 1, alpha: 0)
])!
glow.draw(in: NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2), angle: -90)
ctx.restoreGState()

// 中间字母 M
let font = NSFont(name: "SFProRounded-Bold", size: 430)
    ?? NSFont(name: "Helvetica-Bold", size: 430)
    ?? NSFont.boldSystemFont(ofSize: 430)
let attrs: [NSAttributedString.Key: Any] = [
    .font: font,
    .foregroundColor: NSColor.white
]
let letter = NSAttributedString(string: "M", attributes: attrs)
let letterSize = letter.size()
letter.draw(at: NSPoint(x: (size - letterSize.width) / 2,
                        y: (size - letterSize.height) / 2 + 26))

// 底部稿纸横线
let lineRect = NSRect(x: size / 2 - 132, y: 302, width: 264, height: 15)
let linePath = NSBezierPath(roundedRect: lineRect, xRadius: 7.5, yRadius: 7.5)
NSColor(white: 1, alpha: 0.75).setFill()
linePath.fill()

NSGraphicsContext.restoreGraphicsState()

let png = rep.representation(using: .png, properties: [:])!
let out = URL(fileURLWithPath: "icon_1024.png")
try! png.write(to: out)
print("生成 \(out.path)")
