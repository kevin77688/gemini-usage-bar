#!/usr/bin/env swift
// make-icon.swift — draws the GeminiUsageBar app icon and packs it into an .icns.
//
//   swift scripts/make-icon.swift [output.icns] [--png preview-1024.png]
//
// Default output: Resources/AppIcon.icns (relative to the current directory — run it from the
// repository root, as scripts/build-app.sh does). Pure CoreGraphics + ImageIO, then
// `iconutil -c icns`, so it works with the Command Line Tools alone.
//
// Artwork: a macOS-style rounded square (superellipse on the 824 pt Big Sur grid) with a deep
// indigo → violet → magenta gradient, a white four-point sparkle and a subtle usage gauge.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Arguments

var outputPath = "Resources/AppIcon.icns"
var previewPath: String?
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--png":
        guard !arguments.isEmpty else {
            FileHandle.standardError.write(Data("--png needs a path\n".utf8))
            exit(2)
        }
        previewPath = arguments.removeFirst()
    case "-h", "--help":
        print("usage: swift scripts/make-icon.swift [output.icns] [--png preview-1024.png]")
        exit(0)
    default:
        outputPath = argument
    }
}

// MARK: - Geometry

let canvas: CGFloat = 1024
let center = CGPoint(x: canvas / 2, y: canvas / 2)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

/// Superellipse |x/a|^n + |y/b|^n = 1 — n = 5 closely matches Apple's continuous-corner icon shape.
func superellipse(in rect: CGRect, exponent n: CGFloat, segments: Int = 1440) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2
    let b = rect.height / 2
    for index in 0..<segments {
        let t = CGFloat(index) / CGFloat(segments) * 2 * .pi
        let cosT = cos(t)
        let sinT = sin(t)
        let x = rect.midX + a * copysign(pow(abs(cosT), 2 / n), cosT)
        let y = rect.midY + b * copysign(pow(abs(sinT), 2 / n), sinT)
        if index == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

/// Four-point sparkle with concave edges — same construction as the menu bar icon.
func sparkle(center c: CGPoint, verticalRadius rv: CGFloat, horizontalRadius rh: CGFloat, pinch k: CGFloat = 0.4) -> CGPath {
    let path = CGMutablePath()
    let up = CGPoint(x: c.x, y: c.y + rv * k)
    let down = CGPoint(x: c.x, y: c.y - rv * k)
    let east = CGPoint(x: c.x + rh * k, y: c.y)
    let west = CGPoint(x: c.x - rh * k, y: c.y)
    path.move(to: CGPoint(x: c.x, y: c.y + rv))
    path.addCurve(to: CGPoint(x: c.x + rh, y: c.y), control1: up, control2: east)
    path.addCurve(to: CGPoint(x: c.x, y: c.y - rv), control1: east, control2: down)
    path.addCurve(to: CGPoint(x: c.x - rh, y: c.y), control1: down, control2: west)
    path.addCurve(to: CGPoint(x: c.x, y: c.y + rv), control1: west, control2: up)
    path.closeSubpath()
    return path
}

// MARK: - Artwork (drawn in a 1024 × 1024, y-up space)

func drawIcon(in ctx: CGContext) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = superellipse(in: body, exponent: 5)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgba(0.05, 0.02, 0.15, 0.38))
    ctx.addPath(shape)
    ctx.setFillColor(rgba(0.20, 0.12, 0.45))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Deep indigo (top left) → violet → magenta (bottom right).
    let background = CGGradient(
        colorsSpace: sRGB,
        colors: [rgba(0.13, 0.10, 0.40), rgba(0.40, 0.19, 0.82), rgba(0.86, 0.24, 0.70)] as CFArray,
        locations: [0, 0.55, 1]
    )!
    ctx.drawLinearGradient(background, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])

    // Soft sheen from the top edge.
    let sheen = CGGradient(colorsSpace: sRGB, colors: [rgba(1, 1, 1, 0.16), rgba(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: center.x, y: body.maxY), end: CGPoint(x: center.x, y: body.midY), options: [])

    // Glow behind the sparkle.
    let glow = CGGradient(colorsSpace: sRGB, colors: [rgba(1, 0.92, 1, 0.34), rgba(1, 0.92, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 330, options: [])

    // Usage gauge: a faint full track and a brighter arc running clockwise from the top.
    let gaugeRadius: CGFloat = 300
    ctx.setLineWidth(38)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.15))
    ctx.addArc(center: center, radius: gaugeRadius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    ctx.strokePath()
    let used: CGFloat = 0.68
    ctx.setStrokeColor(rgba(1, 1, 1, 0.78))
    ctx.addArc(center: center, radius: gaugeRadius, startAngle: .pi / 2, endAngle: .pi / 2 - used * 2 * .pi, clockwise: true)
    ctx.strokePath()

    // The sparkle.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: rgba(0.10, 0.02, 0.25, 0.35))
    ctx.addPath(sparkle(center: center, verticalRadius: 222, horizontalRadius: 192))
    ctx.setFillColor(rgba(1, 1, 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Hairline inner border to lift the edge off dark backgrounds.
    ctx.addPath(shape)
    ctx.setLineWidth(4)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.10))
    ctx.strokePath()
    ctx.restoreGState()
}

func render(pixels: Int) -> CGImage {
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Could not create a \(pixels)px bitmap context")
    }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    let scale = CGFloat(pixels) / canvas
    ctx.scaleBy(x: scale, y: scale)
    drawIcon(in: ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot write \(url.path)"])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot encode \(url.path)"])
    }
}

// MARK: - Iconset → icns

let fileManager = FileManager.default
let outputURL = URL(fileURLWithPath: outputPath)
let workDir = fileManager.temporaryDirectory.appendingPathComponent("GeminiUsageBar-icon-\(UUID().uuidString)")
let iconsetURL = workDir.appendingPathComponent("AppIcon.iconset")

do {
    try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: workDir) }

    let entries: [(name: String, pixels: Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]
    var rendered: [Int: CGImage] = [:]
    for entry in entries {
        let image = rendered[entry.pixels] ?? render(pixels: entry.pixels)
        rendered[entry.pixels] = image
        try writePNG(image, to: iconsetURL.appendingPathComponent(entry.name))
    }

    if let previewPath {
        let previewURL = URL(fileURLWithPath: previewPath)
        try fileManager.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writePNG(rendered[1024] ?? render(pixels: 1024), to: previewURL)
        print("Wrote \(previewURL.path)")
    }

    try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        throw NSError(domain: "make-icon", code: 3, userInfo: [NSLocalizedDescriptionKey: "iconutil failed (\(iconutil.terminationStatus))"])
    }
    print("Wrote \(outputURL.path)")
} catch {
    FileHandle.standardError.write(Data("make-icon: \(error.localizedDescription)\n".utf8))
    exit(1)
}
