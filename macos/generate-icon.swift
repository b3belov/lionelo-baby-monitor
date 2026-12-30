import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: a)
}

/// Apple continuous-corner squircle path (matches macOS Big Sur / Sonoma / Sequoia / Tahoe Dock icons).
func makeAppleSquirclePath(in rect: CGRect) -> CGPath {
    let x = rect.minX
    let y = rect.minY
    let w = rect.width
    let h = rect.height
    let r = min(w, h) * 0.225
    let ext = r * 1.528665
    let c1 = r * 1.088493
    let c2 = r * 0.868407
    let c3 = r * 0.631494
    let c4 = r * 0.372824
    let c5 = r * 0.169060
    let c6 = r * 0.074911

    let p = CGMutablePath()
    p.move(to: CGPoint(x: x + ext, y: y + h))
    p.addLine(to: CGPoint(x: x + w - ext, y: y + h))
    p.addCurve(to: CGPoint(x: x + w - c3, y: y + h - c6),
               control1: CGPoint(x: x + w - c1, y: y + h),
               control2: CGPoint(x: x + w - c2, y: y + h))
    p.addCurve(to: CGPoint(x: x + w - c6, y: y + h - c3),
               control1: CGPoint(x: x + w - c4, y: y + h - c5),
               control2: CGPoint(x: x + w - c5, y: y + h - c4))
    p.addCurve(to: CGPoint(x: x + w, y: y + h - ext),
               control1: CGPoint(x: x + w, y: y + h - c2),
               control2: CGPoint(x: x + w, y: y + h - c1))

    p.addLine(to: CGPoint(x: x + w, y: y + ext))
    p.addCurve(to: CGPoint(x: x + w - c6, y: y + c3),
               control1: CGPoint(x: x + w, y: y + c1),
               control2: CGPoint(x: x + w, y: y + c2))
    p.addCurve(to: CGPoint(x: x + w - c3, y: y + c6),
               control1: CGPoint(x: x + w - c5, y: y + c4),
               control2: CGPoint(x: x + w - c4, y: y + c5))
    p.addCurve(to: CGPoint(x: x + w - ext, y: y),
               control1: CGPoint(x: x + w - c2, y: y),
               control2: CGPoint(x: x + w - c1, y: y))

    p.addLine(to: CGPoint(x: x + ext, y: y))
    p.addCurve(to: CGPoint(x: x + c3, y: y + c6),
               control1: CGPoint(x: x + c1, y: y),
               control2: CGPoint(x: x + c2, y: y))
    p.addCurve(to: CGPoint(x: x + c6, y: y + c3),
               control1: CGPoint(x: x + c4, y: y + c5),
               control2: CGPoint(x: x + c5, y: y + c4))
    p.addCurve(to: CGPoint(x: x, y: y + ext),
               control1: CGPoint(x: x, y: y + c2),
               control2: CGPoint(x: x, y: y + c1))

    p.addLine(to: CGPoint(x: x, y: y + h - ext))
    p.addCurve(to: CGPoint(x: x + c6, y: y + h - c3),
               control1: CGPoint(x: x, y: y + h - c1),
               control2: CGPoint(x: x, y: y + h - c2))
    p.addCurve(to: CGPoint(x: x + c3, y: y + h - c6),
               control1: CGPoint(x: x + c5, y: y + h - c4),
               control2: CGPoint(x: x + c4, y: y + h - c5))
    p.addCurve(to: CGPoint(x: x + ext, y: y + h),
               control1: CGPoint(x: x + c2, y: y + h),
               control2: CGPoint(x: x + c1, y: y + h))
    p.closeSubpath()
    return p
}

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Canonical Apple HIG macOS icon tile: 824 / 1024
    let margin = s * 0.09765625
    let tile = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let tilePath = makeAppleSquirclePath(in: tile)

    // 1. Canonical soft macOS Dock drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.014),
        blur: s * 0.028,
        color: color(0, 0, 0, 0.24)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(color(1, 1, 1, 1))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Crisp white macOS porcelain tile (matches Apple Home / Photos / Calendar)
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    if let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            color(1.00, 1.00, 1.00),
            color(0.965, 0.972, 0.985)
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: tile.midX, y: tile.maxY),
            end: CGPoint(x: tile.midX, y: tile.minY),
            options: []
        )
    }

    // 3. Official Apple SF Symbol "video.fill" rendered as crisp flat Apple System Blue (#007AFF)
    let appleBlue = NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)
    let symConfig = NSImage.SymbolConfiguration(pointSize: tile.width * 0.44, weight: .regular)
        .applying(NSImage.SymbolConfiguration(paletteColors: [appleBlue]))

    if let rawSym = NSImage(systemSymbolName: "video.fill", accessibilityDescription: "Babyline Monitor"),
       let sym = rawSym.withSymbolConfiguration(symConfig) {
        let symSize = sym.size
        // Scale glyph to fill ~68% of tile width cleanly (canonical Apple FaceTime optical proportion)
        let targetW = tile.width * 0.68
        let scale = targetW / max(1, symSize.width)
        let drawW = symSize.width * scale
        let drawH = symSize.height * scale
        let drawRect = CGRect(
            x: tile.midX - drawW / 2 - tile.width * 0.014,
            y: tile.midY - drawH / 2,
            width: drawW,
            height: drawH
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        sym.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
    }

    // Subtle hairline edge so white tile stays defined on light wallpapers & Finder
    ctx.addPath(tilePath)
    ctx.setStrokeColor(color(0, 0, 0, 0.06))
    ctx.setLineWidth(max(1.0, s * 0.004))
    ctx.strokePath()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else {
        fatalError("Failed to create CGImage")
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: size, height: size)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    return png
}

let specs: [(String, Int)] = [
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

for (name, px) in specs {
    let data = renderIcon(size: px)
    try data.write(to: outDir.appendingPathComponent(name))
}
