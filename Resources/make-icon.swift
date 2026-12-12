// Renders Resources/AppIcon.icns: run `swift Resources/make-icon.swift` from the project root.
import AppKit

func render(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    // macOS icon grid: 824pt rounded square centred on a 1024 canvas.
    let rect = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = .black.withAlphaComponent(0.35); shadow.shadowBlurRadius = 24 * s; shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    NSColor.black.setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(srgbRed: 0.06, green: 0.46, blue: 0.43, alpha: 1), NSColor(srgbRed: 0.09, green: 0.16, blue: 0.33, alpha: 1)])!
        .draw(in: shape, angle: -60)
    // Terminal prompt in the corner, key in the middle.
    let prompt = NSAttributedString(string: ">_", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 150 * s, weight: .bold),
                                                              .foregroundColor: NSColor.white.withAlphaComponent(0.35)])
    prompt.draw(at: NSPoint(x: 165 * s, y: 690 * s))
    let cfg = NSImage.SymbolConfiguration(pointSize: 430 * s, weight: .semibold).applying(.init(paletteColors: [.white]))
    if let key = NSImage(systemSymbolName: "key.horizontal.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let k = key.size
        key.draw(in: NSRect(x: (size - k.width) / 2, y: (size - k.height) / 2 - 40 * s, width: k.width, height: k.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try render(CGFloat(base * scale)).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
