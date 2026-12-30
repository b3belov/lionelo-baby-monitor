import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS Big Sur+ icon inset & rounded squircle
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.035, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.32))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.09, green: 0.14, blue: 0.24, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Background deep twilight blue-indigo gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.16, green: 0.33, blue: 0.62, alpha: 1),
        CGColor(red: 0.08, green: 0.13, blue: 0.24, alpha: 1)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: s * 0.5, y: rect.maxY),
            end: CGPoint(x: s * 0.5, y: rect.minY),
            options: []
        )
    }

    // Soft top radial glow
    let glowColors = [
        CGColor(red: 0.48, green: 0.72, blue: 1.0, alpha: 0.28),
        CGColor(red: 0.48, green: 0.72, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: s * 0.5, y: s * 0.78),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: s * 0.78),
            endRadius: s * 0.55,
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle glass rim border
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Camera dome silhouette (white/silver frosted body)
    let center = CGPoint(x: s * 0.5, y: s * 0.52)
    let bodyR = s * 0.285
    let bodyRect = CGRect(x: center.x - bodyR, y: center.y - bodyR, width: bodyR * 2, height: bodyR * 2)

    // Base stand under camera dome
    let baseW = s * 0.34
    let baseH = s * 0.075
    let baseRect = CGRect(x: center.x - baseW / 2, y: center.y - bodyR - baseH * 0.55, width: baseW, height: baseH)
    let basePath = CGPath(roundedRect: baseRect, cornerWidth: baseH * 0.45, cornerHeight: baseH * 0.45, transform: nil)
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.setFillColor(CGColor(red: 0.84, green: 0.89, blue: 0.96, alpha: 0.92))
    ctx.fillPath()
    ctx.restoreGState()

    // Spherical camera body
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.38))
    ctx.addEllipse(in: bodyRect)
    ctx.setFillColor(CGColor(red: 0.95, green: 0.97, blue: 1.0, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: bodyRect)
    ctx.clip()
    let bodyColors = [
        CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1),
        CGColor(red: 0.80, green: 0.86, blue: 0.94, alpha: 1)
    ] as CFArray
    if let bodyGrad = CGGradient(colorsSpace: colorSpace, colors: bodyColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bodyGrad,
            start: CGPoint(x: center.x, y: bodyRect.maxY),
            end: CGPoint(x: center.x, y: bodyRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Outer dark lens housing
    let lensR = s * 0.165
    let lensRect = CGRect(x: center.x - lensR, y: center.y - lensR, width: lensR * 2, height: lensR * 2)
    ctx.setFillColor(CGColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1))
    ctx.fillEllipse(in: lensRect)

    // Inner optical glass ring
    let innerR = s * 0.11
    let innerRect = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
    ctx.saveGState()
    ctx.addEllipse(in: innerRect)
    ctx.clip()
    let lensColors = [
        CGColor(red: 0.24, green: 0.56, blue: 0.95, alpha: 1),
        CGColor(red: 0.07, green: 0.15, blue: 0.34, alpha: 1)
    ] as CFArray
    if let lensGrad = CGGradient(colorsSpace: colorSpace, colors: lensColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            lensGrad,
            startCenter: CGPoint(x: center.x - innerR * 0.3, y: center.y + innerR * 0.3),
            startRadius: innerR * 0.1,
            endCenter: center,
            endRadius: innerR,
            options: [.drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // Core pupil
    let pupilR = s * 0.052
    ctx.setFillColor(CGColor(red: 0.03, green: 0.06, blue: 0.14, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: center.x - pupilR, y: center.y - pupilR, width: pupilR * 2, height: pupilR * 2))

    // Specular lens glint
    let glintR = s * 0.032
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    ctx.fillEllipse(in: CGRect(x: center.x - innerR * 0.48, y: center.y + innerR * 0.26, width: glintR * 2, height: glintR * 2))

    // Emerald live status indicator dot (top-right inside squircle)
    let dotR = s * 0.055
    let dotCenter = CGPoint(x: rect.maxX - s * 0.135, y: rect.maxY - s * 0.135)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.04, color: CGColor(red: 0.24, green: 0.86, blue: 0.59, alpha: 0.85))
    ctx.setFillColor(CGColor(red: 0.24, green: 0.86, blue: 0.59, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))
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
