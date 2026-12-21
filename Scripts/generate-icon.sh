#!/usr/bin/env bash
set -euo pipefail

# Generates Resources/AppIcon.icns: a light Liquid Glass tile with a blue→cyan heartbeat line,
# matching the waveform symbol in the menu bar panel's header.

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

let canvas: CGFloat = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
// macOS icon grid: an 824 pt tile centred on the 1024 canvas leaves room for the drop shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
}

/// Continuous-corner tile (superellipse), the shape of macOS app icons.
func squircle(_ r: CGRect) -> CGPath {
    let path = CGMutablePath()
    let exponent: CGFloat = 5
    let steps = 720
    let a = r.width / 2, b = r.height / 2
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let point = CGPoint(x: r.midX + a * copysign(pow(abs(c), 2 / exponent), c),
                            y: r.midY + b * copysign(pow(abs(s), 2 / exponent), s))
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
}

func drawIcon(in ctx: CGContext) {
    let shape = squircle(tile)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.28))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Background: white to a cool light grey.
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xE6EDF7)]),
                           start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])

    // Faint monitor grid.
    ctx.setStrokeColor(rgb(0x2F6BFF, 0.07))
    ctx.setLineWidth(6)
    for y in stride(from: 300.0, through: 724.0, by: 106.0) {
        ctx.move(to: CGPoint(x: 160, y: y))
        ctx.addLine(to: CGPoint(x: 864, y: y))
    }
    ctx.strokePath()

    // Heartbeat line.
    let pulse = CGMutablePath()
    pulse.move(to: CGPoint(x: 196, y: 500))
    pulse.addLine(to: CGPoint(x: 352, y: 500))
    pulse.addLine(to: CGPoint(x: 404, y: 566))
    pulse.addLine(to: CGPoint(x: 470, y: 300))
    pulse.addLine(to: CGPoint(x: 552, y: 760))
    pulse.addLine(to: CGPoint(x: 618, y: 430))
    pulse.addLine(to: CGPoint(x: 664, y: 500))
    pulse.addLine(to: CGPoint(x: 790, y: 500))
    let lineWidth: CGFloat = 62

    // Soft blue glow behind the line.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 38, color: rgb(0x2E8BFF, 0.45))
    ctx.addPath(pulse)
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(rgb(0x18C8F0))
    ctx.strokePath()
    ctx.restoreGState()

    // The line itself, filled with a blue→cyan gradient.
    ctx.saveGState()
    ctx.addPath(pulse)
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x2E6BFF), rgb(0x18C8F0)]),
                           start: CGPoint(x: 196, y: 0), end: CGPoint(x: 800, y: 0),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // "Live" dot at the end of the line.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 30, color: rgb(0x18C8F0, 0.8))
    ctx.setFillColor(rgb(0x18C8F0))
    ctx.fillEllipse(in: CGRect(x: 790, y: 466, width: 68, height: 68))
    ctx.restoreGState()
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillEllipse(in: CGRect(x: 808, y: 484, width: 32, height: 32))

    // Glass sheen from the top edge.
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0)]),
                           start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.maxY - 260), options: [])
    ctx.restoreGState()

    // Hairline rim, brighter at the top like Liquid Glass edges.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.setLineWidth(5)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.55), rgb(0xFFFFFF, 0.08)]),
                           start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])
    ctx.restoreGState()
}

func bitmapContext(_ size: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    return ctx
}

// Draw once at full size, then downsample for every slot so small sizes stay crisp and consistent.
let master: CGImage = {
    let ctx = bitmapContext(Int(canvas))
    drawIcon(in: ctx)
    return ctx.makeImage()!
}()

func renderIcon(size: Int) -> Data? {
    let ctx = bitmapContext(size)
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: size, height: size))
    guard let image = ctx.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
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
