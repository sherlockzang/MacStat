import AppKit
import ServiceManagement
import MacStatCore

@MainActor
public final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let tabView = NSTabView()
    private let navigation = NSSegmentedControl(labels: ["菜单栏", "快捷操作", "告警", "通用", "外观"], trackingMode: .selectOne, target: nil, action: nil)
    private let previewImageView = NSImageView()
    private let previewWidthLabel = NSTextField(labelWithString: "")
    private let moduleTable = NSTableView()
    private let presetPopup = NSPopUpButton()
    private let layoutSegment = NSSegmentedControl(labels: ["双行紧凑", "单行", "极简"], trackingMode: .selectOne, target: nil, action: nil)
    private let iconOnlySwitch = NSSwitch()

    // Quick actions tab
    private let quickTable = NSTableView()
    private let toolsVisibilityStack = NSStackView()

    // Alerts tab
    private var alertControls: [(AlertKind, NSSwitch, NSTextField, NSTextField, NSTextField)] = []
    private let sysNotifSwitch = NSSwitch()

    // General tab
    private let refreshPopup = NSPopUpButton()
    private let batteryThrottleSwitch = NSSwitch()
    private let basisPopup = NSPopUpButton()
    private let basisExplainLabel = NSTextField(wrappingLabelWithString: "")
    private let sleepPolicyPopup = NSPopUpButton()
    private let restoreOnQuitSwitch = NSSwitch()
    private let watchdogSwitch = NSSwitch()
    private let timelineSwitch = NSSwitch()
    private let loginSwitch = NSSwitch()
    private let helperStatusLabel = NSTextField(labelWithString: "")
    private let helperActionButton = NSButton()
    private let selfMemLabel = NSTextField(labelWithString: "")

    private var lastSample: MenuBarSample
    public var onWindowClosed: (() -> Void)?

    public init(initialTab: Int = 0, sample: MenuBarSample) {
        self.lastSample = sample
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 570, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "MacStat 设置"
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        let root = NSView(frame: win.contentLayoutRect)
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.tabViewType = .noTabsNoBorder
        tabView.drawsBackground = false
        navigation.translatesAutoresizingMaskIntoConstraints = false
        navigation.target = self
        navigation.action = #selector(selectSection)
        if #available(macOS 26.0, *) {
            navigation.controlSize = .extraLarge
            navigation.borderShape = .capsule
        } else {
            navigation.controlSize = .large
        }
        if #available(macOS 27.0, *) {
            navigation.role = .tabs
        }
        navigation.segmentDistribution = .fillEqually
        navigation.setAccessibilityLabel("设置分类")
        root.addSubview(navigation)
        root.addSubview(tabView)
        NSLayoutConstraint.activate([
            navigation.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            navigation.widthAnchor.constraint(equalToConstant: 420),
            navigation.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tabView.topAnchor.constraint(equalTo: navigation.bottomAnchor, constant: 8),
            tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            tabView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12)
        ])

        let t1 = NSTabViewItem(identifier: "menubar")
        t1.label = "菜单栏"
        t1.view = buildMenuBarTab()
        let t2 = NSTabViewItem(identifier: "quick")
        t2.label = "快捷操作"
        t2.view = buildQuickActionsTab()
        let t3 = NSTabViewItem(identifier: "alerts")
        t3.label = "告警"
        t3.view = buildAlertsTab()
        let t4 = NSTabViewItem(identifier: "general")
        t4.label = "通用"
        t4.view = buildGeneralTab()

        tabView.addTabViewItem(t1)
        tabView.addTabViewItem(t2)
        tabView.addTabViewItem(t3)
        tabView.addTabViewItem(t4)
        let appearanceTab = NSTabViewItem(identifier: "appearance")
        appearanceTab.view = StylePicker(frame:.zero)
        tabView.addTabViewItem(appearanceTab)
        navigation.selectedSegment = max(0, min(4, initialTab))
        selectSection()

        win.contentView = root
        refreshPreview()
        // Measure every pane now that the views are in the window, then center the sized window.
        sizeWindowForTallestPane()
        win.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func selectSection() {
        tabView.selectTabViewItem(at: navigation.selectedSegment)
        clearAutomaticFocus()
    }

    /// NSTabView hands focus to the new pane's first key view, which put the cursor into the alert
    /// threshold field (text selected) on every switch. Nothing should take focus until the user clicks
    /// it or presses Tab.
    private func clearAutomaticFocus() {
        window?.makeFirstResponder(nil)
    }

    /// Gives the window one fixed height: the tallest pane's natural height. Measured once when the
    /// window is built, so switching panes never resizes (or animates) the window; shorter panes simply
    /// keep their content at the top.
    private func sizeWindowForTallestPane() {
        guard let window else { return }
        let current = tabView.indexOfTabViewItem(tabView.selectedTabViewItem ?? tabView.tabViewItem(at: 0))
        var tallestPage: CGFloat = 0
        for index in 0..<tabView.numberOfTabViewItems {
            tabView.selectTabViewItem(at: index)
            if let needed = neededPageHeight() { tallestPage = max(tallestPage, needed) }
        }
        tabView.selectTabViewItem(at: max(0, current))
        guard tallestPage > 0 else { return }

        let chrome = window.contentLayoutRect.height - tabView.frame.height
        var contentHeight = (tallestPage + chrome).rounded(.up)
        if let screen = window.screen ?? NSScreen.main {
            let titleBar = window.frame.height - window.contentLayoutRect.height
            contentHeight = min(contentHeight, screen.visibleFrame.height - titleBar)
        }
        window.setContentSize(NSSize(width: window.contentLayoutRect.width, height: contentHeight))
    }

    /// Height the selected pane needs: from its top to its lowest real content, plus a bottom margin.
    private func neededPageHeight() -> CGFloat? {
        guard let window, let page = tabView.selectedTabViewItem?.view else { return nil }
        window.layoutIfNeeded()
        page.layoutSubtreeIfNeeded()

        func leaves(_ v: NSView) -> [NSView] {
            if v.isHiddenOrHasHiddenAncestor { return [] }
            if v is NSScrollView { return [v] }            // a list counts as one block
            if v.subviews.isEmpty {
                // Plain NSView leaves are flexible spacers, not content.
                return type(of: v) == NSView.self || v.frame.height <= 1 ? [] : [v]
            }
            return v.subviews.flatMap(leaves)
        }
        guard let lowest = leaves(page).map({ page.convert($0.bounds, from: $0).minY }).min() else { return nil }
        let bottomPadding: CGFloat = 16
        return page.bounds.height - lowest + bottomPadding   // non-flipped: minY is distance from the bottom
    }

    public func show(tab: Int) {
        navigation.selectedSegment = max(0, min(4, tab))
        selectSection()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        clearAutomaticFocus()   // becoming key also picks an initial first responder
        refreshPreview()
    }

    public func windowWillClose(_ notification: Notification) {
        onWindowClosed?()
    }

    // MARK: - Tab 1: Menu Bar
    private func buildMenuBarTab() -> NSView {
        let view = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        // Live preview box
        let previewBox = NativeUI.makeCardBox()
        previewImageView.imageScaling = .scaleNone
        previewWidthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        previewWidthLabel.textColor = .secondaryLabelColor
        let pRow = NSStackView(views: [NSTextField(labelWithString: "实时预览"), previewImageView, NSView(), previewWidthLabel])
        pRow.orientation = .horizontal
        pRow.alignment = .centerY
        pRow.spacing = 10
        pRow.translatesAutoresizingMaskIntoConstraints = false
        previewBox.body.addSubview(pRow)
        do {
            let cv = previewBox.body
            NSLayoutConstraint.activate([
                pRow.topAnchor.constraint(equalTo: cv.topAnchor, constant: 4),
                pRow.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -4),
                pRow.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                pRow.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
        stack.addArrangedSubview(previewBox)
        previewBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Preset + icon only + layout grouped card
        presetPopup.addItems(withTitles: ["选择预设…"] + MenuBarPreset.allCases.map(\.title))
        presetPopup.target = self
        presetPopup.action = #selector(presetSelected)
        let r1 = NSStackView(views: [NSTextField(labelWithString: "预设方案"), NSView(), presetPopup])
        r1.orientation = .horizontal
        r1.alignment = .centerY

        iconOnlySwitch.state = AppPreferences.shared.menuBarShowIconOnly ? .on : .off
        iconOnlySwitch.target = self
        iconOnlySwitch.action = #selector(iconOnlyToggled)
        let r2 = NSStackView(views: [NSTextField(labelWithString: "仅显示图标"), NSView(), iconOnlySwitch])
        r2.orientation = .horizontal
        r2.alignment = .centerY

        layoutSegment.selectedSegment = MenuBarLayoutMode.allCases.firstIndex(of: AppPreferences.shared.menuBarLayoutMode) ?? 0
        layoutSegment.target = self
        layoutSegment.action = #selector(layoutChanged)
        NativeUI.applyCapsuleShape(layoutSegment)
        let r3 = NSStackView(views: [NSTextField(labelWithString: "排列样式"), NSView(), layoutSegment])
        r3.orientation = .horizontal
        r3.alignment = .centerY

        let optionsCard = makeGroupedCard(rows: [r1, r2, r3])
        stack.addArrangedSubview(optionsCard)
        optionsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Modules table with reorder buttons
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true
        let moduleListHeight = scroll.heightAnchor.constraint(equalToConstant: 215)
        moduleListHeight.isActive = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mod"))
        col.width = 360
        moduleTable.addTableColumn(col)
        moduleTable.headerView = nil
        moduleTable.rowHeight = 27
        moduleTable.dataSource = self
        moduleTable.delegate = self
        scroll.documentView = moduleTable
        // Size the list to all of its rows (including the inset style's padding) so nothing is cut off.
        moduleTable.reloadData()
        let fullHeight = moduleTable.intrinsicContentSize.height
        if fullHeight > 0 { moduleListHeight.constant = fullHeight }

        let upBtn = NSButton(title: "上移", target: self, action: #selector(moveModuleUp))
        let downBtn = NSButton(title: "下移", target: self, action: #selector(moveModuleDown))
        NativeUI.applyCapsuleShape(upBtn)
        NativeUI.applyCapsuleShape(downBtn)
        let btnCol = NSStackView(views: [upBtn, downBtn, NSView()])
        btnCol.orientation = .vertical
        btnCol.spacing = 6

        let tableRow = NSStackView(views: [scroll, btnCol])
        tableRow.orientation = .horizontal
        tableRow.alignment = .top
        tableRow.spacing = 8
        stack.addArrangedSubview(tableRow)
        tableRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12)
        ])
        return view
    }

    private func refreshPreview() {
        let prefs = AppPreferences.shared
        let (img, w) = StatusBarController.renderImage(sample: lastSample, prefs: prefs, hasAlert: AlertEngine.shared.hasActiveAlert)
        previewImageView.image = img
        previewWidthLabel.stringValue = w > 210 ? String(format: "预计 %.0f pt（偏宽，已自动紧凑）", w) : String(format: "预计宽度 %.0f pt", w)
        previewWidthLabel.textColor = w > 210 ? .systemOrange : .secondaryLabelColor
    }

    @objc private func presetSelected() {
        let idx = presetPopup.indexOfSelectedItem
        guard idx > 0, idx - 1 < MenuBarPreset.allCases.count else { return }
        AppPreferences.shared.applyMenuBarPreset(MenuBarPreset.allCases[idx - 1])
        iconOnlySwitch.state = AppPreferences.shared.menuBarShowIconOnly ? .on : .off
        layoutSegment.selectedSegment = MenuBarLayoutMode.allCases.firstIndex(of: AppPreferences.shared.menuBarLayoutMode) ?? 0
        moduleTable.reloadData()
        refreshPreview()
        presetPopup.selectItem(at: 0)
    }

    @objc private func iconOnlyToggled() {
        AppPreferences.shared.menuBarShowIconOnly = (iconOnlySwitch.state == .on)
        refreshPreview()
    }

    @objc private func layoutChanged() {
        let idx = layoutSegment.selectedSegment
        guard idx >= 0, idx < MenuBarLayoutMode.allCases.count else { return }
        AppPreferences.shared.menuBarLayoutMode = MenuBarLayoutMode.allCases[idx]
        refreshPreview()
    }

    @objc private func moveModuleUp() {
        let row = moduleTable.selectedRow
        var order = AppPreferences.shared.menuBarOrder
        guard row > 0, row < order.count else { return }
        order.swapAt(row, row - 1)
        AppPreferences.shared.menuBarOrder = order
        moduleTable.reloadData()
        moduleTable.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
        refreshPreview()
    }

    @objc private func moveModuleDown() {
        let row = moduleTable.selectedRow
        var order = AppPreferences.shared.menuBarOrder
        guard row >= 0, row < order.count - 1 else { return }
        order.swapAt(row, row + 1)
        AppPreferences.shared.menuBarOrder = order
        moduleTable.reloadData()
        moduleTable.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
        refreshPreview()
    }

    // MARK: - Tab 2: Quick Actions
    private func buildQuickActionsTab() -> NSView {
        let view = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        stack.addArrangedSubview(NativeUI.makeSectionTitle("固定到状态页"))

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true
        scroll.heightAnchor.constraint(equalToConstant: 284).isActive = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("qa"))
        col.width = 360
        quickTable.addTableColumn(col)
        quickTable.headerView = nil
        quickTable.rowHeight = 27
        quickTable.dataSource = self
        quickTable.delegate = self
        scroll.documentView = quickTable

        let upBtn = NSButton(title: "上移", target: self, action: #selector(movePinnedUp))
        let downBtn = NSButton(title: "下移", target: self, action: #selector(movePinnedDown))
        NativeUI.applyCapsuleShape(upBtn)
        NativeUI.applyCapsuleShape(downBtn)
        let btnCol = NSStackView(views: [upBtn, downBtn, NSView()])
        btnCol.orientation = .vertical
        btnCol.spacing = 6

        let row = NSStackView(views: [scroll, btnCol])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 8
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let resetBtn = NSButton(title: "恢复默认快捷项", target: self, action: #selector(resetPinned))
        NativeUI.applyCapsuleShape(resetBtn)
        stack.addArrangedSubview(resetBtn)

        let note = NSTextField(wrappingLabelWithString: "清洁键盘和屏幕始终在面板顶部。其他未固定的功能可在“工具”中找到。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12)
        ])
        return view
    }

    @objc private func movePinnedUp() {
        let row = quickTable.selectedRow
        var pinned = AppPreferences.shared.pinnedQuickToggles
        guard row > 0, row < pinned.count else { return }
        pinned.swapAt(row, row - 1)
        AppPreferences.shared.pinnedQuickToggles = pinned
        quickTable.reloadData()
        quickTable.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
    }

    @objc private func movePinnedDown() {
        let row = quickTable.selectedRow
        var pinned = AppPreferences.shared.pinnedQuickToggles
        guard row >= 0, row < pinned.count - 1 else { return }
        pinned.swapAt(row, row + 1)
        AppPreferences.shared.pinnedQuickToggles = pinned
        quickTable.reloadData()
        quickTable.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
    }

    @objc private func resetPinned() {
        AppPreferences.shared.pinnedQuickToggles = [.lowPower, .keepAwake, .darkMode, .lockScreen]
        quickTable.reloadData()
    }

    private var orderedQuickCandidates: [QuickToggleID] {
        let pinned = AppPreferences.shared.pinnedQuickToggles
        let rest = QuickToggleID.allCases.filter { !pinned.contains($0) }
        return pinned + rest
    }

    // MARK: - Tab 3: Alerts
    private func buildAlertsTab() -> NSView {
        let view = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let settings = AppPreferences.shared.alertSettings
        alertControls.removeAll()

        let specs: [(AlertKind, AlertRuleConfig, String)] = [
            (.highTemp, settings.highTemp, "°C"),
            (.memoryPressure, settings.memoryPressure, "级(2=偏高,4=严重)"),
            (.lowDisk, settings.lowDiskGB, "GB"),
            (.fanZeroAtHighTemp, settings.fanZeroAtHighTemp, "°C")
        ]

        let hdr = NSStackView(views: [
            makeFixedLabel("告警规则", width: 152, bold: true),
            makeFixedLabel("启用", width: 58, bold: true),
            makeFixedLabel("阈值", width: 78, bold: true),
            makeFixedLabel("持续秒数", width: 78, bold: true),
            makeFixedLabel("冷却秒数", width: 78, bold: true)
        ])
        hdr.orientation = .horizontal
        hdr.spacing = 8
        var alertRows: [NSView] = [hdr]

        for (kind, rule, unit) in specs {
            let sw = NSSwitch()
            sw.controlSize = .regular
            let slot = NSView()
            slot.addSubview(sw)
            sw.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                slot.widthAnchor.constraint(equalToConstant: 58), slot.heightAnchor.constraint(equalToConstant: 30),
                sw.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                sw.centerYAnchor.constraint(equalTo: slot.centerYAnchor)
            ])
            sw.state = rule.enabled ? .on : .off

            let thr = NSTextField(string: String(format: "%.0f", rule.threshold))
            thr.widthAnchor.constraint(equalToConstant: 78).isActive = true
            thr.toolTip = unit

            let sus = NSTextField(string: String(format: "%.0f", rule.sustainedSeconds))
            sus.widthAnchor.constraint(equalToConstant: 78).isActive = true

            let cd = NSTextField(string: String(format: "%.0f", rule.cooldownSeconds))
            cd.widthAnchor.constraint(equalToConstant: 78).isActive = true

            let row = NSStackView(views: [makeFixedLabel(kind.title + (unit.count > 4 ? "" : "（\(unit)）"), width: 152, bold: false), slot, thr, sus, cd])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            alertRows.append(row)
            alertControls.append((kind, sw, thr, sus, cd))
        }

        let alertsCard = makeGroupedCard(rows: alertRows)
        stack.addArrangedSubview(alertsCard)
        alertsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let guide = NSTextField(labelWithString: "内存压力等级  2 为偏高，4 为严重。冷却期间不重复提醒。")
        guide.font = .systemFont(ofSize: 12)
        guide.textColor = .secondaryLabelColor
        stack.addArrangedSubview(guide)
        sysNotifSwitch.state = settings.systemNotificationsEnabled ? .on : .off
        let notifRow = NSStackView(views: [NSTextField(labelWithString: "同时发送系统通知"), NSView(), sysNotifSwitch])
        notifRow.orientation = .horizontal
        notifRow.alignment = .centerY
        let notifCard = makeGroupedCard(rows: [notifRow])
        stack.addArrangedSubview(notifCard)
        notifCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let saveBtn = NSButton(title: "保存告警设置", target: self, action: #selector(saveAlerts))
        saveBtn.bezelStyle = .push
        saveBtn.keyEquivalent = "\r"
        NativeUI.applyCapsuleShape(saveBtn)
        let resetBtn = NSButton(title: "恢复默认值", target: self, action: #selector(resetAlerts))
        NativeUI.applyCapsuleShape(resetBtn)
        let btns = NSStackView(views: [resetBtn, NSView(), saveBtn])
        btns.orientation = .horizontal
        stack.addArrangedSubview(btns)
        btns.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14)
        ])
        return view
    }

    private func makeFixedLabel(_ text: String, width: CGFloat, bold: Bool) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12, weight: bold ? .semibold : .regular)
        l.widthAnchor.constraint(equalToConstant: width).isActive = true
        return l
    }

    @objc private func saveAlerts() {
        var s = AppPreferences.shared.alertSettings
        for (kind, sw, thr, sus, cd) in alertControls {
            let cfg = AlertRuleConfig(
                enabled: sw.state == .on,
                threshold: Double(thr.stringValue) ?? 0,
                sustainedSeconds: max(5, Double(sus.stringValue) ?? 30),
                cooldownSeconds: max(10, Double(cd.stringValue) ?? 180)
            )
            switch kind {
            case .highTemp: s.highTemp = cfg
            case .memoryPressure: s.memoryPressure = cfg
            case .lowDisk: s.lowDiskGB = cfg
            case .fanZeroAtHighTemp: s.fanZeroAtHighTemp = cfg
            }
        }
        s.systemNotificationsEnabled = (sysNotifSwitch.state == .on)
        AppPreferences.shared.alertSettings = s
    }

    @objc private func resetAlerts() {
        AppPreferences.shared.alertSettings = .default
        let s = AlertSettings.default
        let map: [AlertKind: AlertRuleConfig] = [
            .highTemp: s.highTemp, .memoryPressure: s.memoryPressure,
            .lowDisk: s.lowDiskGB, .fanZeroAtHighTemp: s.fanZeroAtHighTemp
        ]
        for (kind, sw, thr, sus, cd) in alertControls {
            if let r = map[kind] {
                sw.state = r.enabled ? .on : .off
                thr.stringValue = String(format: "%.0f", r.threshold)
                sus.stringValue = String(format: "%.0f", r.sustainedSeconds)
                cd.stringValue = String(format: "%.0f", r.cooldownSeconds)
            }
        }
        sysNotifSwitch.state = s.systemNotificationsEnabled ? .on : .off
    }

    // MARK: - Tab 4: General
    private func buildGeneralTab() -> NSView {
        let view = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        // Refresh interval + battery + timeline grouped card
        refreshPopup.addItems(withTitles: ["1 秒（流畅）", "2 秒（均衡）", "3 秒（省电）", "5 秒（极低开销）"])
        let curInterval = Int(AppPreferences.shared.refreshInterval)
        refreshPopup.selectItem(at: [1: 0, 2: 1, 3: 2, 5: 3][curInterval] ?? 0)
        refreshPopup.target = self
        refreshPopup.action = #selector(refreshIntervalChanged)

        batteryThrottleSwitch.state = AppPreferences.shared.adaptiveBatteryThrottle ? .on : .off
        batteryThrottleSwitch.target = self
        batteryThrottleSwitch.action = #selector(batteryThrottleToggled)

        timelineSwitch.state = AppPreferences.shared.timelineHistoryEnabled ? .on : .off
        timelineSwitch.target = self
        timelineSwitch.action = #selector(timelineToggled)

        let samplingCard = makeGroupedCard(rows: [
            formRow("面板刷新间隔", refreshPopup),
            formRow("使用电池时降低刷新频率", batteryThrottleSwitch),
            formRow("记录近 5 分钟趋势", timelineSwitch)
        ])
        stack.addArrangedSubview(samplingCard)
        samplingCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Fan percentage basis + sleep & quit policies grouped card
        basisPopup.addItems(withTitles: ["相对于最高转速", "相对于可调范围"])
        basisPopup.selectItem(at: FanPercentBasis.allCases.firstIndex(of: AppPreferences.shared.fanPercentBasis) ?? 0)
        basisPopup.target = self
        basisPopup.action = #selector(basisChanged)

        basisExplainLabel.font = .systemFont(ofSize: 11)
        basisExplainLabel.textColor = .secondaryLabelColor
        basisExplainLabel.stringValue = NativeUI.fanExplanation(AppPreferences.shared.fanPercentBasis)

        sleepPolicyPopup.addItems(withTitles: FanSleepPolicy.allCases.map(\.title))
        sleepPolicyPopup.selectItem(at: FanSleepPolicy.allCases.firstIndex(of: AppPreferences.shared.fanSleepPolicy) ?? 0)
        sleepPolicyPopup.target = self
        sleepPolicyPopup.action = #selector(sleepPolicyChanged)

        restoreOnQuitSwitch.state = FanController.shared.restoreAutoOnQuit ? .on : .off
        restoreOnQuitSwitch.target = self
        restoreOnQuitSwitch.action = #selector(restoreQuitToggled)

        watchdogSwitch.state = AppPreferences.shared.fanWatchdogEnabled ? .on : .off
        watchdogSwitch.target = self
        watchdogSwitch.action = #selector(watchdogToggled)
        let watchdogNote = NSTextField(wrappingLabelWithString: "MacStat 崩溃或被强制退出后，风扇服务会在约 \(FanController.leaseSeconds) 秒内把风扇交还给 macOS。正常退出不受影响。")
        watchdogNote.font = .systemFont(ofSize: 11)
        watchdogNote.textColor = .secondaryLabelColor

        let fanCard = makeGroupedCard(rows: [
            formRow("转速百分比基准", basisPopup),
            formRow("睡眠与唤醒", sleepPolicyPopup),
            formRow("退出时恢复自动调速", restoreOnQuitSwitch),
            formRow("异常退出时自动恢复风扇", watchdogSwitch)
        ])
        stack.addArrangedSubview(fanCard)
        fanCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(basisExplainLabel)
        stack.addArrangedSubview(watchdogNote)

        // System integration grouped card
        loginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        loginSwitch.target = self
        loginSwitch.action = #selector(loginToggled)

        NativeUI.applyCapsuleShape(helperActionButton)
        updateHelperRow()
        let helperRow = NSStackView(views: [NSTextField(labelWithString: "风扇服务"), NSView(), helperStatusLabel, helperActionButton])
        helperRow.orientation = .horizontal
        helperRow.alignment = .centerY
        helperRow.spacing = 8

        let sysCard = makeGroupedCard(rows: [
            formRow("登录时启动", loginSwitch),
            helperRow
        ])
        stack.addArrangedSubview(sysCard)
        sysCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        selfMemLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        selfMemLabel.textColor = .secondaryLabelColor
        selfMemLabel.stringValue = String(format: "MacStat 内存占用  %.1f MB", MetricsCollector.readSelfFootprintMB())
        stack.addArrangedSubview(selfMemLabel)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14)
        ])
        return view
    }

    private func makeGroupedCard(rows: [NSView]) -> GroupSurface {
        let card = GroupSurface(side: 14, vertical: 10)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 8
        col.translatesAutoresizingMaskIntoConstraints = false
        for (idx, row) in rows.enumerated() {
            if idx > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                col.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
            }
            row.translatesAutoresizingMaskIntoConstraints = false
            col.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        }
        card.body.addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: card.body.topAnchor),
            col.bottomAnchor.constraint(equalTo: card.body.bottomAnchor),
            col.leadingAnchor.constraint(equalTo: card.body.leadingAnchor),
            col.trailingAnchor.constraint(equalTo: card.body.trailingAnchor)
        ])
        return card
    }

    private func formRow(_ label: String, _ control: NSView) -> NSStackView {
        let row = NSStackView(views: [NSTextField(labelWithString: label), NSView(), control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func updateHelperRow() {
        let installed = HelperClient.shared.isDaemonInstalled
        helperStatusLabel.stringValue = installed ? "已安装" : "未安装"
        helperStatusLabel.textColor = installed ? .systemGreen : .secondaryLabelColor
        helperActionButton.title = installed ? "卸载" : "安装"
        helperActionButton.target = self
        helperActionButton.action = #selector(helperActionClicked)
    }

    @objc private func refreshIntervalChanged() {
        let vals: [TimeInterval] = [1, 2, 3, 5]
        let idx = max(0, min(vals.count - 1, refreshPopup.indexOfSelectedItem))
        AppPreferences.shared.refreshInterval = vals[idx]
    }

    @objc private func batteryThrottleToggled() {
        AppPreferences.shared.adaptiveBatteryThrottle = (batteryThrottleSwitch.state == .on)
    }

    @objc private func basisChanged() {
        let idx = basisPopup.indexOfSelectedItem
        guard idx >= 0, idx < FanPercentBasis.allCases.count else { return }
        let b = FanPercentBasis.allCases[idx]
        AppPreferences.shared.fanPercentBasis = b
        basisExplainLabel.stringValue = NativeUI.fanExplanation(b)
    }

    @objc private func sleepPolicyChanged() {
        let idx = sleepPolicyPopup.indexOfSelectedItem
        guard idx >= 0, idx < FanSleepPolicy.allCases.count else { return }
        AppPreferences.shared.fanSleepPolicy = FanSleepPolicy.allCases[idx]
    }

    @objc private func restoreQuitToggled() {
        FanController.shared.restoreAutoOnQuit = (restoreOnQuitSwitch.state == .on)
    }

    @objc private func watchdogToggled() {
        AppPreferences.shared.fanWatchdogEnabled = (watchdogSwitch.state == .on)
    }

    @objc private func timelineToggled() {
        AppPreferences.shared.timelineHistoryEnabled = (timelineSwitch.state == .on)
    }

    @objc private func loginToggled() {
        do {
            if loginSwitch.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        }
    }

    @objc private func helperActionClicked() {
        let uninstall = HelperClient.shared.isDaemonInstalled
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if uninstall {
                    try HelperClient.shared.uninstallPrivilegedHelper()
                } else {
                    try HelperClient.shared.installPrivilegedHelper()
                }
                DispatchQueue.main.async {
                    self.updateHelperRow()
                    FanController.shared.syncHeartbeat()
                }
            } catch {
                DispatchQueue.main.async {
                    if !error.localizedDescription.contains("-128") {
                        let a = NSAlert()
                        a.messageText = uninstall ? "卸载失败" : "安装失败"
                        a.informativeText = error.localizedDescription
                        a.addButton(withTitle: "好")
                        a.runModal()
                    }
                }
            }
        }
    }

    // MARK: - Table DataSource / Delegate
    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === moduleTable { return AppPreferences.shared.menuBarOrder.count }
        if tableView === quickTable { return orderedQuickCandidates.count }
        return 0
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === moduleTable {
            let mod = AppPreferences.shared.menuBarOrder[row]
            let cb = NSButton(checkboxWithTitle: "\(mod.title) (\(mod.shortTag))", target: self, action: #selector(moduleCheckboxChanged(_:)))
            cb.identifier = NSUserInterfaceItemIdentifier(mod.rawValue)
            cb.state = AppPreferences.shared.enabledMenuBarModules.contains(mod) ? .on : .off
            return cb
        }
        if tableView === quickTable {
            let id = orderedQuickCandidates[row]
            let cb = NSButton(checkboxWithTitle: "\(id.title)（\(id.category.title)）", target: self, action: #selector(quickCheckboxChanged(_:)))
            cb.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            cb.state = AppPreferences.shared.pinnedQuickToggles.contains(id) ? .on : .off
            return cb
        }
        return nil
    }

    @objc private func moduleCheckboxChanged(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let mod = MenuBarModule(rawValue: raw) else { return }
        var set = AppPreferences.shared.enabledMenuBarModules
        if sender.state == .on { set.insert(mod) } else { set.remove(mod) }
        AppPreferences.shared.enabledMenuBarModules = set
        refreshPreview()
    }

    @objc private func quickCheckboxChanged(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = QuickToggleID(rawValue: raw) else { return }
        var list = AppPreferences.shared.pinnedQuickToggles
        if sender.state == .on {
            if !list.contains(id) { list.append(id) }
        } else {
            list.removeAll { $0 == id }
        }
        AppPreferences.shared.pinnedQuickToggles = list
        quickTable.reloadData()
    }
}
