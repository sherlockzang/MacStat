import AppKit

enum PanelStyle: Int, CaseIterable {
    case clear, balanced, dark
    static let changed = Notification.Name("MacStatPanelStyleChanged")
    static var current: PanelStyle {
        get { PanelStyle(rawValue: UserDefaults.standard.object(forKey:"macstat.panelStyle") as? Int ?? 1) ?? .balanced }
        set {
            UserDefaults.standard.set(newValue.rawValue,forKey:"macstat.panelStyle")
            NotificationCenter.default.post(name:changed,object:nil)
        }
    }
    var title: String { ["通透玻璃","均衡玻璃","深色毛玻璃"][rawValue] }
    var detail: String {
        ["保留更多桌面色彩，跟随系统深浅外观。",
         "减弱亮色壁纸的干扰，跟随系统深浅外观。默认选项。",
         "固定使用深色面板，进一步弱化背景。"][rawValue]
    }
}

class InkView: NSView {
    override var allowsVibrancy: Bool { false }
}
final class PanelBackground: InkView {
    override init(frame:NSRect) {
        super.init(frame:frame)
        NotificationCenter.default.addObserver(self,selector:#selector(update),name:PanelStyle.changed,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(update),name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        update()
    }
    required init?(coder:NSCoder) { nil }
    @objc private func update() {
        appearance = PanelStyle.current == .dark ? NSAppearance(named:.darkAqua) : nil
        needsDisplay = true
        for v in subviews { v.needsDisplay = true }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ rect:NSRect) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let workspace = NSWorkspace.shared
        let opaque = workspace.accessibilityDisplayShouldReduceTransparency || workspace.accessibilityDisplayShouldIncreaseContrast
        let alpha: CGFloat = opaque ? 1 : [0.14,0.56,0.86][PanelStyle.current.rawValue]
        NSColor(srgbRed:dark ? 0.055 : 0.97,green:dark ? 0.07 : 0.98,blue:dark ? 0.10 : 1,alpha:alpha).setFill()
        rect.fill()
    }
}
final class StylePicker: NSStackView {
    private var choices = [NSButton]()
    override init(frame:NSRect) {
        super.init(frame:frame)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        edgeInsets = NSEdgeInsets(top:24,left:24,bottom:20,right:24)
        addArrangedSubview(NativeUI.makeSectionTitle("菜单栏面板外观"))
        for option in PanelStyle.allCases {
            let b = NSButton(radioButtonWithTitle:option.title,target:self,action:#selector(selectStyle(_:)))
            b.tag = option.rawValue
            b.state = option == PanelStyle.current ? .on : .off
            choices.append(b)
            addArrangedSubview(b)
            setCustomSpacing(4,after:b)
            let label = NSTextField(labelWithString:"      "+option.detail)
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize:12)
            addArrangedSubview(label)
            setCustomSpacing(20,after:label)
        }
        let info = NSTextField(labelWithString:"开启系统的“降低透明度”或“增强对比度”时，面板使用实色背景。")
        info.font = .systemFont(ofSize:12)
        addArrangedSubview(info)
        addArrangedSubview(NSView())
    }
    required init?(coder:NSCoder) { nil }
    @objc private func selectStyle(_ button:NSButton) {
        PanelStyle.current = PanelStyle(rawValue:button.tag) ?? .balanced
        for b in choices { b.state = b === button ? .on : .off }
    }
}
