import AppKit

public final class SparklineSeries {
    public let values: [Double]
    public let strokeColor: NSColor
    public let fillColor: NSColor

    public init(values: [Double], strokeColor: NSColor, fillColor: NSColor) {
        self.values = values
        self.strokeColor = strokeColor
        self.fillColor = fillColor
    }
}

public final class SparklineView: NSView {
    public var series: [SparklineSeries] = [] {
        didSet { needsDisplay = true }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setAccessibilityRole(.image)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let outer = self.bounds
        guard outer.width > 8, outer.height > 8 else { return }

        let wellPath = CGPath(roundedRect: outer, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.addPath(wellPath)
        ctx.clip()

        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.025).cgColor)
        ctx.fill(outer)

        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(0.65)
        ctx.setLineDash(phase: 0, lengths: [2,3])
        ctx.move(to: CGPoint(x: outer.minX, y: outer.midY))
        ctx.addLine(to: CGPoint(x: outer.maxX, y: outer.midY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        let plot = outer.insetBy(dx: 0, dy: 2)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for s in series where s.values.count >= 2 {
            let count = s.values.count
            let stepX = plot.width / CGFloat(max(1, count - 1))

            let linePath = CGMutablePath()
            let fillPath = CGMutablePath()

            for (i, raw) in s.values.enumerated() {
                let v = max(0, min(100, raw)) / 100.0
                let x = plot.minX + CGFloat(i) * stepX
                let y = plot.minY + CGFloat(v) * (plot.height - 2)
                if i == 0 {
                    linePath.move(to: CGPoint(x: x, y: y))
                    fillPath.move(to: CGPoint(x: x, y: outer.minY))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                } else {
                    linePath.addLine(to: CGPoint(x: x, y: y))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
            }

            let lastX = plot.minX + CGFloat(count - 1) * stepX
            fillPath.addLine(to: CGPoint(x: lastX, y: outer.minY))
            fillPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(fillPath)
            ctx.clip()
            let resolvedTop = s.fillColor.usingColorSpace(.deviceRGB) ?? s.fillColor
            let colors = [
                resolvedTop.cgColor,
                resolvedTop.withAlphaComponent(0.02).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: outer.midX, y: outer.maxY),
                    end: CGPoint(x: outer.midX, y: outer.minY),
                    options: []
                )
            }
            ctx.restoreGState()

            ctx.addPath(linePath)
            ctx.setStrokeColor(s.strokeColor.cgColor)
            ctx.setLineWidth(1.4)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }

        ctx.restoreGState()
    }
}
