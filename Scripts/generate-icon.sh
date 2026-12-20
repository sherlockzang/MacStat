#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$PROJECT_DIR/Resources"
mkdir -p "$OUT_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ICONSET="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"

swift - "$ICONSET" "$OUT_DIR/icon-preview.png" <<'EOF'
import AppKit
import CoreGraphics

let iconsetPath = CommandLine.arguments[1]
let previewPath = CommandLine.arguments[2]

func drawTurbine(ctx: CGContext, center: CGPoint, radius: CGFloat) {
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Subtle dark recessed ring behind turbine
    ctx.saveGState()
    ctx.setFillColor(CGColor(red: 0.04, green: 0.06, blue: 0.11, alpha: 0.65))
    ctx.addEllipse(in: CGRect(x: center.x - radius * 1.04, y: center.y - radius * 1.04, width: radius * 2.08, height: radius * 2.08))
    ctx.fillPath()
    ctx.restoreGState()

    // 6 crisp bright-white curved turbine blades
    let bladeCount = 6
    for i in 0..<bladeCount {
        let angle = CGFloat(i) * (2.0 * .pi / CGFloat(bladeCount))
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        let blade = CGMutablePath()
        let innerR = radius * 0.24
        let outerR = radius * 0.90
        blade.move(to: CGPoint(x: innerR, y: -radius * 0.06))
        blade.addCurve(
            to: CGPoint(x: outerR * 0.72, y: outerR * 0.62),
            control1: CGPoint(x: radius * 0.42, y: radius * 0.08),
            control2: CGPoint(x: radius * 0.72, y: radius * 0.34)
        )
        blade.addArc(
            center: .zero,
            radius: outerR,
            startAngle: atan2(outerR * 0.62, outerR * 0.72),
            endAngle: atan2(outerR * 0.62, outerR * 0.72) + 0.46,
            clockwise: false
        )
        blade.addCurve(
            to: CGPoint(x: innerR * cos(0.75), y: innerR * sin(0.75)),
            control1: CGPoint(x: radius * 0.38, y: radius * 0.76),
            control2: CGPoint(x: radius * 0.14, y: radius * 0.46)
        )
        blade.closeSubpath()

        ctx.addPath(blade)
        let bColors = [
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98),
            CGColor(red: 0.80, green: 0.90, blue: 1.0, alpha: 0.90)
        ] as CFArray
        ctx.saveGState()
        ctx.clip()
        if let grad = CGGradient(colorsSpace: colorSpace, colors: bColors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: innerR, y: 0),
                end: CGPoint(x: outerR * 0.7, y: outerR * 0.8),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }

    // Metallic center hub ring + glowing dot
    let hubR = radius * 0.25
    ctx.saveGState()
    ctx.setFillColor(CGColor(red: 0.10, green: 0.15, blue: 0.24, alpha: 1.0))
    ctx.addEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.92))
    ctx.setLineWidth(max(1, radius * 0.08))
    ctx.addEllipse(in: CGRect(x: center.x - hubR * 0.88, y: center.y - hubR * 0.88, width: hubR * 1.76, height: hubR * 1.76))
    ctx.strokePath()

    let dotR = radius * 0.09
    ctx.setFillColor(CGColor(red: 0.22, green: 0.74, blue: 0.98, alpha: 1.0))
    ctx.addEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
    ctx.fillPath()
    ctx.restoreGState()
}

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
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
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let inset = s * 0.075
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Soft outer glow/shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.11, blue: 0.17, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Background slate-midnight gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.13, green: 0.18, blue: 0.27, alpha: 1.0),
        CGColor(red: 0.04, green: 0.06, blue: 0.10, alpha: 1.0)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: s/2, y: rect.maxY), end: CGPoint(x: s/2, y: rect.minY), options: [])
    }

    // Subtle radial top sheen
    let sheenColors = [
        CGColor(red: 0.22, green: 0.54, blue: 0.98, alpha: 0.22),
        CGColor(red: 0.22, green: 0.54, blue: 0.98, alpha: 0.0)
    ] as CFArray
    if let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0, 1]) {
        ctx.drawRadialGradient(
            sheenGrad,
            startCenter: CGPoint(x: s * 0.5, y: s * 0.72),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: s * 0.72),
            endRadius: s * 0.55,
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle specular rim
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18))
    ctx.setLineWidth(max(1, s * 0.014))
    ctx.strokePath()
    ctx.restoreGState()

    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let gaugeR = s * 0.345
    let trackW = max(1.5, s * 0.055)

    // Gauge track
    ctx.saveGState()
    ctx.setLineWidth(trackW)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.13))
    ctx.addArc(center: center, radius: gaugeR, startAngle: .pi * 1.25, endAngle: -.pi * 0.25, clockwise: true)
    ctx.strokePath()
    ctx.restoreGState()

    // Luminous sky-blue to electric-blue progress arc (clipped stroke gradient)
    ctx.saveGState()
    let arcPath = CGMutablePath()
    arcPath.addArc(center: center, radius: gaugeR, startAngle: .pi * 1.25, endAngle: .pi * 0.14, clockwise: true)
    let stroked = arcPath.copy(strokingWithWidth: trackW, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.addPath(stroked)
    ctx.clip()
    let arcColors = [
        CGColor(red: 0.22, green: 0.74, blue: 0.98, alpha: 1.0),
        CGColor(red: 0.15, green: 0.39, blue: 0.96, alpha: 1.0)
    ] as CFArray
    if let arcGrad = CGGradient(colorsSpace: colorSpace, colors: arcColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            arcGrad,
            start: CGPoint(x: center.x - gaugeR, y: center.y),
            end: CGPoint(x: center.x + gaugeR, y: center.y + gaugeR * 0.5),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // Pure vector bright-white 6-blade turbine
    drawTurbine(ctx: ctx, center: center, radius: s * 0.235)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (sz, name) in specs {
    if let data = renderIcon(size: sz) {
        let url = URL(fileURLWithPath: iconsetPath).appendingPathComponent(name)
        try? data.write(to: url)
        if name == "icon_256x256.png" {
            try? data.write(to: URL(fileURLWithPath: previewPath))
        }
    }
}
EOF

iconutil -c icns "$ICONSET" -o "$OUT_DIR/AppIcon.icns"
echo "Generated $OUT_DIR/AppIcon.icns and $OUT_DIR/icon-preview.png"
