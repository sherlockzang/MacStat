import AppKit
import ServiceManagement
import MacStatCore

public enum PopoverTab: Int {
    case status = 0
    case cooling = 1
    case diagnostics = 2
    case tools = 3
    case sensors = 4
}

public final class PopoverViewController: NSViewController {
    private let keyboard = PanelButton()
    private let display = PanelButton()
    private var pages = [PageButton]()
    let sensorsVC = SensorsViewController()
    private let contentContainer = NSView()
    private let footerLabel = NSTextField(labelWithString: "运行 --")
    private let settingsButton = PanelButton()
    private let moreButton = PanelButton()

    public let overviewVC = OverviewViewController()
    public let fanVC = FanControlViewController()
    public private(set) var diagVC = DiagnosticsViewController()
    public let toolsVC = ToolsViewController()

    public private(set) var currentTab: PopoverTab = .status
    public var onTabChanged: ((PopoverTab) -> Void)?
    public var onRefreshRequested: (() -> Void)?
    public var onOpenSettings: ((Int) -> Void)?
    public var onOpenSnapshot: (() -> Void)?

    // Retain models, callbacks and any interactive state without keeping idle layers alive.
    func compactForIdle() -> PopoverViewController {
        guard !overviewVC.hasDetailState, !fanVC.hasFilterState, !toolsVC.hasOpenPicker else { return self }
        let replacement = PopoverViewController()
        replacement.currentTab = currentTab
        replacement.onTabChanged = onTabChanged
        replacement.onRefreshRequested = onRefreshRequested
        replacement.onOpenSettings = onOpenSettings
        replacement.onOpenSnapshot = onOpenSnapshot
        replacement.sensorsVC.continueSession(from:sensorsVC)
        // Keep the selected timeline point and any chart being exported.
        if diagVC.isViewLoaded {
            diagVC.view.removeFromSuperview()
            diagVC.removeFromParent()
            replacement.diagVC = diagVC
        }
        return replacement
    }

    public override func loadView() {
        let root = PanelBackground(frame: NSRect(origin: .zero, size: NativeUI.panelSize))
        view = root
        preferredContentSize = NativeUI.panelSize
        // Establish the backing layer before the first switch, keeping chrome outside it.
        contentContainer.wantsLayer = true
        let logo = NativeUI.symbol("waveform.path.ecg", label: "MacStat", tint: .controlAccentColor, size: 17)
        let name = NSTextField(labelWithString: "MacStat")
        name.font = .systemFont(ofSize: 16, weight: .semibold)
        for (button, id) in [(keyboard, QuickToggleID.cleanKeyboard), (display, .cleanScreen)] {
            button.setAccessibilityLabel(id.title)
            button.title = id.title
            button.image = NSImage(systemSymbolName: id.symbolName, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.bezelStyle = .push
            button.controlSize = .regular
            button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            button.target = self
            button.action = #selector(clean(_:))
            NativeUI.applyCapsuleShape(button)
        }
        keyboard.toolTip = "清洁键盘 · 暂停键盘输入，擦拭后用鼠标点“解锁键盘”"
        display.toolTip = "清洁屏幕 · 让屏幕变黑，连按三次 Esc 退出"
        for (button, icon, label, action) in [
            (settingsButton, "gearshape", "设置", #selector(openSettingsClicked)),
            (moreButton, "ellipsis.circle", "更多", #selector(showMoreMenu))
        ] {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.toolTip = label
            button.target = self
            button.action = action
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        keyboard.isBordered = false
        display.isBordered = false
        let utilities = NSStackView(views:[settingsButton,moreButton])
        utilities.spacing = 3
        utilities.alignment = .centerY
        let toolbar = NSStackView(views: [logo, name, NSView(), NativeUI.glass(keyboard,height:34,width:34),
            NativeUI.glass(display,height:34,width:34),NativeUI.glass(utilities,height:34,width:68,padding:3)])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 7
        let options: [(PopoverTab,String,String)] = [(.status,"状态","gauge.medium"),(.sensors,"传感器","waveform.path.ecg"),(.cooling,"散热","fan"),(.diagnostics,"诊断","stethoscope"),(.tools,"工具","square.grid.2x2")]
        pages = options.map { tab,title,icon in
            let b = PageButton()
            b.setAccessibilityLabel(title)
            b.title = title
            b.font = .systemFont(ofSize:12,weight:.semibold)
            b.image = NSImage(systemSymbolName:icon,accessibilityDescription:nil)
            b.imagePosition = .imageLeading
            b.isBordered = false
            b.tag = tab.rawValue
            b.target = self
            b.action = #selector(tabChanged(_:))
            return b
        }
        let rail = NSStackView(views:pages)
        rail.alignment = .centerY
        for page in pages { page.heightAnchor.constraint(equalToConstant:32).isActive = true }
        rail.distribution = .fillEqually
        rail.spacing = 1
        let tabSegment = NativeUI.glass(rail,height:38,padding:3)
        footerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = .labelColor
        footerLabel.lineBreakMode = .byTruncatingTail
        let divider = NSBox()
        divider.boxType = .separator
        for v in [toolbar, tabSegment, contentContainer, divider, footerLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: 11),
            tabSegment.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 9),
            tabSegment.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            tabSegment.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            contentContainer.topAnchor.constraint(equalTo: tabSegment.bottomAnchor, constant: 4),
            contentContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: divider.topAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -34),
            footerLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            footerLabel.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -17)
        ])

        addChild(overviewVC)
        addChild(fanVC)
        addChild(diagVC)
        addChild(toolsVC)
        addChild(sensorsVC)

        overviewVC.onOpenFanTab = { [weak self] in self?.selectTab(.cooling) }
        overviewVC.onRequestRefresh = { [weak self] in self?.onRefreshRequested?() }
        overviewVC.onToggleStateChanged = { [weak self] in self?.toolsVC.refreshStates() }
        overviewVC.onOpenQuickActionsSettings = { [weak self] in self?.onOpenSettings?(1) }
        toolsVC.onToggleStateChanged = { [weak self] in self?.refreshAllToggleStates() }
        diagVC.onExportSnapshot = { [weak self] in self?.onOpenSnapshot?() }

        selectTab(currentTab)
    }

    public func selectTab(_ tab: PopoverTab) {
        if currentTab == tab && !contentContainer.subviews.isEmpty { return }
        let animate = !contentContainer.subviews.isEmpty && view.window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if currentTab == .tools { toolsVC.finishEditing() }
        currentTab = tab
        for page in pages { page.selected = page.tag == tab.rawValue }

        let target: NSView
        switch tab {
        case .status:
            target = overviewVC.view
            overviewVC.rebuildQuickActions()
        case .cooling:
            target = fanVC.view
        case .diagnostics:
            target = diagVC.view
            diagVC.refresh()
        case .sensors:
            target = sensorsVC.view
        case .tools:
            target = toolsVC.view
            toolsVC.refreshStates()
        }
        // Keep each lazy page attached so returning to it preserves the layout and scroll position.
        if target.superview == nil {
            target.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(target)
            NSLayoutConstraint.activate([
                target.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                target.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                target.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                target.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
            ])
        }
        // Keep the popover anchored. Only the page's own scroll view changes extent.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            if animate, let layer = contentContainer.layer {
                // One transition per layer. Repeated clicks replace the in-flight fade.
                let fade = CATransition()
                fade.type = .fade
                fade.duration = layer.animation(forKey: "transition") == nil ? 0.16 : 0.10
                fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
                layer.add(fade, forKey: "transition")
            } else {
                contentContainer.layer?.removeAnimation(forKey: "transition")
            }
            for sub in contentContainer.subviews { sub.isHidden = sub !== target }
            view.layoutSubtreeIfNeeded()
        }
        onTabChanged?(tab)
    }

    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    public func updateFooter(uptime: TimeInterval, updatedAt: Date, selfFootprintMB: Double) {
        let tf = clockFormatter
        let up = MacStatFormat.uptime(seconds: uptime)
        let interval = Int(AppPreferences.shared.refreshInterval)
        let memory = selfFootprintMB > 0 ? String(format:"%.0f MB", selfFootprintMB) : "—"
        footerLabel.stringValue = "已运行 " + up + "   ·   " + tf.string(from:updatedAt) + " 更新   ·   MacStat " + memory
        footerLabel.toolTip = String(format:"每 %d 秒更新 · MacStat %.0f MB", interval, selfFootprintMB)
    }

    @objc private func clean(_ button: NSButton) {
        guard let key = button.identifier?.rawValue, let id = QuickToggleID(rawValue: key) else { return }
        ToggleManager.shared.perform(id) { [weak self] in self?.refreshAllToggleStates() }
    }

    public func refreshAllToggleStates() {
        keyboard.title = ToggleManager.shared.isCleanKeyboardActive ? "解锁键盘" : "清洁键盘"
        display.title = ToggleManager.shared.isCleanScreenActive ? "退出清洁" : "清洁屏幕"
        keyboard.imagePosition = .imageOnly
        display.imagePosition = .imageOnly
        keyboard.selected = ToggleManager.shared.isCleanKeyboardActive
        display.selected = ToggleManager.shared.isCleanScreenActive
        for b in [keyboard,display] { b.setAccessibilityLabel(b.title) }
        keyboard.toolTip = keyboard.selected ? "解锁键盘" : "清洁键盘 · 暂停键盘输入"
        display.toolTip = display.selected ? "退出清洁" : "清洁屏幕 · 连按三次 Esc 退出"
        if overviewVC.isViewLoaded { overviewVC.refreshPinnedStates() }
        if currentTab == .tools { toolsVC.refreshStates() }
    }

    @objc private func tabChanged(_ sender:NSButton) {
        selectTab(PopoverTab(rawValue: sender.tag) ?? .status)
    }

    @objc private func openSettingsClicked() {
        onOpenSettings?(0)
    }

    @objc private func showMoreMenu() {
        let menu = NSMenu()

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsClicked), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        Updates.shared.addItems(to:menu)

        let snapItem = NSMenuItem(title: "导出问题快照…", action: #selector(openSnapshotClicked), keyEquivalent: "")
        snapItem.target = self
        menu.addItem(snapItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "开机自启", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        let restoreItem = NSMenuItem(title: "退出时恢复自动风扇", action: #selector(toggleRestoreAuto), keyEquivalent: "")
        restoreItem.target = self
        restoreItem.state = FanController.shared.restoreAutoOnQuit ? .on : .off
        menu.addItem(restoreItem)

        menu.addItem(.separator())

        if HelperClient.shared.isDaemonInstalled {
            let uninstallItem = NSMenuItem(title: "卸载免密风扇服务", action: #selector(uninstallHelper), keyEquivalent: "")
            uninstallItem.target = self
            menu.addItem(uninstallItem)
        } else {
            let installItem = NSMenuItem(title: "安装免密风扇服务 (0 MB 常驻)", action: #selector(installHelper), keyEquivalent: "")
            installItem.target = self
            menu.addItem(installItem)
        }

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 MacStat", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.height), in: moreButton)
    }

    @objc private func openSnapshotClicked() { onOpenSnapshot?() }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showAlert("开机自启设置失败", error.localizedDescription)
        }
    }

    @objc private func toggleRestoreAuto() {
        FanController.shared.restoreAutoOnQuit.toggle()
    }

    @objc private func installHelper() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try HelperClient.shared.installPrivilegedHelper()
            } catch {
                DispatchQueue.main.async {
                    if !error.localizedDescription.contains("-128") {
                        self.showAlert("安装失败", error.localizedDescription)
                    }
                }
            }
        }
    }

    @objc private func uninstallHelper() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try HelperClient.shared.uninstallPrivilegedHelper()
            } catch {
                DispatchQueue.main.async {
                    if !error.localizedDescription.contains("-128") {
                        self.showAlert("卸载失败", error.localizedDescription)
                    }
                }
            }
        }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    private func showAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
