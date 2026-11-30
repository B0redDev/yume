#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-dmg-background.swift <output-directory>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let logicalWidth: CGFloat = 660
let logicalHeight: CGFloat = 400

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
    NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

func renderBackground(scale: Int, to fileURL: URL) throws {
    let pixelWidth = Int(logicalWidth) * scale
    let pixelHeight = Int(logicalHeight) * scale
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    guard let cg = CGContext(
        data: nil,
        width: pixelWidth,
        height: pixelHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw NSError(domain: "DMGBackground", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate CGContext"])
    }

    cg.translateBy(x: 0, y: CGFloat(pixelHeight))
    cg.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    cg.setShouldAntialias(true)
    cg.setAllowsAntialiasing(true)

    let flippedCtx = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedCtx

    let canvasRect = CGRect(x: 0, y: 0, width: logicalWidth, height: logicalHeight)

    color(230, 233, 239).setFill()
    canvasRect.fill()

    let stamp = NSBezierPath()
    stamp.move(to: CGPoint(x: 492, y: -12))
    stamp.line(to: CGPoint(x: 580, y: -12))
    stamp.line(to: CGPoint(x: 568, y: 61))
    stamp.curve(to: CGPoint(x: 556, y: 74), controlPoint1: CGPoint(x: 567, y: 69), controlPoint2: CGPoint(x: 563, y: 73))
    stamp.line(to: CGPoint(x: 474, y: 84))
    stamp.curve(to: CGPoint(x: 461, y: 70), controlPoint1: CGPoint(x: 462, y: 85), controlPoint2: CGPoint(x: 458, y: 81))
    stamp.close()
    stamp.move(to: CGPoint(x: 605, y: -12))
    stamp.line(to: CGPoint(x: 674, y: -12))
    stamp.line(to: CGPoint(x: 674, y: 62))
    stamp.line(to: CGPoint(x: 597, y: 71))
    stamp.curve(to: CGPoint(x: 586, y: 58), controlPoint1: CGPoint(x: 587, y: 72), controlPoint2: CGPoint(x: 584, y: 67))
    stamp.close()
    stamp.move(to: CGPoint(x: 479, y: 98))
    stamp.line(to: CGPoint(x: 674, y: 75))
    stamp.line(to: CGPoint(x: 674, y: 148))
    stamp.line(to: CGPoint(x: 478, y: 148))
    stamp.curve(to: CGPoint(x: 461, y: 132), controlPoint1: CGPoint(x: 468, y: 148), controlPoint2: CGPoint(x: 461, y: 143))
    stamp.line(to: CGPoint(x: 461, y: 117))
    stamp.curve(to: CGPoint(x: 479, y: 98), controlPoint1: CGPoint(x: 461, y: 106), controlPoint2: CGPoint(x: 467, y: 100))
    stamp.close()

    NSGraphicsContext.saveGraphicsState()
    cg.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: NSColor.white.cgColor)
    color(224, 228, 235).setFill()
    stamp.fill()
    NSGraphicsContext.restoreGraphicsState()

    let heading = NSAttributedString(string: "Trascina Yume\nin Applicazioni", attributes: [
        .font: NSFont.systemFont(ofSize: 26),
        .foregroundColor: color(26, 32, 46)
    ])
    heading.draw(in: CGRect(x: 44, y: 50, width: 330, height: 84))

    cg.setStrokeColor(color(255, 59, 37).cgColor)
    cg.setLineWidth(2)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.move(to: CGPoint(x: 207, y: 250))
    cg.addQuadCurve(to: CGPoint(x: 440, y: 250), control: CGPoint(x: 310, y: 161))
    cg.move(to: CGPoint(x: 437, y: 240))
    cg.addLine(to: CGPoint(x: 440, y: 250))
    cg.addLine(to: CGPoint(x: 429, y: 251))
    cg.strokePath()

    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = cg.makeImage() else {
        throw NSError(domain: "DMGBackground", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to snapshot CGImage"])
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: logicalWidth, height: logicalHeight)

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "DMGBackground", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: fileURL)
}

try renderBackground(scale: 1, to: outputDir.appendingPathComponent("background.png"))
try renderBackground(scale: 2, to: outputDir.appendingPathComponent("background@2x.png"))
print("Generated DMG backgrounds in \(outputDir.path)")
