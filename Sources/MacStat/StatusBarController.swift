import AppKit
import MacStatCore

@MainActor
public final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private var popover: NSPopover?
    private var idleRelease: Task<Void,Never>?
    private var lastDisplayKey: String?
    private var lastSummary = ""
    public private(set) var popoverVC = PopoverViewController()

    public var onPopoverVisibilityChanged: ((Bool) -> Void)?
    public var onQuickAutoFan: (() -> Void)?
    public var onOpenSettings: (() -> Void)?

    private var lastSample: MenuBarSample?
    private var lastAlert = false

    public override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.title = ""
            button.setAccessibilityLabel("MacStat 系统监控")
        }

        let initial = MenuBarSample(
            cpuTemp: nil, cpuPercent: nil, gpuPercent: nil, ramUsedPercent: nil,
            diskFreeGB: nil, netDownBps: nil, netUpBps: nil, fanRPM: 0,
            batteryPercent: nil, batteryCharging: false
        )
        updateDisplay(sample: initial, hasAlert: false)
    }

    public func updateDisplay(sample: MenuBarSample, hasAlert: Bool) {
        lastSample = sample
        lastAlert = hasAlert
        guard let button = statusItem.button else { return }

        let summary = accessibilitySummary(sample:sample,hasAlert:hasAlert)
        if summary != lastSummary {
            button.setAccessibilityValue(summary)
            lastSummary = summary
        }
        let (img, _) = Self.renderImage(sample:sample,prefs:AppPreferences.shared,hasAlert:hasAlert,cache:self)
        if button.image !== img { button.image = img }
    }

    public func refreshFromPreferences() {
        if let s = lastSample {
            updateDisplay(sample: s, hasAlert: lastAlert)
        }
    }

    private func accessibilitySummary(sample: MenuBarSample, hasAlert: Bool) -> String {
        var parts: [String] = []
        if hasAlert { parts.append("有活跃告警") }
        if let t = sample.cpuTemp { parts.append("CPU \(MacStatFormat.tempCompact(t))") }
        if let c = sample.cpuPercent { parts.append(String(format: "CPU 使用率 %.0f%%", c)) }
        if let f = sample.fanRPM, f.isFinite, f > 0 { parts.append(String(format: "风扇 %.0f RPM", f)) }
        return parts.joined(separator: "，")
    }

    /// Renders a crisp Retina template image honoring enabled modules, order, layout, and graceful width degradation.
    public static func renderImage(
        sample: MenuBarSample,
        prefs: AppPreferences,
        hasAlert: Bool, cache: StatusBarController? = nil
    ) -> (image: NSImage, width: CGFloat) {
        let showIconOnly = prefs.menuBarShowIconOnly
        let enabled = prefs.enabledMenuBarModules
        let spinning = sample.fanRPM.map { $0.isFinite && $0 > 0 } ?? false
        let ordered = prefs.menuBarOrder.filter { enabled.contains($0) && ($0 != .fan || spinning) }
        let layout = prefs.menuBarLayoutMode

        func cached(_ key:String) -> (NSImage,CGFloat)? {
            guard let cache else { return nil }
            if cache.lastDisplayKey == key, let image = cache.statusItem.button?.image {
                return (image,image.size.width)
            }
            cache.lastDisplayKey = key
            return nil
        }
        if showIconOnly || ordered.isEmpty {
            if let hit = cached(hasAlert ? "icon!" : "icon") { return hit }
            let w: CGFloat = hasAlert ? 30 : 22
            let size = NSSize(width: w, height: 22)
            let img = NSImage(size: size, flipped: false) { _ in
                guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
                drawMiniTurbine(ctx: ctx, center: CGPoint(x: 11, y: 11), radius: 7.4)
                if hasAlert {
                    drawAlertBadge(ctx: ctx, center: CGPoint(x: 24, y: 15))
                }
                return true
            }
            img.isTemplate = true
            return (img, w)
        }

        // Build formatted segment pairs (top/value, bottom/label)
        var segments: [(value: String, tag: String)] = ordered.map { mod in
            switch mod {
            case .temperature:
                return (MacStatFormat.tempCompact(sample.cpuTemp), "TEM")
            case .cpu:
                return (sample.cpuPercent.map { String(format: "%.0f%%", $0) } ?? "--%", "CPU")
            case .gpu:
                return (sample.gpuPercent.map { String(format: "%.0f%%", $0) } ?? "--%", "GPU")
            case .ram:
                return (sample.ramUsedPercent.map { String(format: "%.0f%%", $0) } ?? "--%", "RAM")
            case .disk:
                return (sample.diskFreeGB.map { String(format: "%.0fG", $0) } ?? "--G", "SSD")
            case .network:
                let down = sample.netDownBps.map(shortSpeed) ?? "0"
                let up = sample.netUpBps.map(shortSpeed) ?? "0"
                return (layout == .compact ? "↓\(down)" : "↓\(down)", "↑\(up)")
            case .fan:
                let rpm = sample.fanRPM ?? 0
                let val = rpm >= 1000 ? String(format: "%.1fk", rpm / 1000.0) : String(format: "%.0f", max(1,rpm))
                return (val, "RPM")
            case .battery:
                let txt = sample.batteryPercent.map { "\($0)%" } ?? "--%"
                return (txt, sample.batteryCharging ? "CHG" : "BAT")
            }
        }

        let key = layout.rawValue + (hasAlert ? "!" : ".") + segments.map { $0.value + ":" + $0.tag }.joined(separator:"|")
        if let hit = cached(key) { return hit }
        let maxWidth: CGFloat = 230
        let alertW: CGFloat = hasAlert ? 11 : 0

        let valAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: layout == .singleLine ? 11 : 9.5, weight: .semibold),
            .foregroundColor: NSColor.black
        ]
        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 6.5, weight: .bold),
            .foregroundColor: NSColor.black.withAlphaComponent(0.75),
            .kern: 0.4
        ]
        let compactAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.black
        ]

        // Graceful degradation if too wide
        var activeLayout = layout
        func measureWidth(for mode: MenuBarLayoutMode, segs: [(String, String)]) -> CGFloat {
            let spacing: CGFloat = mode == .compact ? 5 : 8
            let pad: CGFloat = 4
            var total: CGFloat = pad + alertW
            for (i, seg) in segs.enumerated() {
                let w: CGFloat
                switch mode {
                case .stacked:
                    w = max(NSAttributedString(string: seg.0, attributes: valAttrs).size().width,
                            NSAttributedString(string: seg.1, attributes: tagAttrs).size().width)
                case .singleLine:
                    w = NSAttributedString(string: "\(seg.1) \(seg.0)", attributes: valAttrs).size().width
                case .compact:
                    w = NSAttributedString(string: seg.0, attributes: compactAttrs).size().width
                }
                total += ceil(w) + (i < segs.count - 1 ? spacing : 0)
            }
            return total + pad
        }

        var width = measureWidth(for: activeLayout, segs: segments)
        if width > maxWidth && activeLayout == .singleLine {
            activeLayout = .stacked
            width = measureWidth(for: activeLayout, segs: segments)
        }
        if width > maxWidth && activeLayout == .stacked {
            activeLayout = .compact
            width = measureWidth(for: activeLayout, segs: segments)
        }
        while width > maxWidth && segments.count > 2 {
            segments.removeLast()
            width = measureWidth(for: activeLayout, segs: segments)
        }

        let size = NSSize(width: max(26, width), height: 22)
        let capturedSegs = segments
        let capturedLayout = activeLayout
        let capturedAlert = hasAlert

        let img = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var x: CGFloat = 4
            if capturedAlert {
                drawAlertBadge(ctx: ctx, center: CGPoint(x: x + 4, y: 11))
                x += alertW
            }
            let spacing: CGFloat = capturedLayout == .compact ? 5 : 8
            for seg in capturedSegs {
                switch capturedLayout {
                case .stacked:
                    let top = NSAttributedString(string: seg.value, attributes: valAttrs)
                    let bot = NSAttributedString(string: seg.tag, attributes: tagAttrs)
                    let topSz = top.size()
                    let botSz = bot.size()
                    let colW = ceil(max(topSz.width, botSz.width))
                    top.draw(at: NSPoint(x: x + (colW - topSz.width) / 2, y: 9.5))
                    bot.draw(at: NSPoint(x: x + (colW - botSz.width) / 2, y: 2.0))
                    x += colW + spacing
                case .singleLine:
                    let s = NSAttributedString(string: "\(seg.tag) \(seg.value)", attributes: valAttrs)
                    let sz = s.size()
                    s.draw(at: NSPoint(x: x, y: (22 - sz.height) / 2 + 0.5))
                    x += ceil(sz.width) + spacing
                case .compact:
                    let s = NSAttributedString(string: seg.value, attributes: compactAttrs)
                    let sz = s.size()
                    s.draw(at: NSPoint(x: x, y: (22 - sz.height) / 2 + 0.5))
                    x += ceil(sz.width) + spacing
                }
            }
            return true
        }
        img.isTemplate = true
        return (img, size.width)
    }

    private static func shortSpeed(_ bps: Double) -> String {
        if bps >= 1_000_000 { return String(format: "%.0fM", bps / 1_000_000) }
        if bps >= 1_000 { return String(format: "%.0fK", bps / 1_000) }
        return String(format: "%.0fB", max(0, bps))
    }

    private static func drawAlertBadge(ctx: CGContext, center: CGPoint) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.addEllipse(in: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
        ctx.fillPath()
        ctx.setBlendMode(.clear)
        ctx.fill(CGRect(x: center.x - 0.65, y: center.y - 0.5, width: 1.3, height: 3.1))
        ctx.addEllipse(in: CGRect(x: center.x - 0.7, y: center.y - 2.6, width: 1.4, height: 1.4))
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawMiniTurbine(ctx: CGContext, center: CGPoint, radius: CGFloat) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.cgColor)
        for i in 0..<6 {
            let a = CGFloat(i) * (2.0 * .pi / 6.0)
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: a)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: radius * 0.24, y: -radius * 0.05))
            p.addCurve(
                to: CGPoint(x: radius * 0.68, y: radius * 0.60),
                control1: CGPoint(x: radius * 0.45, y: radius * 0.12),
                control2: CGPoint(x: radius * 0.72, y: radius * 0.35)
            )
            p.addArc(
                center: .zero,
                radius: radius * 0.92,
                startAngle: atan2(0.60, 0.68),
                endAngle: atan2(0.60, 0.68) + 0.50,
                clockwise: false
            )
            p.addCurve(
                to: CGPoint(x: radius * 0.18, y: radius * 0.18),
                control1: CGPoint(x: radius * 0.36, y: radius * 0.78),
                control2: CGPoint(x: radius * 0.14, y: radius * 0.45)
            )
            p.closeSubpath()
            ctx.addPath(p)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.setBlendMode(.clear)
        ctx.addEllipse(in: CGRect(x: center.x - radius * 0.22, y: center.y - radius * 0.22, width: radius * 0.44, height: radius * 0.44))
        ctx.fillPath()
        ctx.restoreGState()
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(anchor: sender)
            return
        }
        togglePopover(anchor: sender)
    }

    // Keep user state and sampling independent of the popover's heavyweight window.
    func preparePanel() -> NSPopover {
        idleRelease?.cancel()
        idleRelease = nil
        if let popover { return popover }
        let panel = NSPopover()
        panel.behavior = .transient
        panel.animates = true
        panel.contentSize = NativeUI.panelSize
        panel.contentViewController = popoverVC
        panel.delegate = self
        popover = panel
        return panel
    }

    private func togglePopover(anchor: NSStatusBarButton) {
        let panel = preparePanel()
        if panel.isShown {
            panel.performClose(nil)
        } else {
            panel.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            popoverVC.view.window?.makeKey()
            onPopoverVisibilityChanged?(true)
        }
    }

    func dismissForCleaning() {
        if let popover, popover.isShown { popover.performClose(nil) }
    }

    public func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        onPopoverVisibilityChanged?(false)
        idleRelease?.cancel()
        idleRelease = Task { [weak self, weak closed] in
            do { try await Task.sleep(for:.seconds(30)) } catch { return }
            guard let self, let closed, self.popover === closed, !closed.isShown else { return }
            closed.delegate = nil
            closed.contentViewController = nil
            self.popover = nil
            self.popoverVC = self.popoverVC.compactForIdle()
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self] in
                guard let self, self.popover == nil else { return }
                _ = malloc_zone_pressure_relief(nil,0)
            }
            self.idleRelease = nil
        }
    }

    private func showContextMenu(anchor: NSStatusBarButton) {
        let menu = NSMenu()
        for id in [QuickToggleID.cleanKeyboard, .cleanScreen] {
            let active = ToggleManager.shared.isActive(id)
            let label = active ? (id == .cleanKeyboard ? "解锁键盘" : "退出屏幕清洁") : id.title
            let item = NSMenuItem(title: label, action: #selector(clean(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: id.symbolName, accessibilityDescription: nil)
            item.target = self
            item.representedObject = id.rawValue
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, sel) in [
            ("打开状态", #selector(openStatusTab)),
            ("打开传感器", #selector(openSensors)),
            ("打开散热", #selector(openFanTab)),
            ("打开诊断", #selector(openDiagTab)),
            ("打开工具", #selector(openToolsTab))
        ] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let autoFan = NSMenuItem(title: "恢复系统自动风扇", action: #selector(autoFanClicked), keyEquivalent: "")
        autoFan.target = self
        menu.addItem(autoFan)
        let settings = NSMenuItem(title: "设置…", action: #selector(settingsClicked), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        Updates.shared.addItems(to:menu)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 MacStat", action: #selector(quitClicked), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func clean(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let id = QuickToggleID(rawValue: raw) else { return }
        ToggleManager.shared.perform(id) { [weak self] in self?.popoverVC.refreshAllToggleStates() }
    }

    @objc private func openStatusTab() { openTab(.status) }
    @objc private func openSensors() { openTab(.sensors) }
    @objc private func openFanTab() { openTab(.cooling) }
    @objc private func openDiagTab() { openTab(.diagnostics) }
    @objc private func openToolsTab() { openTab(.tools) }

    private func openTab(_ tab: PopoverTab) {
        if let btn = statusItem.button, popover?.isShown != true { togglePopover(anchor: btn) }
        popoverVC.selectTab(tab)
    }

    @objc private func autoFanClicked() { onQuickAutoFan?() }
    @objc private func settingsClicked() { onOpenSettings?() }
    @objc private func quitClicked() { NSApp.terminate(nil) }
}
