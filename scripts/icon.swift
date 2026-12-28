import AppKit
// Makes App/AppIcon.icns from the drawing App/icon.png:  swift scripts/icon.swift App
let folder = CommandLine.arguments[1]
let drawing = NSImage(contentsOfFile: folder + "/icon.png")!
let set = FileManager.default.temporaryDirectory.appendingPathComponent("Adamlon-\(UUID()).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    let px = CGFloat(size * scale)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    // The tile that macOS expects: 824 of 1024 points.
    let tile = NSRect(x: 0, y: 0, width: px, height: px).insetBy(dx: px * 100 / 1024, dy: px * 100 / 1024)
    let shape = NSBezierPath(roundedRect: tile, xRadius: px * 185 / 1024, yRadius: px * 185 / 1024)
    NSColor.white.setFill()
    shape.fill()
    shape.addClip()
    // The drawing has a white background, which disappears in the white tile.
    drawing.draw(in: tile.insetBy(dx: px * 0.01, dy: px * 0.01), from: .zero, operation: .multiply, fraction: 1)
    try! rep.representation(using: .png, properties: [:])!
        .write(to: set.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
} }
let run = Process()
run.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
run.arguments = ["-c", "icns", set.path, "-o", folder + "/AppIcon.icns"]
try! run.run(); run.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(run.terminationStatus)
