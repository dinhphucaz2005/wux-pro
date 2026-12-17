import AppKit

let outDir = CommandLine.arguments[1]
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.098
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = s * 0.025
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSColor.black.setFill()
    bodyPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [NSColor(srgbRed: 0.13, green: 0.13, blue: 0.24, alpha: 1),
                        NSColor(srgbRed: 0.04, green: 0.04, blue: 0.10, alpha: 1)])!
        .draw(in: bodyPath, angle: -60)

    let grid = body.width * 0.56
    let gap = grid * 0.11
    let cell = (grid - gap) / 2
    let originX = body.midX - grid / 2
    let originY = body.midY - grid / 2
    let radius = cell * 0.22
    let border = cell * 0.075

    func tileRect(_ row: Int, _ col: Int) -> NSRect {
        NSRect(x: originX + CGFloat(col) * (cell + gap), y: originY + CGFloat(row) * (cell + gap), width: cell, height: cell)
    }

    for (row, col) in [(0, 0), (0, 1), (1, 1)] {
        let path = NSBezierPath(roundedRect: tileRect(row, col), xRadius: radius, yRadius: radius)
        NSGradient(colors: [NSColor(srgbRed: 0.30, green: 0.66, blue: 1.0, alpha: 1),
                            NSColor(srgbRed: 0.04, green: 0.36, blue: 0.84, alpha: 1)])!.draw(in: path, angle: -55)
    }

    let active = tileRect(1, 0)
    let outer = NSBezierPath(roundedRect: active.insetBy(dx: -border, dy: -border), xRadius: radius + border, yRadius: radius + border)
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor(srgbRed: 0.20, green: 0.80, blue: 1.0, alpha: 0.85)
    glow.shadowBlurRadius = s * 0.045
    glow.shadowOffset = .zero
    glow.set()
    NSColor(srgbRed: 0.2, green: 0.8, blue: 1.0, alpha: 1).setFill()
    outer.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.80, blue: 1.0, alpha: 1),
                        NSColor(srgbRed: 0.0, green: 1.0, blue: 0.60, alpha: 1)])!.draw(in: outer, angle: -45)

    let inner = NSBezierPath(roundedRect: active, xRadius: radius, yRadius: radius)
    NSGradient(colors: [NSColor(srgbRed: 0.45, green: 0.80, blue: 1.0, alpha: 1),
                        NSColor(srgbRed: 0.08, green: 0.42, blue: 0.90, alpha: 1)])!.draw(in: inner, angle: -55)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for px in sizes {
    let data = render(px)
    switch px {
    case 16: try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_16x16.png"))
    case 32:
        try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_16x16@2x.png"))
        try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_32x32.png"))
    case 64: try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_32x32@2x.png"))
    case 128: try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_128x128.png"))
    case 256:
        try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_128x128@2x.png"))
        try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_256x256.png"))
    case 512:
        try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_256x256@2x.png"))
        try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_512x512.png"))
    default: try! data.write(to: URL(fileURLWithPath: "\(outDir)/icon_512x512@2x.png"))
    }
}
