import AppKit
import CoreGraphics
import Foundation

// Usage:
//   swift generate-icon.swift --icns <output.icns> [--badge <letter>] [--color-index <n>]
//   swift generate-icon.swift --png <output.png> --size <px> [--badge <letter>] [--color-index <n>]

struct Options {
    var icnsPath: String?
    var pngPath: String?
    var size: Int = 512
    var badge: String?
    var colorIndex: Int = 0
}

func parseArgs() -> Options {
    var opts = Options()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--icns":
            if i + 1 < args.count { opts.icnsPath = args[i + 1]; i += 1 }
        case "--png":
            if i + 1 < args.count { opts.pngPath = args[i + 1]; i += 1 }
        case "--size":
            if i + 1 < args.count { opts.size = Int(args[i + 1]) ?? 512; i += 1 }
        case "--badge":
            if i + 1 < args.count { opts.badge = args[i + 1]; i += 1 }
        case "--color-index":
            if i + 1 < args.count { opts.colorIndex = Int(args[i + 1]) ?? 0; i += 1 }
        default:
            break
        }
        i += 1
    }
    return opts
}

func renderIcon(size: Int, badge: String?, colorIndex: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Full-bleed macOS browser window card (no dark outer backdrop)
    let cardW = s * 0.86
    let cardH = s * 0.78
    let cardRect = CGRect(
        x: (s - cardW) / 2,
        y: (s - cardH) / 2,
        width: cardW,
        height: cardH
    )
    let cardRadius = cardW * 0.18
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

    // Soft elevation shadow so the window stands out cleanly on both light and dark surfaces
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.02),
        blur: s * 0.055,
        color: NSColor.black.withAlphaComponent(0.24).cgColor
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(NSColor(srgbRed: 0.99, green: 0.995, blue: 1.0, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Window interior (titlebar + Chrome emblem)
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let titleH = cardH * 0.24
    let titleRect = CGRect(x: cardRect.minX, y: cardRect.maxY - titleH, width: cardRect.width, height: titleH)
    let titleColors = [
        NSColor(srgbRed: 0.93, green: 0.945, blue: 0.97, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.88, green: 0.90, blue: 0.94, alpha: 1.0).cgColor
    ] as CFArray
    if let titleGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: titleColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            titleGrad,
            start: CGPoint(x: titleRect.midX, y: titleRect.maxY),
            end: CGPoint(x: titleRect.midX, y: titleRect.minY),
            options: []
        )
    }

    // Subtle hairline separator under titlebar
    ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.12, blue: 0.20, alpha: 0.10).cgColor)
    ctx.fill(CGRect(x: cardRect.minX, y: titleRect.minY, width: cardRect.width, height: max(1.0, s * 0.01)))

    // macOS traffic lights
    let dotR = max(1.2, cardW * 0.036)
    let dotY = titleRect.midY
    let dotStartX = cardRect.minX + cardW * 0.13
    let dotColors: [NSColor] = [
        NSColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 1.0),
        NSColor(srgbRed: 1.0, green: 0.74, blue: 0.18, alpha: 1.0),
        NSColor(srgbRed: 0.15, green: 0.79, blue: 0.25, alpha: 1.0)
    ]
    for (idx, col) in dotColors.enumerated() {
        let cx = dotStartX + CGFloat(idx) * (dotR * 3.0)
        ctx.setFillColor(col.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
    }

    // Large, vibrant Chrome-inspired emblem centered in the window body
    let bodyH = cardH - titleH
    let center = CGPoint(x: cardRect.midX, y: cardRect.minY + bodyH * 0.5)
    let outerR = bodyH * 0.39
    let ringW = outerR * 0.44
    let midR = outerR - ringW * 0.5

    let segments: [(CGFloat, CGFloat, NSColor)] = [
        (30, 150, NSColor(srgbRed: 0.92, green: 0.26, blue: 0.21, alpha: 1.0)),  // Red
        (150, 270, NSColor(srgbRed: 0.20, green: 0.66, blue: 0.33, alpha: 1.0)), // Green
        (270, 390, NSColor(srgbRed: 0.98, green: 0.74, blue: 0.02, alpha: 1.0))  // Yellow
    ]
    ctx.setLineWidth(ringW)
    ctx.setLineCap(.butt)
    for (startDeg, endDeg, color) in segments {
        ctx.beginPath()
        ctx.addArc(
            center: center,
            radius: midR,
            startAngle: startDeg * .pi / 180,
            endAngle: endDeg * .pi / 180,
            clockwise: false
        )
        ctx.setStrokeColor(color.cgColor)
        ctx.strokePath()
    }

    // Crisp white inner gap ring + blue center core
    let gapR = outerR * 0.48
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(x: center.x - gapR, y: center.y - gapR, width: gapR * 2, height: gapR * 2))

    let coreR = outerR * 0.39
    ctx.setFillColor(NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1.0).cgColor)
    ctx.fillEllipse(in: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2))
    ctx.restoreGState()

    // Crisp outer border around the window card (ensures clear silhouette on white backgrounds)
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(NSColor(srgbRed: 0.08, green: 0.12, blue: 0.20, alpha: 0.18).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.016))
    ctx.strokePath()
    ctx.restoreGState()

    // Optional profile initial badge in bottom-right corner
    if let badge = badge, !badge.isEmpty, size >= 32 {
        let badgePalette: [NSColor] = [
            NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1.0),
            NSColor(srgbRed: 0.14, green: 0.70, blue: 0.49, alpha: 1.0),
            NSColor(srgbRed: 0.95, green: 0.52, blue: 0.18, alpha: 1.0),
            NSColor(srgbRed: 0.64, green: 0.35, blue: 0.91, alpha: 1.0),
            NSColor(srgbRed: 0.90, green: 0.29, blue: 0.43, alpha: 1.0)
        ]
        let bSize = s * 0.34
        let bRect = CGRect(
            x: cardRect.maxX - bSize * 0.88,
            y: cardRect.minY - bSize * 0.10,
            width: bSize,
            height: bSize
        )

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.015),
            blur: s * 0.04,
            color: NSColor.black.withAlphaComponent(0.32).cgColor
        )
        ctx.setFillColor(badgePalette[abs(colorIndex) % badgePalette.count].cgColor)
        ctx.fillEllipse(in: bRect)
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(max(1.5, s * 0.022))
        ctx.strokeEllipse(in: bRect)

        let letter = String(badge.prefix(1)).uppercased()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: bSize * 0.56, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let attrStr = NSAttributedString(string: letter, attributes: attrs)
        let strSize = attrStr.size()
        let drawPoint = CGPoint(
            x: bRect.midX - strSize.width / 2,
            y: bRect.midY - strSize.height / 2 - bSize * 0.03
        )
        attrStr.draw(at: drawPoint)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let opts = parseArgs()

if let pngPath = opts.pngPath {
    guard let data = renderIcon(size: opts.size, badge: opts.badge, colorIndex: opts.colorIndex) else {
        fputs("Failed to render PNG\n", stderr)
        exit(1)
    }
    let outURL = URL(fileURLWithPath: pngPath)
    try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: outURL)
}

if let icnsPath = opts.icnsPath {
    let specs: [(String, Int)] = [
        ("icp4", 16),   // 16x16
        ("ic11", 32),   // 16x16@2x
        ("icp5", 32),   // 32x32
        ("ic12", 64),   // 32x32@2x
        ("ic07", 128),  // 128x128
        ("ic13", 256),  // 128x128@2x
        ("ic08", 256),  // 256x256
        ("ic14", 512),  // 256x256@2x
        ("ic09", 512),  // 512x512
        ("ic10", 1024)  // 512x512@2x
    ]

    var body = Data()
    for (fourCC, px) in specs {
        guard let pngData = renderIcon(size: px, badge: opts.badge, colorIndex: opts.colorIndex) else {
            fputs("Failed to render \(fourCC) (\(px)px)\n", stderr)
            exit(1)
        }
        let chunkLen = UInt32(8 + pngData.count).bigEndian
        body.append(contentsOf: fourCC.utf8)
        withUnsafeBytes(of: chunkLen) { body.append(contentsOf: $0) }
        body.append(pngData)
    }

    var icns = Data()
    let totalLen = UInt32(8 + body.count).bigEndian
    icns.append(contentsOf: "icns".utf8)
    withUnsafeBytes(of: totalLen) { icns.append(contentsOf: $0) }
    icns.append(body)

    let outURL = URL(fileURLWithPath: icnsPath)
    try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try icns.write(to: outURL)
}
