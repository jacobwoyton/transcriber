import AppKit
let folder = CommandLine.arguments[1]
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale, s = CGFloat(px)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(red: 0.13, green: 0.22, blue: 0.33, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: s*0.1, y: s*0.1, width: s*0.8, height: s*0.8), xRadius: s*0.18, yRadius: s*0.18).fill()
        NSColor.white.setFill()
        for (i, h) in [0.16, 0.34, 0.48, 0.26, 0.4, 0.16].enumerated() {
            NSBezierPath(roundedRect: NSRect(x: s*(0.235 + 0.094*Double(i)), y: s*(0.5 - h/2), width: s*0.06, height: s*h), xRadius: s*0.03, yRadius: s*0.03).fill()
        }
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder + "/" + name))
    }
}
