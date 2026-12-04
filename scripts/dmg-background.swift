#!/usr/bin/env swift
//
// Draws the DMG window's background from the full logo in branding/ and writes
// branding/dmg-background.tiff (1x and 2x in one file). Run it from anywhere:
//
//     swift scripts/dmg-background.swift
//
// The layout must match scripts/dmg-settings.py: a 640×360 window, the app at
// (180, 200) and Applications at (460, 200), 128 pt icons.
//
// Finder draws icon labels black in light mode and white in dark mode, and a
// DMG background cannot follow the appearance. So the labels sit on a band of
// middle brightness, which reads well with either colour.
//

import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let branding = root.appendingPathComponent("branding")
let output = branding.appendingPathComponent("dmg-background.tiff")

let size = CGSize(width: 640, height: 360)
let appCenter = CGPoint(x: 180, y: 200)
let applicationsCenter = CGPoint(x: 460, y: 200)
let iconSize: CGFloat = 128
let bandTop: CGFloat = appCenter.y + iconSize / 2 + 2

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

guard let logo = NSImage(contentsOf: branding.appendingPathComponent("logo full - dark.png")),
      let logoImage = logo.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    fatalError("cannot read branding/logo full - dark.png")
}

func render(scale: CGFloat) -> URL {
    let width = Int(size.width * scale)
    let height = Int(size.height * scale)
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // Top-left origin, in points.
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)

    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // Sky: a pale, slightly cool gradient.
    let sky = CGGradient(colorsSpace: space, colors: [color(0xFAFCFD), color(0xE6EFF2)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: bandTop), options: [])

    // Band under the icons, in the icon's teal. Its brightness at the label
    // row gives about 4.5:1 contrast against both black and white text.
    let band = CGGradient(colorsSpace: space, colors: [color(0x4F7F8A), color(0x3F6D78)] as CFArray, locations: [0, 1])!
    context.saveGState()
    context.clip(to: CGRect(x: 0, y: bandTop, width: size.width, height: size.height - bandTop))
    context.drawLinearGradient(band, start: CGPoint(x: 0, y: bandTop), end: CGPoint(x: 0, y: size.height), options: [])
    context.restoreGState()
    // A thin highlight along the band's edge.
    context.setFillColor(color(0xFFFFFF, 0.35))
    context.fill(CGRect(x: 0, y: bandTop, width: size.width, height: 1))

    // Soft shadows that ground both icons on the band.
    for center in [appCenter, applicationsCenter] {
        let shadow = CGGradient(colorsSpace: space, colors: [color(0x1C3A40, 0.28), color(0x1C3A40, 0)] as CFArray, locations: [0, 1])!
        context.saveGState()
        context.translateBy(x: center.x, y: bandTop)
        context.scaleBy(x: 1, y: 0.16)
        context.drawRadialGradient(shadow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 62, options: [])
        context.restoreGState()
    }

    // Logo, centred at the top.
    let logoWidth: CGFloat = 250
    let logoHeight = logoWidth * CGFloat(logoImage.height) / CGFloat(logoImage.width)
    let logoRect = CGRect(x: (size.width - logoWidth) / 2, y: 30, width: logoWidth, height: logoHeight)
    context.saveGState()
    context.translateBy(x: 0, y: logoRect.maxY + logoRect.minY)
    context.scaleBy(x: 1, y: -1)
    context.interpolationQuality = .high
    context.draw(logoImage, in: logoRect)
    context.restoreGState()

    // Arrow from the app to Applications.
    let arrowY = appCenter.y
    let start = appCenter.x + iconSize / 2 + 22
    let end = applicationsCenter.x - iconSize / 2 - 22
    context.setStrokeColor(color(0x2F6476, 0.7))
    context.setLineWidth(3.5)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineDash(phase: 0, lengths: [0.1, 9])
    context.move(to: CGPoint(x: start, y: arrowY))
    context.addLine(to: CGPoint(x: end - 6, y: arrowY))
    context.strokePath()
    context.setLineDash(phase: 0, lengths: [])
    context.move(to: CGPoint(x: end - 12, y: arrowY - 12))
    context.addLine(to: CGPoint(x: end, y: arrowY))
    context.addLine(to: CGPoint(x: end - 12, y: arrowY + 12))
    context.strokePath()

    // Caption at the bottom of the band.
    let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    let rounded = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 13) ?? font
    let caption = NSAttributedString(string: "Drag Skroll to Applications", attributes: [
        .font: rounded,
        .foregroundColor: NSColor(cgColor: color(0xFFFFFF, 0.92))!,
        .kern: 0.2,
    ])
    let graphics = NSGraphicsContext(cgContext: context, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let captionSize = caption.size()
    caption.draw(at: CGPoint(x: (size.width - captionSize.width) / 2, y: size.height - 34 - captionSize.height / 2))
    NSGraphicsContext.restoreGraphicsState()

    let image = context.makeImage()!
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("skroll-dmg-background-\(Int(scale))x.png")
    // The 2x image must say 144 dpi, or Finder treats it as a 1x image.
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [
        kCGImagePropertyDPIWidth: 72 * scale,
        kCGImagePropertyDPIHeight: 72 * scale,
    ] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("cannot write \(url.path)")
    }
    return url
}

let oneX = render(scale: 1)
let twoX = render(scale: 2)

let tiffutil = Process()
tiffutil.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiffutil.arguments = ["-cathidpicheck", oneX.path, twoX.path, "-out", output.path]
try tiffutil.run()
tiffutil.waitUntilExit()
guard tiffutil.terminationStatus == 0 else {
    fatalError("tiffutil failed")
}
try? FileManager.default.removeItem(at: oneX)
try? FileManager.default.removeItem(at: twoX)
print("Wrote \(output.path)")
