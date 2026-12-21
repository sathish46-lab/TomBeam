#!/usr/bin/env swift
// Generates the macOS AppIcon PNG set from the shared Mirroring geometry.
// Usage: swift tools/generate_app_icons.swift <repo-root>

import AppKit
import CoreGraphics
import Foundation

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: size,
              height: size,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        fatalError("Could not create graphics context")
    }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let inset = s * 0.095
    let bgRect = CGRect(x: inset, y: inset, width: s - 2.0 * inset, height: s - 2.0 * inset)
    let bgRadius = bgRect.width * 0.225
    let bgPath = roundedRectPath(bgRect, radius: bgRadius)

    ctx.addPath(bgPath)
    ctx.setFillColor(color(0x0B0D12))
    ctx.fillPath()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(color(0x252B38))
    ctx.setLineWidth(max(1.0, s / 128.0))
    ctx.strokePath()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // Shared 108x108 geometry, top-left origin like the Android vector.
    ctx.translateBy(x: bgRect.minX, y: bgRect.maxY)
    let scale = bgRect.width / 108.0
    ctx.scaleBy(x: scale, y: -scale)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Monitor body
    let monitor = roundedRectPath(CGRect(x: 28, y: 34, width: 34, height: 24), radius: 5)
    ctx.addPath(monitor)
    ctx.setFillColor(color(0x5B8CFF))
    ctx.fillPath()

    // Monitor stand
    ctx.setStrokeColor(color(0x5B8CFF))
    ctx.setLineWidth(4)
    ctx.move(to: CGPoint(x: 45, y: 58))
    ctx.addLine(to: CGPoint(x: 45, y: 66))
    ctx.strokePath()
    ctx.move(to: CGPoint(x: 36, y: 66))
    ctx.addLine(to: CGPoint(x: 54, y: 66))
    ctx.strokePath()

    // Phone body
    let phoneRect = CGRect(x: 58, y: 44, width: 20, height: 32)
    let phone = roundedRectPath(phoneRect, radius: 5)
    ctx.addPath(phone)
    ctx.setFillColor(color(0x151922))
    ctx.fillPath()
    ctx.addPath(phone)
    ctx.setStrokeColor(color(0xE8EBF2))
    ctx.setLineWidth(4)
    ctx.strokePath()

    // Phone screen
    let screen = roundedRectPath(CGRect(x: 62.5, y: 51, width: 11, height: 16.5), radius: 1.5)
    ctx.addPath(screen)
    ctx.setFillColor(color(0x5B8CFF))
    ctx.fillPath()

    ctx.restoreGState()

    guard let image = ctx.makeImage() else { fatalError("Could not create image") }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode PNG")
    }
    return data
}

let args = CommandLine.arguments
let root = URL(fileURLWithPath: args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("apps/macos/Mirroring/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let files: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, size) in files {
    let data = renderIcon(size: size)
    try data.write(to: iconset.appendingPathComponent(name))
    print("wrote \(name) (\(size)px, \(data.count) bytes)")
}
