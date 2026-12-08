import AppKit
let out = CommandLine.arguments[1]
for base in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    let n = base * scale, k = CGFloat(n) / 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x*k, y: y*k, width: w*k, height: h*k), xRadius: r*k, yRadius: r*k)
    }
    NSGradient(starting: NSColor(red: 0.04, green: 0.36, blue: 0.40, alpha: 1), ending: NSColor(red: 0.13, green: 0.70, blue: 0.62, alpha: 1))!
        .draw(in: box(100, 100, 824, 824, 185), angle: 90)
    // Un dipòsit amb poc contingut: la resta és marge lliure.
    NSColor.white.setFill(); box(340, 270, 344, 150, 45).fill()
    NSColor.white.setStroke()
    let o = box(290, 220, 444, 584, 85); o.lineWidth = 40*k; o.stroke()
    NSGraphicsContext.current?.flushGraphics()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"))
} }
