import AppKit
import UniformTypeIdentifiers

extension NativeUI {
    static func glass(_ content: NSView, height: CGFloat, width: CGFloat? = nil, padding: CGFloat = 0) -> NSView {
        let outer: NSView
        let host = InkView()
        if #available(macOS 26, *) {
            let effect = NSGlassEffectView()
            effect.cornerRadius = height / 2
            effect.contentView = host
            if #available(macOS 27, *) { effect.effectIsInteractive = true }
            outer = effect
        } else {
            outer = host
            host.wantsLayer = true
            host.layer?.cornerRadius = height / 2
            host.layer?.backgroundColor = NSColor.secondaryLabelColor.withAlphaComponent(0.13).cgColor
        }
        host.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        outer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            outer.heightAnchor.constraint(equalToConstant: height),
            content.topAnchor.constraint(equalTo: host.topAnchor, constant: padding),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -padding),
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: padding),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -padding)
        ])
        if let width { outer.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return outer
    }
}

extension NativeUI {
    static var selectedBlue: NSColor { NSColor(srgbRed:0.025, green:0.305, blue:0.765, alpha:1) }
}
class PanelButton: NSButton {
    override var allowsVibrancy: Bool { false }
    var selected = false {
        didSet {
            setAccessibilityValue(selected ? 1 : 0)
            needsDisplay = true
        }
    }
    override func draw(_ rect:NSRect) {
        let ink: NSColor = selected ? .white : .labelColor
        if selected || isHighlighted {
            (selected ? NativeUI.selectedBlue : NSColor.labelColor.withAlphaComponent(0.13)).setFill()
            NSBezierPath(roundedRect:bounds,xRadius:bounds.height/2,yRadius:bounds.height/2).fill()
        }
        let text = self is PageButton ? title : ""
        let attr:[NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:12,weight:.semibold),.foregroundColor:ink]
        let size = (text as NSString).size(withAttributes:attr)
        let gap:CGFloat = text.isEmpty ? 0 : 5
        let width:CGFloat = text.isEmpty ? 19 : 15
        let start = (bounds.width - width - gap - size.width)/2
        if let image {
            let symbol = image.withSymbolConfiguration(.init(paletteColors:[ink])) ?? image
            let scale = width/max(1,max(symbol.size.width,symbol.size.height))
            let w = symbol.size.width*scale, h = symbol.size.height*scale
            symbol.draw(in:NSRect(x:start+(width-w)/2,y:bounds.midY-h/2,width:w,height:h),from:.zero,operation:.sourceOver,fraction:isHighlighted ? 0.7 : 1,respectFlipped:true,hints:nil)
        }
        (text as NSString).draw(at:NSPoint(x:start+width+gap,y:bounds.midY-size.height/2),withAttributes:attr)
    }
}
final class PageButton: PanelButton {}
