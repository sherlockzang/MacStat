import AppKit
import MacStatCore

public final class TimelineChartView: NSView {
    public var points: [TimelinePoint] = [] {
        didSet {
            if let idx = selectedIndex, idx >= points.count {
                selectedIndex = points.isEmpty ? nil : points.count - 1
            }
            needsDisplay = true
        }
    }

    public var showCPU = true { didSet { needsDisplay = true } }
    public var showGPU = true { didSet { needsDisplay = true } }
    public var showTemp = true { didSet { needsDisplay = true } }
    public var showFan = true { didSet { needsDisplay = true } }

    public private(set) var selectedIndex: Int? {
        didSet {
            needsDisplay = true
            onSelectIndex?(selectedIndex)
        }
    }

    public var onSelectIndex: ((Int?) -> Void)?

    public override var acceptsFirstResponder: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("系统关联趋势时间轴")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public func selectLatest() {
        selectedIndex = points.isEmpty ? nil : points.count - 1
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        select(at: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        select(at: event)
    }

    public override func keyDown(with event: NSEvent) {
        guard !points.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let cur = selectedIndex ?? (points.count - 1)
        if event.keyCode == 123 { // Left arrow
            selectedIndex = max(0, cur - 1)
        } else if event.keyCode == 124 { // Right arrow
            selectedIndex = min(points.count - 1, cur + 1)
        } else {
            super.keyDown(with: event)
        }
    }

    private func select(at event: NSEvent) {
        guard points.count >= 2 else {
            selectedIndex = points.isEmpty ? nil : 0
            return
        }
        let loc = convert(event.locationInWindow, from: nil)
        let frac = max(0, min(1, loc.x / max(1, bounds.width)))
        selectedIndex = Int((frac * CGFloat(points.count - 1)).rounded())
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let outer = bounds
        guard outer.width > 16, outer.height > 16 else { return }

        let rounded = CGPath(roundedRect: outer, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.clip()

        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.05).cgColor)
        ctx.fill(outer)

        // Horizontal grid lines at 25%, 50%, 75%
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(0.5)
        for frac in [0.25, 0.5, 0.75] {
            let y = outer.minY + outer.height * CGFloat(frac)
            ctx.move(to: CGPoint(x: outer.minX, y: y))
            ctx.addLine(to: CGPoint(x: outer.maxX, y: y))
        }
        ctx.strokePath()

        guard points.count >= 2 else {
            let msg = NSAttributedString(string: AppPreferences.shared.timelineHistoryEnabled ? "正在采集趋势数据…" : "打开上方开关，开始记录趋势", attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let sz = msg.size()
            msg.draw(at: NSPoint(x: (outer.width - sz.width) / 2, y: (outer.height - sz.height) / 2))
            ctx.restoreGState()
            return
        }

        let padY: CGFloat = 8
        let plotH = outer.height - padY * 2
        let stepX = outer.width / CGFloat(max(1, points.count - 1))

        // Highlight memory pressure bands
        for (i, pt) in points.enumerated() where pt.memoryPressure >= 2 {
            let x = outer.minX + CGFloat(i) * stepX
            ctx.setFillColor((pt.memoryPressure >= 4 ? NSColor.systemRed : NSColor.systemOrange).withAlphaComponent(0.18).cgColor)
            ctx.fill(CGRect(x: x - stepX * 0.5, y: outer.minY, width: max(2, stepX), height: outer.height))
        }

        func drawLine(_ color: NSColor, width: CGFloat = 1.5, dashed: Bool = false, value: (TimelinePoint) -> Double?) {
            let path = CGMutablePath()
            var started = false
            for (i, pt) in points.enumerated() {
                guard let v = value(pt) else { continue }
                let clamped = max(0, min(100, v)) / 100.0
                let x = outer.minX + CGFloat(i) * stepX
                let y = outer.minY + padY + CGFloat(clamped) * plotH
                if !started {
                    path.move(to: CGPoint(x: x, y: y))
                    started = true
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            guard started else { return }
            ctx.saveGState()
            if dashed { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.addPath(path)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.strokePath()
            ctx.restoreGState()
        }

        if showCPU { drawLine(.systemBlue, width: 1.6) { $0.cpuPercent } }
        if showGPU { drawLine(.systemTeal, width: 1.4) { $0.gpuPercent } }
        // Temperature scaled 20°C -> 0%, 100°C -> 100%
        if showTemp { drawLine(.systemOrange, width: 1.5) { $0.cpuTemp.map { ($0 - 20.0) / 80.0 * 100.0 } } }
        if showFan { drawLine(.secondaryLabelColor, width: 1.2, dashed: true) { $0.fanPercent } }

        // Selection cursor
        if let sel = selectedIndex, sel >= 0, sel < points.count {
            let x = outer.minX + CGFloat(sel) * stepX
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.65).cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: x, y: outer.minY))
            ctx.addLine(to: CGPoint(x: x, y: outer.maxY))
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    public func renderPNGData() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
