// Draws AppIcon.icns and the extension icons: paper waveform bars on ink (the menu bar symbol), one red dot for "recording".
// Run: swift scripts/make-icon.swift  (then ./build.sh)
import AppKit

let ink = NSColor(srgbRed: 0x1C / 255, green: 0x2B / 255, blue: 0x33 / 255, alpha: 1)
let paper = NSColor(srgbRed: 0xFA / 255, green: 0xFA / 255, blue: 0xF7 / 255, alpha: 1)
let red = NSColor(srgbRed: 0xC2 / 255, green: 0x45 / 255, blue: 0x3D / 255, alpha: 1)

/// `inset` is the empty margin (macOS icon grid: 100 of 1024). Small icons get fewer, wider bars so they stay readable.
func draw(_ size: CGFloat, inset: CGFloat = 100) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let body = NSRect(x: inset * s, y: inset * s, width: (1024 - 2 * inset) * s, height: (1024 - 2 * inset) * s)
    ink.setFill()
    NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s).fill()

    paper.setFill()
    let small = size < 64
    let heights: [CGFloat] = small ? [260, 520, 380] : [150, 300, 470, 360, 220, 400, 260]
    let barWidth: CGFloat = small ? 130 : 52, gap: CGFloat = small ? 90 : 34
    let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
    var x = 512 - total / 2
    for h in heights {
        let bar = NSRect(x: x * s, y: (512 - h / 2) * s, width: barWidth * s, height: h * s)
        NSBezierPath(roundedRect: bar, xRadius: barWidth / 2 * s, yRadius: barWidth / 2 * s).fill()
        x += barWidth + gap
    }

    red.setFill()
    let dot: CGFloat = small ? 200 : 104
    NSBezierPath(ovalIn: NSRect(x: (924 - inset - 96 - dot / 2 + 52) * s, y: (924 - inset - 96 - dot / 2 + 52) * s, width: dot * s, height: dot * s)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(CGFloat(base)).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(CGFloat(base * 2)).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", "AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
try draw(1024).write(to: URL(fileURLWithPath: "AppIcon-preview.png"))
try FileManager.default.createDirectory(atPath: "extension/icons", withIntermediateDirectories: true)
for size in [16, 32, 48, 128] {
    try draw(CGFloat(size), inset: 40).write(to: URL(fileURLWithPath: "extension/icons/icon\(size).png"))
}
print("wrote AppIcon.icns")
