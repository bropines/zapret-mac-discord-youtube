import AppKit

// Draws a macOS-style app icon (824pt squircle on 1024 canvas, gradient, white SF Symbol) -> iconset -> iconutil
func drawIcon(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size) / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let path = NSBezierPath(roundedRect: body, xRadius: 184, yRadius: 184)
    // drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); path.fill()
    ctx.restoreGState()
    // gradient body
    ctx.saveGState(); path.addClip()
    NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.52, blue: 1.0, alpha: 1), NSColor(srgbRed: 0.33, green: 0.20, blue: 0.85, alpha: 1)])!
        .draw(in: body, angle: -60)
    // soft top highlight
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: 100, y: 520, width: 824, height: 404), angle: -90)
    ctx.restoreGState()
    // glyph
    let cfg = NSImage.SymbolConfiguration(pointSize: 440, weight: .semibold)
        .applying(.init(paletteColors: [.white, NSColor(srgbRed: 0.27, green: 0.33, blue: 0.93, alpha: 1)]))
    if let sym = NSImage(systemSymbolName: "bolt.shield.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let g = sym.size
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: NSColor.black.withAlphaComponent(0.30).cgColor)
        sym.draw(in: NSRect(x: 512 - g.width / 2, y: 512 - g.height / 2, width: g.width, height: g.height))
        ctx.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments[1]
let set = out + "/AppIcon.iconset"
try? FileManager.default.removeItem(atPath: set)
try! FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
let table: [(String, Int)] = [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),
                               ("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)]
for (name, px) in table {
    let png = drawIcon(size: px).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: "\(set)/icon_\(name).png"))
}
print("iconset ok")
