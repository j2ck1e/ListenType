// Generates AppIcon.icns (CopyClip-style: blue rounded square + white mic glyph).
// Run: swift Scripts/make-icon.swift <output-dir>
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(_ side: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: side, height: side))
    img.lockFocusFlipped(false)

    // Rounded square background with vertical blue gradient (Apple squircle-ish radius).
    let inset = side * 0.005
    let rect = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let radius = side * 0.225
    let bg = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.38, green: 0.57, blue: 0.96, alpha: 1),
        NSColor(calibratedRed: 0.19, green: 0.37, blue: 0.86, alpha: 1),
    ])!
    gradient.draw(in: bg, angle: -90)

    // White outline mic glyph (SF Symbol mic ≈ Material Design mic geometry).
    let symbol = NSImage(systemSymbolName: "waveform.and.mic", accessibilityDescription: "mic")!
        .withSymbolConfiguration(.init(pointSize: side * 0.42, weight: .bold))!
    let tinted = symbol.tinted(.white)
    let glyphSide = side * 0.62
    let origin = NSPoint(x: (side - glyphSide) / 2, y: (side - glyphSide) / 2 - side * 0.01)
    tinted.draw(in: NSRect(origin: origin, size: NSSize(width: glyphSide, height: glyphSide)))

    img.unlockFocus()
    return img
}

extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let result = NSImage(size: size)
        result.lockFocus()
        color.set()
        let rect = NSRect(origin: .zero, size: size)
        rect.fill(using: .sourceOver)
        draw(in: rect, from: rect, operation: .destinationIn, fraction: 1)
        result.unlockFocus()
        return result
    }
}

func writePNG(_ image: NSImage, pixels: Int, path: String) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let iconsetDir = "\(outDir)/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)
let master = renderIcon(1024)

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]
for (px, name) in sizes {
    writePNG(master, pixels: px, path: "\(iconsetDir)/\(name)")
}
print("iconset written to \(iconsetDir)")

if CommandLine.arguments.contains("--windows") {
    let assets = URL(fileURLWithPath: outDir).appendingPathComponent("WindowsIcons", isDirectory: true)
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

    func writeICO(sizes: [Int], name: String, pngData: (Int) throws -> Data) throws {
        var directory = Data()
        func put<T: FixedWidthInteger>(_ number: T) {
            var littleEndian = number.littleEndian
            withUnsafeBytes(of: &littleEndian) { directory.append(contentsOf: $0) }
        }
        put(UInt16(0))
        put(UInt16(1))
        put(UInt16(sizes.count))
        var images = Data()
        for size in sizes {
            let png = try pngData(size)
            put(UInt8(truncatingIfNeeded: size))
            put(UInt8(truncatingIfNeeded: size))
            put(UInt8(0))
            put(UInt8(0))
            put(UInt16(1))
            put(UInt16(32))
            put(UInt32(png.count))
            put(UInt32(6 + sizes.count * 16 + images.count))
            images.append(png)
        }
        directory.append(images)
        try directory.write(to: assets.appendingPathComponent(name + ".ico"))
    }

    let appPNGs = [16: "icon_16x16.png", 32: "icon_32x32.png", 64: "icon_32x32@2x.png",
                   128: "icon_128x128.png", 256: "icon_256x256.png"]
    try writeICO(sizes: appPNGs.keys.sorted(), name: "ListenType") { size in
        try Data(contentsOf: URL(fileURLWithPath: iconsetDir).appendingPathComponent(appPNGs[size]!))
    }

    let trayColors: [(String, NSColor)] = [("TrayLight", .black), ("TrayDark", .white),
                                         ("TrayRecording", .systemRed), ("TrayProcessing", .systemOrange)]
    for (name, color) in trayColors {
        try writeICO(sizes: [16, 20, 24, 32, 40, 48, 64], name: name) { size in
            let side = CGFloat(size)
            let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                let symbol = NSImage(systemSymbolName: "waveform.and.mic", accessibilityDescription: "ListenType")!
                    .withSymbolConfiguration(.init(pointSize: side * 15 / 16, weight: .semibold))!
                    .tinted(color)
                let factor = min((side - 2) / symbol.size.width, (side - 2) / symbol.size.height)
                let width = symbol.size.width * factor
                let height = symbol.size.height * factor
                symbol.draw(in: NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                                      width: width, height: height))
                return true
            }
            let png = assets.appendingPathComponent("\(name)-\(size).png")
            writePNG(image, pixels: size, path: png.path)
            let data = try Data(contentsOf: png)
            try FileManager.default.removeItem(at: png)
            return data
        }
    }
}
