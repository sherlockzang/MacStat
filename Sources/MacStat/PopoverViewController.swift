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
    private let keyboard = NSButton()
    private let display = NSButton()
    private let tabOrder: [PopoverTab] = [.status, .sensors, .cooling, .diagnostics, .tools]
    private lazy var tabSegment: NSSegmentedControl = {
        let seg = NSSegmentedControl(
            labels: ["状态", "传感器", "散热", "诊断", "工具"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(tabChanged(_:))
        )
        seg.segmentDistribution = .fillEqually
        if #available(macOS 26.0, *) {
            seg.controlSize = .extraLarge
            seg.borderShape = .capsule
        } else {
            seg.controlSize = .large
        }
        if #available(macOS 27.0, *) {
            seg.role = .tabs
        }
        seg.setAccessibilityLabel("页面切换")
        return seg
    }()
    let sensorsVC = SensorsViewController()
    private let contentContainer = NSView()
    private let footerLabel = NSTextField(labelWithString: "运行 --")
    private let settingsButton = NSButton()
    private let moreButton = NSButton()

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
        let root = PopoverRootView(frame: NSRect(origin: .zero, size: NativeUI.panelSize))
        root.onKeyCommand = { [weak self] chars, flags in
            guard let self else { return false }
            if flags == .command {
                switch chars {
                case "1": self.selectTab(.status); return true
                case "2": self.selectTab(.sensors); return true
                case "3": self.selectTab(.cooling); return true
                case "4": self.selectTab(.diagnostics); return true
                case "5": self.selectTab(.tools); return true
                case "r": self.onRefreshRequested?(); return true
                case ",": self.onOpenSettings?(0); return true
                default: break
                }
            } else if flags == [.command, .shift], chars == "e" {
                self.onOpenSnapshot?()
                return true
            }
            return false
        }
        view = root
        preferredContentSize = NativeUI.panelSize
        // Establish the backing layer before the first switch, keeping chrome outside it.
        contentContainer.wantsLayer = true
        let logo = NativeUI.symbol("waveform.path.ecg", label: "MacStat", tint: .controlAccentColor, size: 17)
        let name = NSTextField(labelWithString: "MacStat")
        name.font = .systemFont(ofSize: 16, weight: .semibold)
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        for (button, id) in [(keyboard, QuickToggleID.cleanKeyboard), (display, .cleanScreen)] {
            button.setAccessibilityLabel(id.title)
            button.title = id.title
            button.image = NSImage(systemSymbolName: id.symbolName, accessibilityDescription: id.title)?
                .withSymbolConfiguration(symbolConfig)
            button.imagePosition = .imageOnly
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .accessoryBar
            button.controlSize = .regular
            button.showsBorderOnlyWhileMouseInside = true
            if #available(macOS 26.0, *) {
                button.borderShape = .circle
            }
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            button.target = self
            button.action = #selector(clean(_:))
        }
        keyboard.toolTip = "清洁键盘 · 暂停键盘输入，擦拭后用鼠标点“解锁键盘”"
        display.toolTip = "清洁屏幕 · 让屏幕变黑，连按三次 Esc 退出"
        for (button, icon, label, action) in [
            (settingsButton, "gearshape", "设置", #selector(openSettingsClicked)),
            (moreButton, "ellipsis.circle", "更多", #selector(showMoreMenu))
        ] {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)?
                .withSymbolConfiguration(symbolConfig)
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(label)
            button.bezelStyle = .accessoryBar
            button.controlSize = .regular
            button.showsBorderOnlyWhileMouseInside = true
            if #available(macOS 26.0, *) {
                button.borderShape = .circle
            }
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            button.toolTip = label
            button.target = self
            button.action = action
        }
        let controlButtons = NSStackView(views: [keyboard, display, settingsButton, moreButton])
        controlButtons.orientation = .horizontal
        controlButtons.alignment = .centerY
        controlButtons.spacing = 4
        let toolbar = NSStackView(views: [logo, name, NSView(), controlButtons])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        footerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = .secondaryLabelColor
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
        if let idx = tabOrder.firstIndex(of: tab) {
            tabSegment.selectedSegment = idx
        }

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
        let kbActive = ToggleManager.shared.isCleanKeyboardActive
        let scrActive = ToggleManager.shared.isCleanScreenActive
        keyboard.title = kbActive ? "解锁键盘" : "清洁键盘"
        display.title = scrActive ? "退出清洁" : "清洁屏幕"
        keyboard.imagePosition = .imageOnly
        display.imagePosition = .imageOnly
        keyboard.state = kbActive ? .on : .off
        display.state = scrActive ? .on : .off
        keyboard.showsBorderOnlyWhileMouseInside = !kbActive
        display.showsBorderOnlyWhileMouseInside = !scrActive
        keyboard.bezelColor = kbActive ? .controlAccentColor : nil
        display.bezelColor = scrActive ? .controlAccentColor : nil
        for b in [keyboard, display] { b.setAccessibilityLabel(b.title) }
        keyboard.toolTip = kbActive ? "解锁键盘" : "清洁键盘 · 暂停键盘输入"
        display.toolTip = scrActive ? "退出清洁" : "清洁屏幕 · 连按三次 Esc 退出"
        if overviewVC.isViewLoaded { overviewVC.refreshPinnedStates() }
        if currentTab == .tools { toolsVC.refreshStates() }
    }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard tabOrder.indices.contains(idx) else { return }
        selectTab(tabOrder[idx])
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
                DispatchQueue.main.async { FanController.shared.syncHeartbeat() }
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
                DispatchQueue.main.async { FanController.shared.syncHeartbeat() }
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
