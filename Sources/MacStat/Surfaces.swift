import AppKit
import MacStatCore

// Use a native NSBox purely as the background sibling behind `body` so AppKit
// draws the authentic macOS grouped card surface while `body` propagates its
// intrinsic Auto Layout height cleanly inside NSScrollView.
final class GroupSurface: NSView {
    let body = NSView()
    private let bgBox = NSBox()
    private let tint: NSColor?

    init(tint: NSColor? = nil, side: CGFloat = 14, vertical: CGFloat = 11) {
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        bgBox.titlePosition = .noTitle
        bgBox.contentViewMargins = .zero
        bgBox.translatesAutoresizingMaskIntoConstraints = false
        bgBox.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bgBox.setContentHuggingPriority(.defaultLow, for: .vertical)
        bgBox.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bgBox.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        addSubview(bgBox)

        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)

        NSLayoutConstraint.activate([
            bgBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            bgBox.topAnchor.constraint(equalTo: topAnchor),
            bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            body.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical)
        ])

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        updateSurfaceStyle()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func accessibilityChanged() {
        updateSurfaceStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurfaceStyle()
    }

    private func updateSurfaceStyle() {
        if let tint {
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            bgBox.boxType = .custom
            bgBox.cornerRadius = 12
            bgBox.fillColor = tint.withAlphaComponent(0.14)
            bgBox.borderColor = highContrast ? tint : tint.withAlphaComponent(0.32)
            bgBox.borderWidth = highContrast ? 1.0 : 0.75
        } else {
            bgBox.boxType = .primary
        }
    }
}

final class TopDocument: NSView { override var isFlipped: Bool { true } }
final class TopClip: NSClipView { override var isFlipped: Bool { true } }

extension NativeUI {
    /// 680 pt lets the status page's default layout (two quick-action rows, no alert banner) fit
    /// without a 10 pt scroll range; longer content (more pinned actions, an alert) still scrolls.
    static var panelSize: NSSize {
        NSSize(width: 464, height: min(680, (NSScreen.main?.visibleFrame.height ?? 800) - 40))
    }

    static func scrolling(_ stack: NSStackView, inset: CGFloat = 16, gap: CGFloat = 10, bottom: CGFloat = 16) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: panelSize))
        scroll.contentView = TopClip()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        let doc = TopDocument()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = gap
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -inset),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -bottom)
        ])
        return scroll
    }

    static func symbol(_ name: String, label: String, tint: NSColor, size: CGFloat = 14) -> NSImageView {
        let v = NSImageView()
        v.image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        v.contentTintColor = tint
        return v
    }

    static func tint(_ id: QuickToggleID) -> NSColor {
        switch id {
        case .lowPower: return .systemGreen
        case .keepAwake, .clamshell: return .systemOrange
        case .darkMode, .screenSaver, .hideNotch: return .systemIndigo
        case .cleanScreen, .cleanKeyboard: return .systemTeal
        case .emptyTrash: return .systemRed
        default: return .systemBlue
        }
    }
}

extension NativeUI {
    static func fanExplanation(_ basis: FanPercentBasis) -> String {
        switch basis {
        case .ofMax: return "用当前转速除以最高转速。风扇以最低转速运行时，百分比仍可能大于零。"
        case .adjustableRange: return "最低可调转速显示为 0%，最高转速显示为 100%。0% 不代表风扇停转。"
        }
    }

    static func fanCaption(_ basis: FanPercentBasis) -> String {
        basis == .ofMax ? "占最高转速的比例" : "在可调范围内的比例"
    }
}
