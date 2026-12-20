import AppKit

enum AppAppearance: Int, CaseIterable {
    case system = 0
    case light = 1
    case dark = 2

    static let changed = Notification.Name("MacStatAppearanceChanged")
    private static let key = "macstat.appearanceMode"

    static var current: AppAppearance {
        get {
            AppAppearance(rawValue: UserDefaults.standard.object(forKey: key) as? Int ?? 0) ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            MainActor.assumeIsolated {
                NSApp.appearance = newValue.nsAppearance
            }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var detail: String {
        switch self {
        case .system: return "自动跟随 macOS 深浅外观、液态玻璃、着色模式与无障碍设置。"
        case .light: return "始终使用系统标准浅色外观。"
        case .dark: return "始终使用系统标准深色外观。"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

final class PopoverRootView: NSView {
    var onKeyCommand: ((String, NSEvent.ModifierFlags) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.contains(.command), let chars = event.charactersIgnoringModifiers?.lowercased() {
            if onKeyCommand?(chars, flags) == true {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class StylePicker: NSStackView {
    private var choices = [NSButton]()

    override init(frame: NSRect) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

        let title = NativeUI.makeSectionTitle("界面外观")
        addArrangedSubview(title)

        let card = GroupSurface(side: 16, vertical: 14)
        let cardStack = NSStackView()
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 6
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        for (idx, option) in AppAppearance.allCases.enumerated() {
            if idx > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                cardStack.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
                cardStack.setCustomSpacing(10, after: sep)
            }
            let b = NSButton(radioButtonWithTitle: option.title, target: self, action: #selector(selectStyle(_:)))
            b.tag = option.rawValue
            b.state = option == AppAppearance.current ? .on : .off
            b.font = .systemFont(ofSize: 13, weight: .medium)
            choices.append(b)
            cardStack.addArrangedSubview(b)
            cardStack.setCustomSpacing(2, after: b)

            let label = NSTextField(wrappingLabelWithString: "      " + option.detail)
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 11.5)
            cardStack.addArrangedSubview(label)
            cardStack.setCustomSpacing(10, after: label)
        }

        card.body.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.body.topAnchor),
            cardStack.bottomAnchor.constraint(equalTo: card.body.bottomAnchor),
            cardStack.leadingAnchor.constraint(equalTo: card.body.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: card.body.trailingAnchor)
        ])

        addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true

        let info = NSTextField(wrappingLabelWithString: "液态玻璃、降低透明度、增强对比度及着色模式均由 macOS 自动接管，不额外覆盖面板背景色。")
        info.font = .systemFont(ofSize: 11.5)
        info.textColor = .secondaryLabelColor
        addArrangedSubview(info)
        info.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true

        addArrangedSubview(NSView())
    }

    required init?(coder: NSCoder) { nil }

    @objc private func selectStyle(_ button: NSButton) {
        AppAppearance.current = AppAppearance(rawValue: button.tag) ?? .system
        for b in choices { b.state = b === button ? .on : .off }
    }
}
