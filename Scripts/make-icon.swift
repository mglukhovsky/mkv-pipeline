#!/usr/bin/env swift
// Draws the app icon and writes Resources/AppIcon.icns.
//
//   swift Scripts/make-icon.swift
//
// The artwork is laid out on a 1024-point canvas following the macOS icon grid: an 824-point
// rounded square, centred, with a soft shadow beneath it.
import AppKit

let canvas: CGFloat = 1024

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

/// Top-lit shading that makes a flat shape read as a round pipe.
func shadeAsCylinder(_ path: NSBezierPath, light: NSColor, mid: NSColor, dark: NSColor) {
    NSGradient(colorsAndLocations: (mid, 0), (light, 0.2), (mid, 0.56), (dark, 1))?.draw(in: path, angle: -90)
}

/// `lettered` puts "MKV" on the pipe. At the smallest sizes the letters would be a smudge, so the
/// pipe is drawn thicker and left blank.
func drawIcon(lettered: Bool) {
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)

    // Shadow under the tile.
    NSGraphicsContext.saveGraphicsState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = color(0, 0, 0, 0.35)
    tileShadow.shadowBlurRadius = 26
    tileShadow.shadowOffset = NSSize(width: 0, height: -12)
    tileShadow.set()
    color(0.16, 0.17, 0.32).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Tile: blue-purple slate, lighter towards the top.
    NSGradient(starting: color(0.45, 0.48, 0.72), ending: color(0.22, 0.24, 0.43))?.draw(in: tilePath, angle: -90)

    // A pipe running through the tile from edge to edge, with a coupling near each end.
    let pipeHeight: CGFloat = lettered ? 290 : 350
    let pipe = NSRect(x: tile.minX, y: tile.midY - pipeHeight / 2, width: tile.width, height: pipeHeight)
    let collarWidth: CGFloat = lettered ? 64 : 90
    let collarInset: CGFloat = lettered ? 84 : 110
    let collarOverhang: CGFloat = 44
    let collars = [tile.minX + collarInset, tile.maxX - collarInset - collarWidth].map { x in
        NSRect(x: x, y: pipe.minY - collarOverhang, width: collarWidth, height: pipe.height + 2 * collarOverhang)
    }

    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()

    NSGraphicsContext.saveGraphicsState()
    let pipeShadow = NSShadow()
    pipeShadow.shadowColor = color(0.06, 0.07, 0.18, 0.45)
    pipeShadow.shadowBlurRadius = 30
    pipeShadow.shadowOffset = NSSize(width: 0, height: -16)
    pipeShadow.set()
    color(0.6, 0.62, 0.8).setFill()
    NSBezierPath(rect: pipe).fill()
    NSGraphicsContext.restoreGraphicsState()

    shadeAsCylinder(
        NSBezierPath(rect: pipe),
        light: color(0.98, 0.98, 1.0), mid: color(0.87, 0.88, 0.97), dark: color(0.60, 0.62, 0.81)
    )
    for collar in collars {
        shadeAsCylinder(
            NSBezierPath(roundedRect: collar, xRadius: 16, yRadius: 16),
            light: color(0.80, 0.82, 0.96), mid: color(0.63, 0.66, 0.86), dark: color(0.40, 0.42, 0.65)
        )
    }
    NSGraphicsContext.restoreGraphicsState()

    guard lettered else { return }
    // Heavy, square-cut letters, sized to fill the stretch of pipe between the couplings.
    let kern: CGFloat = 6
    let space = collars[1].minX - collars[0].maxX - 2 * 34
    func label(_ size: CGFloat) -> (text: NSAttributedString, font: NSFont) {
        let font = NSFont.systemFont(ofSize: size, weight: .black)
        return (NSAttributedString(string: "MKV", attributes: [
            .font: font, .foregroundColor: color(0.19, 0.20, 0.39), .kern: kern,
        ]), font)
    }
    var size: CGFloat = 240
    while label(size).text.size().width - kern > space { size -= 2 }
    let (text, font) = label(size)
    text.draw(at: NSPoint(
        x: tile.midX - (text.size().width - kern) / 2,
        // Centres the capitals, not the line box, on the pipe.
        y: pipe.midY - font.capHeight / 2 + font.descender
    ))
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    drawIcon(lettered: pixels >= 64)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let output = root.appendingPathComponent("Resources/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["--convert", "icns", "--output", output.path, iconset.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write(Data("iconutil failed\n".utf8))
    exit(1)
}
print("Wrote \(output.path)")

// `--preview <folder>` also leaves the individual sizes there for a look.
if let flag = CommandLine.arguments.firstIndex(of: "--preview"), CommandLine.arguments.count > flag + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for pixels in [1024, 128, 64, 32, 16] {
        try png(pixels: pixels).write(to: folder.appendingPathComponent("icon-\(pixels).png"))
    }
}
