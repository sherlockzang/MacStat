import AppKit
import QuartzCore

@MainActor
public enum NativeUI {
    static func makeCardBox() -> GroupSurface { GroupSurface() }
    static func makeBannerBox(tint: NSColor) -> GroupSurface {
        GroupSurface(tint: tint, vertical: 9)
    }

    public static func makeSectionTitle(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 13, weight: .semibold)
        lbl.textColor = .secondaryLabelColor
        lbl.translatesAutoresizingMaskIntoConstraints = false
        return lbl
    }

    public static func makeCardHeader(icon: String, title: String) -> NSStackView {
        let iv = NSImageView()
        iv.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        let tones: [String: NSColor] = ["cpu": .systemBlue, "rectangle.3.group": .systemTeal,
            "memorychip": .systemIndigo, "battery.100": .systemGreen, "fan.fill": .systemCyan, "network": .systemBlue]
        iv.contentTintColor = tones[icon] ?? .secondaryLabelColor

        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 13, weight: .semibold)
        lbl.textColor = .labelColor
        lbl.lineBreakMode = .byTruncatingTail

        let row = NSStackView(views: [iv, lbl])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    public static func makeSmallActionButton(title: String, target: AnyObject?, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: target, action: action)
        btn.controlSize = .small
        btn.bezelStyle = .push
        if #available(macOS 26.0, *) {
            btn.borderShape = .capsule
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }

    public static func makeLinearProgress() -> NSProgressIndicator {
        let p = NSProgressIndicator()
        p.isIndeterminate = false
        p.style = .bar
        p.minValue = 0
        p.maxValue = 100
        p.controlSize = .small
        p.translatesAutoresizingMaskIntoConstraints = false
        return p
    }

    public static func applyCapsuleShape(_ control: NSControl) {
        if #available(macOS 26.0, *) {
            if let seg = control as? NSSegmentedControl {
                seg.borderShape = .capsule
            } else if let btn = control as? NSButton {
                btn.borderShape = .capsule
            }
        }
    }

    public static func tempStatusColor(_ celsius: Double?) -> NSColor {
        guard let c = celsius else { return .secondaryLabelColor }
        if c >= 82 { return .systemRed }
        if c >= 68 { return .systemOrange }
        return .labelColor
    }

    public static func tempStatusTag(_ celsius: Double?) -> String? {
        guard let c = celsius else { return nil }
        if c >= 85 { return "高温" }
        if c >= 75 { return "偏热" }
        return nil
    }
}

public final class VectorFanView: NSView {
    private let rotorLayer = CAShapeLayer()
    private let housingLayer = CAShapeLayer()
    private var isSpinning = false
    private var currentDuration: CFTimeInterval = 0

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(housingLayer)
        rotorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(rotorLayer)
        updateColors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.addSublayer(housingLayer)
        rotorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(rotorLayer)
        updateColors()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        housingLayer.fillColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.35).cgColor
        housingLayer.strokeColor = NSColor.separatorColor.cgColor
        housingLayer.lineWidth = 0.75
        rotorLayer.fillColor = (isSpinning ? NSColor.controlAccentColor : NSColor.secondaryLabelColor).cgColor
    }

    public override func layout() {
        super.layout()
        guard bounds.width > 4, bounds.height > 4 else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = min(bounds.width, bounds.height) * 0.48
        housingLayer.frame = bounds
        housingLayer.path = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
        rotorLayer.frame = bounds
        rotorLayer.position = c
        rotorLayer.path = makeTurbinePath(center: c, radius: r * 0.80)
    }

    private func makeTurbinePath(center: CGPoint, radius: CGFloat) -> CGPath {
        let combined = CGMutablePath()
        for i in 0..<6 {
            let transform = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: CGFloat(i) * (2.0 * .pi / 6.0))
            let b = CGMutablePath()
            b.move(to: CGPoint(x: radius * 0.24, y: -radius * 0.05))
            b.addCurve(
                to: CGPoint(x: radius * 0.68, y: radius * 0.60),
                control1: CGPoint(x: radius * 0.44, y: radius * 0.12),
                control2: CGPoint(x: radius * 0.72, y: radius * 0.35)
            )
            b.addArc(
                center: .zero,
                radius: radius * 0.92,
                startAngle: atan2(0.60, 0.68),
                endAngle: atan2(0.60, 0.68) + 0.48,
                clockwise: false
            )
            b.addCurve(
                to: CGPoint(x: radius * 0.18, y: radius * 0.18),
                control1: CGPoint(x: radius * 0.36, y: radius * 0.78),
                control2: CGPoint(x: radius * 0.14, y: radius * 0.45)
            )
            b.closeSubpath()
            combined.addPath(b, transform: transform)
        }
        let hubR = radius * 0.22
        combined.addEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))
        return combined
    }

    public func setRPM(_ rpm: Double) {
        if rpm > 50 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let dur = max(0.32, min(1.8, 3000.0 / max(1200.0, rpm)))
            if !isSpinning || abs(dur - currentDuration) > 0.25 {
                isSpinning = true
                currentDuration = dur
                let anim = CABasicAnimation(keyPath: "transform.rotation.z")
                anim.fromValue = 0
                anim.toValue = -Double.pi * 2
                anim.duration = dur
                anim.repeatCount = .infinity
                rotorLayer.add(anim, forKey: "spin")
            }
        } else if isSpinning {
            isSpinning = false
            currentDuration = 0
            rotorLayer.removeAnimation(forKey: "spin")
        }
        updateColors()
        setAccessibilityLabel("风扇状态")
        setAccessibilityValue(String(format: "%.0f RPM", rpm))
    }
}
