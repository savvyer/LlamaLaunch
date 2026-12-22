// Draws the app icon set from the llama.cpp logo: swift make-icon.swift logo.svg out.iconset
import AppKit

let logo = NSImage(contentsOfFile: CommandLine.arguments[1])!
let folder = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func png(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

    // Proportions of Apple's icon grid: an 824pt rounded square on a 1024pt canvas.
    let unit = CGFloat(pixels) / 1024
    let tile = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: tile, xRadius: 185 * unit, yRadius: 185 * unit).fill()
    logo.draw(in: tile.insetBy(dx: 172 * unit, dy: 172 * unit))

    NSGraphicsContext.current = nil
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try png(pixels: size * scale)
            .write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
