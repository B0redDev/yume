#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

func renderIcon(pixelSize: Int) -> Data? {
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
    ) else { return nil }

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // Flip to top-left origin for clean layout math (1024x1024 canvas)
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    let cs = CGColorSpaceCreateDeviceRGB()
    let squircleRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squirclePath = CGPath(
        roundedRect: squircleRect,
        cornerWidth: 185,
        cornerHeight: 185,
        transform: nil
    )

    // Soft macOS icon drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 32,
        color: CGColor(colorSpace: cs, components: [0.03, 0.05, 0.12, 0.34])!
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.08, 0.11, 0.22, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip squircle body & fill deep midnight-indigo gradient
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let bgColors = [
        CGColor(colorSpace: cs, components: [0.075, 0.105, 0.215, 1.0])!,
        CGColor(colorSpace: cs, components: [0.125, 0.205, 0.420, 1.0])!,
        CGColor(colorSpace: cs, components: [0.175, 0.305, 0.595, 1.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 512, y: 100),
            end: CGPoint(x: 512, y: 924),
            options: []
        )
    }

    // Subtle radial ambient glow behind emblem
    let glowColors = [
        CGColor(colorSpace: cs, components: [0.36, 0.58, 0.98, 0.28])!,
        CGColor(colorSpace: cs, components: [0.36, 0.58, 0.98, 0.0])!
    ] as CFArray
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: 512, y: 440),
            startRadius: 0,
            endCenter: CGPoint(x: 512, y: 440),
            endRadius: 390,
            options: [.drawsBeforeStartLocation]
        )
    }

    // Crescent moon above the open book ("Yume" = dream), built as a single pure closed vector path
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -8),
        blur: 20,
        color: CGColor(colorSpace: cs, components: [0.55, 0.78, 1.0, 0.45])!
    )
    // Pure vector crescent: outer circle center (512, 308) r=88, inner circle center (552, 286) r=74
    let r1: CGFloat = 88
    let c1 = CGPoint(x: 512, y: 308)
    let r2: CGFloat = 74
    let c2 = CGPoint(x: 552, y: 286)
    let dx = c2.x - c1.x
    let dy = c2.y - c1.y
    let d = hypot(dx, dy)
    let a = (r1 * r1 - r2 * r2 + d * d) / (2 * d)
    let h = sqrt(max(0, r1 * r1 - a * a))
    let px = c1.x + a * dx / d
    let py = c1.y + a * dy / d
    let i1 = CGPoint(x: px + h * (-dy) / d, y: py + h * dx / d)
    let i2 = CGPoint(x: px - h * (-dy) / d, y: py - h * dx / d)

    let outerStart = atan2(i1.y - c1.y, i1.x - c1.x)
    let outerEnd = atan2(i2.y - c1.y, i2.x - c1.x)
    let innerStart = atan2(i2.y - c2.y, i2.x - c2.x)
    let innerEnd = atan2(i1.y - c2.y, i1.x - c2.x)

    let crescentPath = CGMutablePath()
    crescentPath.addArc(center: c1, radius: r1, startAngle: outerStart, endAngle: outerEnd, clockwise: false)
    crescentPath.addArc(center: c2, radius: r2, startAngle: innerStart, endAngle: innerEnd, clockwise: true)
    crescentPath.closeSubpath()

    ctx.addPath(crescentPath)
    ctx.clip()
    let moonColors = [
        CGColor(colorSpace: cs, components: [1.0, 0.985, 0.93, 1.0])!,
        CGColor(colorSpace: cs, components: [0.85, 0.92, 1.0, 1.0])!
    ] as CFArray
    if let mGrad = CGGradient(colorsSpace: cs, colors: moonColors, locations: [0, 1]) {
        ctx.drawLinearGradient(mGrad, start: CGPoint(x: 424, y: 220), end: CGPoint(x: 580, y: 396), options: [])
    }
    ctx.restoreGState()

    // Tiny star sparkles beside the crescent
    func drawStar(cx: CGFloat, cy: CGFloat, r: CGFloat, alpha: CGFloat) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: cx, y: cy - r))
        p.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + r * 0.18, y: cy - r * 0.18))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + r * 0.18, y: cy + r * 0.18))
        p.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - r * 0.18, y: cy + r * 0.18))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - r * 0.18, y: cy - r * 0.18))
        ctx.addPath(p)
        ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 0.98, 0.92, alpha])!)
        ctx.fillPath()
    }
    drawStar(cx: 672, cy: 292, r: 22, alpha: 0.92)
    drawStar(cx: 356, cy: 332, r: 13, alpha: 0.65)

    // Back page stack / cover cradle beneath open manga
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 24,
        color: CGColor(colorSpace: cs, components: [0.02, 0.04, 0.12, 0.42])!
    )
    let coverBack = CGMutablePath()
    coverBack.move(to: CGPoint(x: 244, y: 482))
    coverBack.addLine(to: CGPoint(x: 492, y: 506))
    coverBack.addLine(to: CGPoint(x: 532, y: 506))
    coverBack.addLine(to: CGPoint(x: 780, y: 482))
    coverBack.addQuadCurve(to: CGPoint(x: 786, y: 744), control: CGPoint(x: 794, y: 616))
    coverBack.addQuadCurve(to: CGPoint(x: 512, y: 760), control: CGPoint(x: 650, y: 734))
    coverBack.addQuadCurve(to: CGPoint(x: 238, y: 744), control: CGPoint(x: 374, y: 734))
    coverBack.addQuadCurve(to: CGPoint(x: 244, y: 482), control: CGPoint(x: 230, y: 616))
    ctx.addPath(coverBack)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.76, 0.83, 0.95, 0.95])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Open left manga page
    let leftPage = CGMutablePath()
    leftPage.move(to: CGPoint(x: 262, y: 454))
    leftPage.addQuadCurve(to: CGPoint(x: 504, y: 496), control: CGPoint(x: 392, y: 444))
    leftPage.addLine(to: CGPoint(x: 504, y: 734))
    leftPage.addQuadCurve(to: CGPoint(x: 256, y: 718), control: CGPoint(x: 386, y: 696))
    leftPage.closeSubpath()

    ctx.addPath(leftPage)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.985, 0.988, 0.996, 1.0])!)
    ctx.fillPath()

    // Open right manga page
    let rightPage = CGMutablePath()
    rightPage.move(to: CGPoint(x: 762, y: 454))
    rightPage.addQuadCurve(to: CGPoint(x: 520, y: 496), control: CGPoint(x: 632, y: 444))
    rightPage.addLine(to: CGPoint(x: 520, y: 734))
    rightPage.addQuadCurve(to: CGPoint(x: 768, y: 718), control: CGPoint(x: 638, y: 696))
    rightPage.closeSubpath()

    ctx.addPath(rightPage)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.935, 0.952, 0.985, 1.0])!)
    ctx.fillPath()

    // Subtle center gutter fold
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.40, 0.50, 0.72, 0.35])!)
    ctx.setLineWidth(4)
    ctx.move(to: CGPoint(x: 512, y: 494))
    ctx.addLine(to: CGPoint(x: 512, y: 736))
    ctx.strokePath()

    // Subtle manga panel lines on left & right pages
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.55, 0.64, 0.80, 0.35])!)
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    // Left page manga frame lines
    ctx.move(to: CGPoint(x: 304, y: 512))
    ctx.addQuadCurve(to: CGPoint(x: 462, y: 530), control: CGPoint(x: 384, y: 504))
    ctx.move(to: CGPoint(x: 300, y: 562))
    ctx.addQuadCurve(to: CGPoint(x: 462, y: 576), control: CGPoint(x: 382, y: 554))
    ctx.move(to: CGPoint(x: 298, y: 616))
    ctx.addQuadCurve(to: CGPoint(x: 416, y: 622), control: CGPoint(x: 358, y: 608))
    ctx.strokePath()

    // Subtle Japanese vermilion hanko seal dot in lower-right page corner
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.89, 0.27, 0.23, 1.0])!)
    ctx.fillEllipse(in: CGRect(x: 694, y: 644, width: 34, height: 34))

    // Top inner specular rim highlight
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.18])!)
    ctx.setLineWidth(4)
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconsetDir = rootDir.appendingPathComponent("Resources/AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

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

for (filename, size) in specs {
    guard let data = renderIcon(pixelSize: size) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    try data.write(to: iconsetDir.appendingPathComponent(filename))
}

print("Generated iconset at \(iconsetDir.path)")
