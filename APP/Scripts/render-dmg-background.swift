#!/usr/bin/env swift
// Renders the Retina (1x + 2x) glassmorphic DMG installer background for 趣多多.
// Uses only macOS built-in AppKit / CoreGraphics / CoreText frameworks so it works
// identically on developer Macs and headless Xcode Cloud runners.

import AppKit
import CoreGraphics
import CoreText
import Foundation

struct CanvasSpec {
    static let width: CGFloat = 660
    static let height: CGFloat = 420

    // Finder icon coordinates (top-left origin, logical points).
    // Kept in sync with APP/Scripts/build-dmg.sh.
    static let appIconCenter = CGPoint(x: 176, y: 204)
    static let applicationsIconCenter = CGPoint(x: 484, y: 204)
}

func cgColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        components: [r / 255.0, g / 255.0, b / 255.0, a]
    )!
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawRadialGlow(
    in ctx: CGContext,
    center: CGPoint,
    radius: CGFloat,
    color: (CGFloat, CGFloat, CGFloat),
    alpha: CGFloat
) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let colors = [
        cgColor(color.0, color.1, color.2, alpha),
        cgColor(color.0, color.1, color.2, alpha * 0.35),
        cgColor(color.0, color.1, color.2, 0.0)
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.48, 1.0]
    guard let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: locations) else { return }
    ctx.drawRadialGradient(
        gradient,
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: radius,
        options: [.drawsAfterEndLocation]
    )
}

func drawRefractedRibbon(in ctx: CGContext, origin: CGPoint, size: CGSize, angleDegrees: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: origin.x, y: origin.y)
    ctx.rotate(by: angleDegrees * .pi / 180.0)
    ctx.translateBy(x: -size.width * 0.5, y: -size.height * 0.5)

    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // Rear glass petal
    let rear = CGMutablePath()
    rear.move(to: CGPoint(x: 0, y: size.height * 0.16))
    rear.addQuadCurve(
        to: CGPoint(x: size.width * 0.84, y: size.height * 0.24),
        control: CGPoint(x: size.width * 0.64, y: -size.height * 0.24)
    )
    rear.addQuadCurve(
        to: CGPoint(x: size.width * 0.14, y: size.height * 0.80),
        control: CGPoint(x: size.width * 1.02, y: size.height * 0.60)
    )
    rear.addQuadCurve(
        to: CGPoint(x: 0, y: size.height * 0.16),
        control: CGPoint(x: -size.width * 0.04, y: size.height * 0.60)
    )
    rear.closeSubpath()

    ctx.saveGState()
    ctx.addPath(rear)
    ctx.clip()
    if let g = CGGradient(
        colorsSpace: cs,
        colors: [
            cgColor(244, 155, 198, 0.20),
            cgColor(255, 255, 255, 0.42),
            cgColor(125, 211, 252, 0.34)
        ] as CFArray,
        locations: [0.0, 0.5, 1.0]
    ) {
        ctx.drawLinearGradient(
            g,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: size.width, y: size.height),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.addPath(rear)
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.72))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    // Front glass petal
    let front = CGMutablePath()
    front.move(to: CGPoint(x: size.width * 0.04, y: size.height * 0.76))
    front.addQuadCurve(
        to: CGPoint(x: size.width, y: size.height * 0.41),
        control: CGPoint(x: size.width * 1.04, y: size.height * 0.04)
    )
    front.addQuadCurve(
        to: CGPoint(x: size.width * 0.08, y: size.height),
        control: CGPoint(x: size.width * 0.97, y: size.height * 0.76)
    )
    front.addQuadCurve(
        to: CGPoint(x: size.width * 0.04, y: size.height * 0.76),
        control: CGPoint(x: size.width * 0.16, y: size.height * 0.90)
    )
    front.closeSubpath()

    ctx.saveGState()
    ctx.addPath(front)
    ctx.clip()
    if let g = CGGradient(
        colorsSpace: cs,
        colors: [
            cgColor(255, 255, 255, 0.58),
            cgColor(103, 232, 249, 0.24),
            cgColor(74, 222, 128, 0.22),
            cgColor(255, 255, 255, 0.78),
            cgColor(147, 197, 253, 0.22)
        ] as CFArray,
        locations: [0.0, 0.30, 0.56, 0.78, 1.0]
    ) {
        ctx.drawLinearGradient(
            g,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: size.width, y: size.height),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.addPath(front)
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.85))
    ctx.setLineWidth(1.2)
    ctx.strokePath()

    ctx.restoreGState()
}

func makeFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let preferredNames: [String]
    switch weight {
    case .bold, .heavy:
        preferredNames = ["PingFangSC-Semibold", "PingFangSC-Medium"]
    case .semibold:
        preferredNames = ["PingFangSC-Semibold", "PingFangSC-Medium"]
    case .medium:
        preferredNames = ["PingFangSC-Medium", "PingFangSC-Regular"]
    default:
        preferredNames = ["PingFangSC-Regular"]
    }
    for name in preferredNames {
        if let font = NSFont(name: name, size: size) {
            return font
        }
    }
    return NSFont.systemFont(ofSize: size, weight: weight)
}

func attributedString(
    _ text: String,
    size: CGFloat,
    weight: NSFont.Weight,
    color: NSColor,
    kern: CGFloat = 0
) -> NSAttributedString {
    var attrs: [NSAttributedString.Key: Any] = [
        .font: makeFont(size: size, weight: weight),
        .foregroundColor: color
    ]
    if kern != 0 {
        attrs[.kern] = kern
    }
    return NSAttributedString(string: text, attributes: attrs)
}

func drawText(_ text: NSAttributedString, at point: CGPoint, centeredX: Bool = false) {
    let size = text.size()
    let x = centeredX ? point.x - size.width * 0.5 : point.x
    text.draw(at: CGPoint(x: x, y: point.y))
}

func drawGlassCard(
    in ctx: CGContext,
    rect: CGRect,
    radius: CGFloat,
    topAlpha: CGFloat = 0.66,
    bottomAlpha: CGFloat = 0.44,
    dashedAccent: Bool = false
) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let path = roundedRectPath(rect, radius: radius)

    // Soft ambient shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 8), blur: 20, color: cgColor(15, 28, 60, 0.085))
    ctx.addPath(path)
    ctx.setFillColor(cgColor(255, 255, 255, 0.45))
    ctx.fillPath()
    ctx.restoreGState()

    // Glass fill gradient
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    if let gradient = CGGradient(
        colorsSpace: cs,
        colors: [
            cgColor(255, 255, 255, topAlpha),
            cgColor(246, 250, 255, (topAlpha + bottomAlpha) * 0.5),
            cgColor(255, 255, 255, bottomAlpha)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    ) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }
    // Subtle inner top highlight band
    if let topHighlight = CGGradient(
        colorsSpace: cs,
        colors: [
            cgColor(255, 255, 255, 0.45),
            cgColor(255, 255, 255, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            topHighlight,
            start: CGPoint(x: rect.midX, y: rect.minY),
            end: CGPoint(x: rect.midX, y: rect.minY + 40),
            options: []
        )
    }
    ctx.restoreGState()

    // Outer bright specular edge
    ctx.saveGState()
    ctx.addPath(roundedRectPath(rect.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5))
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.92))
    ctx.setLineWidth(1.2)
    ctx.strokePath()
    ctx.restoreGState()

    // Optional inner dashed drop-target highlight
    if dashedAccent {
        ctx.saveGState()
        let innerRect = rect.insetBy(dx: 8, dy: 8)
        ctx.addPath(roundedRectPath(innerRect, radius: max(4, radius - 7)))
        ctx.setStrokeColor(cgColor(16, 185, 129, 0.34))
        ctx.setLineWidth(1.4)
        ctx.setLineDash(phase: 0, lengths: [6, 5])
        ctx.strokePath()
        ctx.restoreGState()
    }
}

func drawWaveformMark(in ctx: CGContext, origin: CGPoint, height: CGFloat) {
    // Matches the brand waveform icon in AppShell.swift (GlassPalette.green).
    let w = height * 1.42
    let midY = origin.y + height * 0.52
    let p = CGMutablePath()
    p.move(to: CGPoint(x: origin.x, y: midY))
    p.addLine(to: CGPoint(x: origin.x + w * 0.22, y: midY))
    p.addLine(to: CGPoint(x: origin.x + w * 0.36, y: origin.y + height * 0.16))
    p.addLine(to: CGPoint(x: origin.x + w * 0.54, y: origin.y + height * 0.86))
    p.addLine(to: CGPoint(x: origin.x + w * 0.72, y: origin.y + height * 0.30))
    p.addLine(to: CGPoint(x: origin.x + w * 0.83, y: midY))
    p.addLine(to: CGPoint(x: origin.x + w, y: midY))

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 7, color: cgColor(9, 194, 46, 0.32))
    ctx.addPath(p)
    ctx.setStrokeColor(cgColor(9, 194, 46, 1.0))
    ctx.setLineWidth(2.9)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawDragArrow(in ctx: CGContext, center: CGPoint) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let pillRect = CGRect(x: center.x - 40, y: center.y - 22, width: 80, height: 44)
    drawGlassCard(in: ctx, rect: pillRect, radius: 22, topAlpha: 0.78, bottomAlpha: 0.55)

    // Trailing motion dots (left -> right increasing opacity)
    let dotOffsets: [(CGFloat, CGFloat, CGFloat)] = [
        (-25.0, 2.2, 0.28),
        (-16.5, 2.7, 0.54)
    ]
    for (dx, r, alpha) in dotOffsets {
        ctx.saveGState()
        ctx.setFillColor(cgColor(14, 190, 82, alpha))
        ctx.fillEllipse(in: CGRect(x: center.x + dx - r, y: center.y - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
    }

    // Main arrow shaft + chevron head rendered via stroked path with green -> cyan gradient
    let arrowPath = CGMutablePath()
    arrowPath.move(to: CGPoint(x: center.x - 8, y: center.y))
    arrowPath.addLine(to: CGPoint(x: center.x + 21, y: center.y))
    arrowPath.move(to: CGPoint(x: center.x + 11.5, y: center.y - 9.5))
    arrowPath.addLine(to: CGPoint(x: center.x + 22, y: center.y))
    arrowPath.addLine(to: CGPoint(x: center.x + 11.5, y: center.y + 9.5))

    let stroked = arrowPath.copy(
        strokingWithWidth: 3.4,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 4
    )

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: cgColor(9, 194, 46, 0.28))
    ctx.addPath(stroked)
    ctx.clip()
    if let grad = CGGradient(
        colorsSpace: cs,
        colors: [
            cgColor(9, 194, 46, 1.0),
            cgColor(16, 185, 129, 1.0),
            cgColor(14, 165, 233, 1.0)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    ) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: center.x - 10, y: center.y),
            end: CGPoint(x: center.x + 24, y: center.y),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle helper label underneath the arrow capsule
    let hint = attributedString(
        "拖入安装",
        size: 11.5,
        weight: .medium,
        color: NSColor(srgbRed: 0.22, green: 0.29, blue: 0.42, alpha: 0.92)
    )
    drawText(hint, at: CGPoint(x: center.x, y: center.y + 30), centeredX: true)
}

func drawStepItem(
    in ctx: CGContext,
    number: String,
    badgeColor: (CGFloat, CGFloat, CGFloat),
    title: String,
    subtitle: String,
    origin: CGPoint
) {
    let badgeSize: CGFloat = 22
    let badgeRect = CGRect(x: origin.x, y: origin.y + 6, width: badgeSize, height: badgeSize)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: cgColor(badgeColor.0, badgeColor.1, badgeColor.2, 0.25))
    ctx.setFillColor(cgColor(badgeColor.0, badgeColor.1, badgeColor.2, 0.95))
    ctx.fillEllipse(in: badgeRect)
    ctx.restoreGState()

    let numStr = attributedString(number, size: 11.5, weight: .semibold, color: .white)
    let numSize = numStr.size()
    numStr.draw(at: CGPoint(
        x: badgeRect.midX - numSize.width * 0.5,
        y: badgeRect.midY - numSize.height * 0.5 - 0.5
    ))

    let titleStr = attributedString(
        title,
        size: 12.2,
        weight: .semibold,
        color: NSColor(srgbRed: 0.045, green: 0.075, blue: 0.15, alpha: 0.96)
    )
    let subStr = attributedString(
        subtitle,
        size: 10.2,
        weight: .regular,
        color: NSColor(srgbRed: 0.27, green: 0.33, blue: 0.45, alpha: 0.92)
    )
    titleStr.draw(at: CGPoint(x: origin.x + badgeSize + 9, y: origin.y + 0.5))
    subStr.draw(at: CGPoint(x: origin.x + badgeSize + 9, y: origin.y + 18.5))
}

func drawChevronSeparator(in ctx: CGContext, at center: CGPoint) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: center.x - 3.5, y: center.y - 5.5))
    p.addLine(to: CGPoint(x: center.x + 2.5, y: center.y))
    p.addLine(to: CGPoint(x: center.x - 3.5, y: center.y + 5.5))
    ctx.saveGState()
    ctx.addPath(p)
    ctx.setStrokeColor(cgColor(100, 116, 139, 0.45))
    ctx.setLineWidth(1.6)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

func renderBackground(scale: Int, outputPath: String) throws {
    let pixelW = Int(CanvasSpec.width) * scale
    let pixelH = Int(CanvasSpec.height) * scale

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "RenderDMG", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    // Set logical point size so DPI metadata matches 72 * scale.
    rep.size = NSSize(width: CanvasSpec.width, height: CanvasSpec.height)

    guard let baseNsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "RenderDMG", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }

    let ctx = baseNsCtx.cgContext
    // Flip to top-left origin in logical point coordinates and wrap as flipped NSGraphicsContext
    // so both CoreGraphics drawing and NSAttributedString text render right-side-up.
    ctx.translateBy(x: 0, y: CanvasSpec.height)
    ctx.scaleBy(x: 1, y: -1)
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    nsCtx.shouldAntialias = true
    nsCtx.imageInterpolation = .high

    let W = CanvasSpec.width
    let H = CanvasSpec.height
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // 1. Base pastel gradient matching GlassBackdrop
    if let bgGradient = CGGradient(
        colorsSpace: cs,
        colors: [
            cgColor(252, 232, 241, 1.0),
            cgColor(216, 229, 250, 1.0),
            cgColor(207, 217, 244, 1.0)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    ) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: W, y: H),
            options: []
        )
    }

    // 2. Soft ambient radial glows
    drawRadialGlow(in: ctx, center: CGPoint(x: W * 0.22, y: H * 0.64), radius: W * 0.39, color: (52, 211, 153), alpha: 0.23)
    drawRadialGlow(in: ctx, center: CGPoint(x: W * 0.44, y: H * 0.16), radius: W * 0.34, color: (255, 255, 255), alpha: 0.52)
    drawRadialGlow(in: ctx, center: CGPoint(x: W * 0.90, y: H * 0.80), radius: W * 0.36, color: (217, 119, 246), alpha: 0.16)
    drawRadialGlow(in: ctx, center: CGPoint(x: W * 0.92, y: H * 0.15), radius: W * 0.30, color: (56, 189, 248), alpha: 0.22)

    // 3. Signature refracted glass folds kept clear of the drop cards
    drawRefractedRibbon(in: ctx, origin: CGPoint(x: W * 0.97, y: H * 0.04), size: CGSize(width: 118, height: 104), angleDegrees: -19)
    drawRefractedRibbon(in: ctx, origin: CGPoint(x: W * 0.02, y: H * 0.74), size: CGSize(width: 132, height: 118), angleDegrees: -11)

    // 4. Header brand lockup (centered)
    let inkColor = NSColor(srgbRed: 0.045, green: 0.075, blue: 0.15, alpha: 1.0)
    let secondaryColor = NSColor(srgbRed: 0.24, green: 0.29, blue: 0.40, alpha: 0.96)

    let titleText = attributedString("趣多多", size: 24, weight: .semibold, color: inkColor, kern: 0.5)
    let badgeText = attributedString(
        "macOS · Apple Silicon",
        size: 10.8,
        weight: .medium,
        color: NSColor(srgbRed: 0.14, green: 0.25, blue: 0.38, alpha: 0.92)
    )
    let waveHeight: CGFloat = 22
    let waveWidth: CGFloat = waveHeight * 1.42
    let titleSize = titleText.size()
    let badgeSize = badgeText.size()
    let badgePadX: CGFloat = 10
    let badgeW = badgeSize.width + badgePadX * 2
    let badgeH: CGFloat = 22
    let headerGap1: CGFloat = 9
    let headerGap2: CGFloat = 10
    let headerTotalW = waveWidth + headerGap1 + titleSize.width + headerGap2 + badgeW
    let headerStartX = (W - headerTotalW) * 0.5
    let headerMidY: CGFloat = 41

    drawWaveformMark(in: ctx, origin: CGPoint(x: headerStartX, y: headerMidY - waveHeight * 0.5), height: waveHeight)
    titleText.draw(at: CGPoint(x: headerStartX + waveWidth + headerGap1, y: headerMidY - titleSize.height * 0.5))

    let badgeX = headerStartX + waveWidth + headerGap1 + titleSize.width + headerGap2
    let badgeRect = CGRect(x: badgeX, y: headerMidY - badgeH * 0.5 + 0.5, width: badgeW, height: badgeH)
    let badgePath = roundedRectPath(badgeRect, radius: badgeH * 0.5)
    ctx.saveGState()
    ctx.addPath(badgePath)
    ctx.setFillColor(cgColor(255, 255, 255, 0.58))
    ctx.fillPath()
    ctx.addPath(badgePath)
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.9))
    ctx.setLineWidth(1.0)
    ctx.strokePath()
    ctx.restoreGState()
    badgeText.draw(at: CGPoint(
        x: badgeRect.minX + badgePadX,
        y: badgeRect.midY - badgeSize.height * 0.5 - 0.5
    ))

    let subtitleText = attributedString(
        "将左侧「趣多多」图标拖入右侧「应用程序」即可安装或更新",
        size: 13.0,
        weight: .regular,
        color: secondaryColor
    )
    drawText(subtitleText, at: CGPoint(x: W * 0.5, y: 66), centeredX: true)

    // 5. Left & Right glass drop-slot cards
    let cardW: CGFloat = 200
    let cardH: CGFloat = 216
    let cardY: CGFloat = 104
    let leftCardRect = CGRect(
        x: CanvasSpec.appIconCenter.x - cardW * 0.5,
        y: cardY,
        width: cardW,
        height: cardH
    )
    let rightCardRect = CGRect(
        x: CanvasSpec.applicationsIconCenter.x - cardW * 0.5,
        y: cardY,
        width: cardW,
        height: cardH
    )

    drawGlassCard(in: ctx, rect: leftCardRect, radius: 26, topAlpha: 0.72, bottomAlpha: 0.46, dashedAccent: false)
    drawGlassCard(in: ctx, rect: rightCardRect, radius: 26, topAlpha: 0.68, bottomAlpha: 0.44, dashedAccent: true)

    let leftTag = attributedString(
        "拖动应用图标",
        size: 11.0,
        weight: .medium,
        color: NSColor(srgbRed: 0.30, green: 0.36, blue: 0.48, alpha: 0.86)
    )
    drawText(leftTag, at: CGPoint(x: leftCardRect.midX, y: leftCardRect.minY + 14), centeredX: true)

    let rightTag = attributedString(
        "松手完成安装",
        size: 11.0,
        weight: .medium,
        color: NSColor(srgbRed: 0.04, green: 0.56, blue: 0.29, alpha: 0.92)
    )
    drawText(rightTag, at: CGPoint(x: rightCardRect.midX, y: rightCardRect.minY + 14), centeredX: true)

    // 6. Central drag arrow pill aligned with icon vertical center
    drawDragArrow(
        in: ctx,
        center: CGPoint(
            x: (CanvasSpec.appIconCenter.x + CanvasSpec.applicationsIconCenter.x) * 0.5,
            y: CanvasSpec.appIconCenter.y
        )
    )

    // 7. Bottom 3-step onboarding bar
    let barRect = CGRect(x: 34, y: 342, width: W - 68, height: 52)
    drawGlassCard(in: ctx, rect: barRect, radius: 16, topAlpha: 0.66, bottomAlpha: 0.48)

    let stepY = barRect.minY + 9
    drawStepItem(
        in: ctx,
        number: "1",
        badgeColor: (9, 194, 46),
        title: "拖入应用程序",
        subtitle: "升级可直接覆盖替换",
        origin: CGPoint(x: barRect.minX + 20, y: stepY)
    )
    drawChevronSeparator(in: ctx, at: CGPoint(x: barRect.minX + 194, y: barRect.midY))

    drawStepItem(
        in: ctx,
        number: "2",
        badgeColor: (14, 165, 233),
        title: "打开「趣多多」",
        subtitle: "从应用程序或启动台启动",
        origin: CGPoint(x: barRect.minX + 212, y: stepY)
    )
    drawChevronSeparator(in: ctx, at: CGPoint(x: barRect.minX + 398, y: barRect.midY))

    drawStepItem(
        in: ctx,
        number: "3",
        badgeColor: (124, 58, 237),
        title: "导入订阅连接",
        subtitle: "首次连接允许 VPN 权限",
        origin: CGPoint(x: barRect.minX + 416, y: stepY)
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "RenderDMG", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
}

func main() throws {
    let args = CommandLine.arguments
    guard args.count >= 2 else {
        fputs("Usage: render-dmg-background.swift <output-dir-or-tiff-path>\n", stderr)
        exit(2)
    }

    let target = args[1]
    let fm = FileManager.default
    let outURL = URL(fileURLWithPath: target)

    let workDir: URL
    let finalTiffURL: URL
    var keepPNGs = false
    if target.hasSuffix(".tiff") || target.hasSuffix(".tif") {
        finalTiffURL = outURL
        workDir = outURL.deletingLastPathComponent()
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
    } else {
        workDir = outURL
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        finalTiffURL = workDir.appendingPathComponent("dmg-background.tiff")
        keepPNGs = true
    }

    let png1x = keepPNGs
        ? workDir.appendingPathComponent("dmg-background@1x.png")
        : fm.temporaryDirectory.appendingPathComponent("qdd-dmg-bg-1x-\(UUID().uuidString).png")
    let png2x = keepPNGs
        ? workDir.appendingPathComponent("dmg-background@2x.png")
        : fm.temporaryDirectory.appendingPathComponent("qdd-dmg-bg-2x-\(UUID().uuidString).png")

    defer {
        if !keepPNGs {
            try? fm.removeItem(at: png1x)
            try? fm.removeItem(at: png2x)
        }
    }

    try renderBackground(scale: 1, outputPath: png1x.path)
    try renderBackground(scale: 2, outputPath: png2x.path)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
    proc.arguments = ["-cathidpicheck", png1x.path, png2x.path, "-out", finalTiffURL.path]
    let errPipe = Pipe()
    proc.standardError = errPipe
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else {
        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw NSError(domain: "RenderDMG", code: Int(proc.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: "tiffutil failed: \(errText)"
        ])
    }

    print("Rendered HiDPI DMG background: \(finalTiffURL.path)")
}

do {
    try main()
} catch {
    fputs("[render-dmg-background] ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
