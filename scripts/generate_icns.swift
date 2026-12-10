import AppKit
import Foundation

let userArgs = Array(CommandLine.arguments.dropFirst())

guard userArgs.count >= 2 else {
    fputs("Usage: generate_icns <source-image-path> <output-icns-path> [preview-png-path] [overscan-ratio]\n", stderr)
    exit(1)
}

let sourcePath = userArgs[0]
let outputIcnsPath = userArgs[1]
let previewPngPath = userArgs.count >= 3 ? userArgs[2] : nil
let overscanRatio: CGFloat = (userArgs.count >= 4 ? Double(userArgs[3]) : nil).map { CGFloat($0) } ?? 0.04

guard let sourceImage = NSImage(contentsOfFile: sourcePath) else {
    fputs("Error: Failed to load source image at \(sourcePath)\n", stderr)
    exit(1)
}

/// Builds an authentic Apple HIG continuous-curvature superellipse (squircle, n = 5.0) path inside `rect`.
func appleSuperellipsePath(in rect: CGRect, exponent n: CGFloat = 5.0, steps: Int = 360) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2.0
    let b = rect.height / 2.0
    let cx = rect.midX
    let cy = rect.midY
    let twoOverN = 2.0 / n

    for i in 0..<steps {
        let theta = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
        let cosT = cos(theta)
        let sinT = sin(theta)
        let x = cx + a * (cosT >= 0 ? 1 : -1) * pow(abs(cosT), twoOverN)
        let y = cy + b * (sinT >= 0 ? 1 : -1) * pow(abs(sinT), twoOverN)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

func renderMasterIcon(from source: NSImage, canvasSize: CGFloat = 1024, overscan: CGFloat) -> NSBitmapImageRep {
    let pixelSize = Int(canvasSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to allocate NSBitmapImageRep")
    }
    rep.size = NSSize(width: canvasSize, height: canvasSize)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create graphics context")
    }
    ctx.imageInterpolation = .high
    NSGraphicsContext.current = ctx

    let cg = ctx.cgContext
    cg.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

    // Apple macOS HIG: 824x824 squircle body inside 1024x1024 canvas
    let bodySize: CGFloat = canvasSize * (824.0 / 1024.0)
    let margin: CGFloat = (canvasSize - bodySize) / 2.0
    let bodyRect = CGRect(x: margin, y: margin, width: bodySize, height: bodySize)

    let squirclePath = appleSuperellipsePath(in: bodyRect, exponent: 5.0)

    // 1. Authentic macOS Dock drop shadow
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -canvasSize * 0.011),
        blur: canvasSize * 0.026,
        color: NSColor(calibratedWhite: 0.0, alpha: 0.36).cgColor
    )
    cg.addPath(squirclePath)
    cg.setFillColor(NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.22, alpha: 1.0).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // 2. Clip to continuous superellipse and draw high-res master artwork
    cg.saveGState()
    cg.addPath(squirclePath)
    cg.clip()

    let extra = bodySize * overscan
    let drawRect = bodyRect.insetBy(dx: -extra, dy: -extra)
    source.draw(
        in: drawRect,
        from: NSRect(origin: .zero, size: source.size),
        operation: .sourceOver,
        fraction: 1.0
    )

    // 3. Crisp subtle Apple inner specular highlight border
    let innerRect = bodyRect.insetBy(dx: 1.25, dy: 1.25)
    let innerPath = appleSuperellipsePath(in: innerRect, exponent: 5.0)
    cg.addPath(innerPath)
    cg.setLineWidth(2.5)
    cg.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor)
    cg.strokePath()
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writeResizedPNG(from masterImage: NSImage, pixelDimension: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelDimension,
        pixelsHigh: pixelDimension,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    rep.size = NSSize(width: pixelDimension, height: pixelDimension)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "IconGen", code: 2)
    }
    ctx.imageInterpolation = .high
    NSGraphicsContext.current = ctx
    masterImage.draw(
        in: NSRect(x: 0, y: 0, width: pixelDimension, height: pixelDimension),
        from: NSRect(origin: .zero, size: masterImage.size),
        operation: .copy,
        fraction: 1.0
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 3)
    }
    try pngData.write(to: url, options: .atomic)
}

let masterRep = renderMasterIcon(from: sourceImage, canvasSize: 1024, overscan: overscanRatio)
let masterImage = NSImage(size: NSSize(width: 1024, height: 1024))
masterImage.addRepresentation(masterRep)

if let previewPath = previewPngPath,
   let pngData = masterRep.representation(using: .png, properties: [:]) {
    try pngData.write(to: URL(fileURLWithPath: previewPath), options: .atomic)
}

let tempIconsetURL = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("WindowGear-\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: tempIconsetURL, withIntermediateDirectories: true)
defer {
    try? FileManager.default.removeItem(at: tempIconsetURL)
}

let specs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    let dest = tempIconsetURL.appendingPathComponent(spec.name)
    try writeResizedPNG(from: masterImage, pixelDimension: spec.pixels, to: dest)
}

let outputURL = URL(fileURLWithPath: outputIcnsPath)
try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempIconsetURL.path, "-o", outputURL.path]
try proc.run()
proc.waitUntilExit()

guard proc.terminationStatus == 0 else {
    fputs("Error: iconutil exited with code \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}

print("Successfully generated \(outputURL.path)")
