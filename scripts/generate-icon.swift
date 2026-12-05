#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Generates a native macOS squircle AppIcon.icns directly in Swift using CoreGraphics + ImageIO.
/// Usage: swift scripts/generate-icon.swift <output-icns-path>

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift scripts/generate-icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

func renderPNG(pixelSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS icon grid: ~80% canvas with continuous rounded-square proportions.
    let inset = s * 0.097
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = tileRect.width * 0.225

    // Subtle macOS drop shadow under the icon tile.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.032,
        color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.28])
    )
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.08, 0.24, 0.62, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for gradient + inner highlight.
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let gradColors = [
        CGColor(colorSpace: colorSpace, components: [0.19, 0.56, 0.99, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.09, 0.34, 0.86, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.12, 0.18, 0.54, 1.0])!
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: s / 2, y: tileRect.maxY),
            end: CGPoint(x: s / 2, y: tileRect.minY),
            options: []
        )
    }

    // Soft top radial highlight.
    let glowColors = [
        CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.22])!,
        CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.0])!
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: s * 0.5, y: tileRect.maxY * 0.96),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: tileRect.maxY * 0.85),
            endRadius: tileRect.width * 0.68,
            options: []
        )
    }

    // Frosted white tray bar + download arrow.
    let trayWidth = tileRect.width * 0.52
    let trayHeight = tileRect.height * 0.078
    let trayRect = CGRect(
        x: (s - trayWidth) / 2,
        y: tileRect.minY + tileRect.height * 0.20,
        width: trayWidth,
        height: trayHeight
    )
    let trayPath = CGPath(
        roundedRect: trayRect,
        cornerWidth: trayHeight / 2,
        cornerHeight: trayHeight / 2,
        transform: nil
    )

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.014),
        blur: s * 0.025,
        color: CGColor(colorSpace: colorSpace, components: [0.03, 0.08, 0.28, 0.35])
    )

    ctx.addPath(trayPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.95])!)
    ctx.fillPath()

    let arrowStroke = tileRect.width * 0.088
    let cx = s * 0.5
    let topY = tileRect.maxY - tileRect.height * 0.22
    let tipY = trayRect.maxY + tileRect.height * 0.11
    let wingSpread = tileRect.width * 0.185
    let wingY = tipY + tileRect.height * 0.185

    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.98])!)
    ctx.setLineWidth(arrowStroke)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.move(to: CGPoint(x: cx, y: topY))
    ctx.addLine(to: CGPoint(x: cx, y: tipY + arrowStroke * 0.15))
    ctx.strokePath()

    ctx.move(to: CGPoint(x: cx - wingSpread, y: wingY))
    ctx.addLine(to: CGPoint(x: cx, y: tipY))
    ctx.addLine(to: CGPoint(x: cx + wingSpread, y: wingY))
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle 1px inner glass rim stroke.
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.22])!)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()
    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else {
        fatalError("Failed to create CGImage")
    }
    let mutableData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG image destination")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to finalize PNG")
    }
    return mutableData as Data
}

// Render each unique pixel size once, then pack all standard 1x + 2x Apple ICNS PNG chunks.
var pngCache: [Int: Data] = [:]
for px in [16, 32, 64, 128, 256, 512, 1024] {
    pngCache[px] = renderPNG(pixelSize: px)
}

let chunks: [(fourCC: String, px: Int)] = [
    ("icp4", 16),
    ("ic11", 32),   // 16x16@2x
    ("icp5", 32),
    ("ic12", 64),   // 32x32@2x
    ("icp6", 64),
    ("ic07", 128),
    ("ic13", 256),  // 128x128@2x
    ("ic08", 256),
    ("ic14", 512),  // 256x256@2x
    ("ic09", 512),
    ("ic10", 1024), // 512x512@2x
]

var body = Data()
for entry in chunks {
    let png = pngCache[entry.px]!
    body.append(contentsOf: entry.fourCC.utf8)
    var chunkLen = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)

try FileManager.default.createDirectory(
    at: outputICNS.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try icns.write(to: outputICNS, options: .atomic)
print("Generated \(outputICNS.path) (\(icns.count) bytes)")
