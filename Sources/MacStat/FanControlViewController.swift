import AppKit
import MacStatCore

private final class NativeFanRow: NSView {
    let fanIndex: Int
    let onSliderChanged: (Double) -> Void

    private let fanView = VectorFanView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let rangeLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let readoutLabel = NSTextField(labelWithString: "0 RPM (0%)")

    init(title: String, fanIndex: Int, onSliderChanged: @escaping (Double) -> Void) {
        self.fanIndex = fanIndex
        self.onSliderChanged = onSliderChanged
        super.init(frame: .zero)

        nameLabel.stringValue = title
        nameLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        nameLabel.textColor = .labelColor

        rangeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        rangeLabel.textColor = .secondaryLabelColor

        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.isContinuous = true
        slider.setAccessibilityLabel("\(title)转速滑块")

        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        readoutLabel.textColor = .labelColor
        readoutLabel.alignment = .right
        readoutLabel.lineBreakMode = .byClipping
        readoutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let infoCol = NSStackView(views: [nameLabel, rangeLabel])
        infoCol.orientation = .vertical
        infoCol.alignment = .leading
        infoCol.spacing = 1

        let topRow = NSStackView(views: [fanView, infoCol, NSView(), readoutLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8

        let wrap = NSStackView(views: [topRow, slider])
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 4
        wrap.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wrap)

        NSLayoutConstraint.activate([
            fanView.widthAnchor.constraint(equalToConstant: 24),
            fanView.heightAnchor.constraint(equalToConstant: 24),
            wrap.topAnchor.constraint(equalTo: topAnchor),
            wrap.bottomAnchor.constraint(equalTo: bottomAnchor),
            wrap.leadingAnchor.constraint(equalTo: leadingAnchor),
            wrap.trailingAnchor.constraint(equalTo: trailingAnchor),
            topRow.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            slider.widthAnchor.constraint(equalTo: wrap.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func sliderMoved() {
        onSliderChanged(slider.doubleValue)
    }

    func update(reading: FanReading, mode: FanMode, basis: FanPercentBasis, manualPercent: Double?) {
        rangeLabel.stringValue = String(format: "范围 %.0f–%.0f RPM", reading.minRPM, reading.maxRPM)
        slider.isEnabled = (mode == .manual)

        let actualPct = reading.actualPercent(basis: basis)
        let displayPct: Double
        switch mode {
        case .manual: displayPct = manualPercent ?? reading.targetPercent(basis: basis)
        case .max: displayPct = 100
        case .system, .custom: displayPct = actualPct
        }
        if !slider.isHighlighted {
            slider.doubleValue = displayPct
        }

        if mode == .manual || mode == .custom || mode == .max {
            let targetRPM = reading.targetRPM(forPercent: displayPct, basis: basis)
            readoutLabel.stringValue = String(format: "实际 %.0f RPM (%.0f%%) · 目标 %.0f", reading.actualRPM, actualPct, targetRPM)
        } else {
            readoutLabel.stringValue = String(format: "%.0f RPM (%.0f%%)", reading.actualRPM, actualPct)
        }
        fanView.setRPM(reading.actualRPM)
    }
}

public final class FanControlViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private let competeBanner = NativeUI.makeBannerBox(tint: .systemOrange)
    private let competeLabel = NSTextField(wrappingLabelWithString: "")

    private let helperBanner = NativeUI.makeBannerBox(tint: .controlAccentColor)
    private let errorBanner = NativeUI.makeBannerBox(tint: .systemRed)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    private let modeStatusLabel = NSTextField(labelWithString: "模式: 系统自动 · 退出/睡眠自动恢复")
    private let modeSegment = NSSegmentedControl(labels: ["系统自动", "全速", "手动", "曲线"], trackingMode: .selectOne, target: nil, action: nil)
    private let basisCaptionLabel = NSTextField(labelWithString: "")
    private let syncSwitch = NSSwitch()
    private var fanRows: [NativeFanRow] = []

    private let curveBox = NativeUI.makeCardBox()
    private var curveRows: [(temp: NSStepper, tempLbl: NSTextField, pct: NSSlider, pctLbl: NSTextField)] = []
    private let curvePreviewLabel = NSTextField(labelWithString: "")

    // Sensors (P0: zero truncation!)
    var hasFilterState: Bool { isViewLoaded && (!searchField.stringValue.isEmpty || groupPopup.indexOfSelectedItem > 0) }
    private let searchField = NSSearchField()
    private let groupPopup = NSPopUpButton()
    private let sensorCountLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()

    private var allSensors: [TempSensorReading] = []
    private var filteredSensors: [TempSensorReading] = []
    private var latestFans: [FanReading] = []
    private var latestCPUTemp: Double?

    public override func loadView() {
        let page = NSStackView()
        let viewport = NativeUI.scrolling(page, gap: 10)
        self.view = viewport

        let topStack = NSStackView()
        topStack.orientation = .vertical
        topStack.alignment = .leading
        topStack.spacing = 10
        topStack.translatesAutoresizingMaskIntoConstraints = false
        addFull(topStack, to: page)

        // Competing app warning banner
        buildCompeteBanner()
        addFull(competeBanner, to: topStack)
        competeBanner.isHidden = true

        // Helper banner
        buildHelperBanner()
        addFull(helperBanner, to: topStack)
        helperBanner.isHidden = HelperClient.shared.isDaemonInstalled

        // Error banner
        buildErrorBanner()
        addFull(errorBanner, to: topStack)
        errorBanner.isHidden = true

        // Fan Control Card
        let fanBox = NativeUI.makeCardBox()
        modeStatusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        modeStatusLabel.textColor = .secondaryLabelColor
        modeStatusLabel.lineBreakMode = .byTruncatingTail

        modeSegment.controlSize = .regular
        modeSegment.segmentDistribution = .fillEqually
        modeSegment.selectedSegment = FanController.shared.mode.rawValue
        modeSegment.target = self
        modeSegment.action = #selector(modeChanged)
        NativeUI.applyCapsuleShape(modeSegment)

        let autoBtn = NativeUI.makeSmallActionButton(title: "恢复自动", target: self, action: #selector(restoreAutoClicked))

        let headerRow = NSStackView(views: [modeStatusLabel, NSView(), autoBtn])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY

        let modeRow = NSStackView(views: [modeSegment])
        modeRow.orientation = .horizontal
        modeRow.alignment = .centerY

        basisCaptionLabel.font = .systemFont(ofSize: 11)
        basisCaptionLabel.textColor = .tertiaryLabelColor
        basisCaptionLabel.toolTip = AppPreferences.shared.fanPercentBasis.explanation

        syncSwitch.controlSize = .mini
        syncSwitch.state = FanController.shared.syncFans ? .on : .off
        syncSwitch.target = self
        syncSwitch.action = #selector(syncToggled)
        let syncLbl = NSTextField(labelWithString: "同步双风扇")
        syncLbl.font = .systemFont(ofSize: 11)
        syncLbl.textColor = .secondaryLabelColor
        let basisRow = NSStackView(views: [basisCaptionLabel, NSView(), syncLbl, syncSwitch])
        basisRow.orientation = .horizontal
        basisRow.alignment = .centerY
        basisRow.spacing = 6

        let r0 = NativeFanRow(title: "左风扇", fanIndex: 0) { [weak self] pct in
            guard let self, let fan = self.latestFans.first(where: { $0.index == 0 }) else { return }
            FanController.shared.setManualPercent(pct, for: fan, allFans: self.latestFans)
            self.modeSegment.selectedSegment = FanMode.manual.rawValue
        }
        let r1 = NativeFanRow(title: "右风扇", fanIndex: 1) { [weak self] pct in
            guard let self, let fan = self.latestFans.first(where: { $0.index == 1 }) else { return }
            FanController.shared.setManualPercent(pct, for: fan, allFans: self.latestFans)
            self.modeSegment.selectedSegment = FanMode.manual.rawValue
        }
        fanRows = [r0, r1]

        let sep = NSBox()
        sep.boxType = .separator

        let fanCol = NSStackView(views: [headerRow, modeRow, basisRow, r0, sep, r1])
        fanCol.orientation = .vertical
        fanCol.alignment = .leading
        fanCol.spacing = 6
        fanCol.translatesAutoresizingMaskIntoConstraints = false
        fanBox.body.addSubview(fanCol)
        do {
            let cv = fanBox.body
            NSLayoutConstraint.activate([
                fanCol.topAnchor.constraint(equalTo: cv.topAnchor),
                fanCol.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                fanCol.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                fanCol.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                headerRow.widthAnchor.constraint(equalTo: fanCol.widthAnchor),
                modeRow.widthAnchor.constraint(equalTo: fanCol.widthAnchor),
                modeSegment.widthAnchor.constraint(equalTo: modeRow.widthAnchor),
                basisRow.widthAnchor.constraint(equalTo: fanCol.widthAnchor),
                r0.widthAnchor.constraint(equalTo: fanCol.widthAnchor),
                sep.widthAnchor.constraint(equalTo: fanCol.widthAnchor),
                r1.widthAnchor.constraint(equalTo: fanCol.widthAnchor)
            ])
        }
        addFull(fanBox, to: topStack)

        // Custom curve box (visible only in .custom mode)
        buildCurveCard()
        addFull(curveBox, to: topStack)
        curveBox.isHidden = (FanController.shared.mode != .custom)

        // Sensors filter toolbar
        searchField.placeholderString = "搜索传感器…"
        searchField.controlSize = .small
        searchField.delegate = self

        groupPopup.controlSize = .small
        groupPopup.addItems(withTitles: ["全部", "仅收藏", "核心传感器", "CPU 核心", "GPU 核心", "机身与风道"])
        groupPopup.target = self
        groupPopup.action = #selector(filterChanged)

        sensorCountLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sensorCountLabel.textColor = .secondaryLabelColor
        sensorCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let filterRow = NSStackView(views: [searchField, groupPopup, sensorCountLabel])
        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.spacing = 6
        addFull(filterRow, to: topStack)

        // Native sensors table (sortable headers, continuous corners, context menu)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true
        scroll.drawsBackground = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addFull(scroll, to: page)

        let favCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("fav"))
        favCol.title = ""
        favCol.width = 24
        favCol.minWidth = 24
        favCol.maxWidth = 24
        favCol.resizingMask = []

        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameCol.title = "传感器"
        nameCol.width = 260
        nameCol.minWidth = 140
        nameCol.resizingMask = .autoresizingMask
        nameCol.sortDescriptorPrototype = NSSortDescriptor(key: "label", ascending: true)

        let valCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("val"))
        valCol.title = "温度"
        valCol.headerCell.alignment = .right
        valCol.width = 86
        valCol.minWidth = 86
        valCol.maxWidth = 96
        valCol.resizingMask = []
        valCol.sortDescriptorPrototype = NSSortDescriptor(key: "celsius", ascending: false)

        tableView.addTableColumn(favCol)
        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(valCol)
        tableView.style = .plain
        tableView.rowHeight = 27
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.selectionHighlightStyle = .regular
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu
        tableView.dataSource = self
        tableView.delegate = self
        scroll.documentView = tableView

        // Preserve access to sensors even with warnings and the curve editor expanded.
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 146).isActive = true
        let fill = page.heightAnchor.constraint(equalTo: viewport.contentView.heightAnchor, constant: -26)
        fill.priority = .defaultLow
        fill.isActive = true
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
    }

    private func addFull(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildCompeteBanner() {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemOrange
        competeLabel.font = .systemFont(ofSize: 11)
        competeLabel.textColor = .labelColor
        let row = NSStackView(views: [icon, competeLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        competeBanner.body.addSubview(row)
        do {
            let cv = competeBanner.body
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
    }

    private func buildHelperBanner() {
        let lbl = NSTextField(labelWithString: "安装风扇服务后可免密调速")
        lbl.font = .systemFont(ofSize: 11)
        lbl.textColor = .labelColor
        let btn = NativeUI.makeSmallActionButton(title: "安装", target: self, action: #selector(installHelperClicked))
        let row = NSStackView(views: [lbl, NSView(), btn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        helperBanner.body.addSubview(row)
        do {
            let cv = helperBanner.body
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
    }

    private func buildErrorBanner() {
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        let row = NSStackView(views: [errorLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        errorBanner.body.addSubview(row)
        do {
            let cv = errorBanner.body
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
    }

    private func buildCurveCard() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let t = NSTextField(labelWithString: "自定义温控曲线（需免密服务）")
        t.font = .systemFont(ofSize: 11, weight: .semibold)
        let reset = NativeUI.makeSmallActionButton(title: "重置", target: self, action: #selector(resetCurve))
        let head = NSStackView(views: [t, NSView(), reset])
        head.orientation = .horizontal
        stack.addArrangedSubview(head)
        head.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        curveRows.removeAll()
        for (idx, pt) in FanController.shared.curveEngine.points.prefix(4).enumerated() {
            let tempLbl = NSTextField(labelWithString: String(format: "%.0f°C", pt.tempC))
            tempLbl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            tempLbl.widthAnchor.constraint(equalToConstant: 36).isActive = true

            let st = NSStepper()
            st.minValue = 30
            st.maxValue = 100
            st.increment = 1
            st.doubleValue = pt.tempC
            st.controlSize = .mini
            st.tag = idx
            st.target = self
            st.action = #selector(curvePointChanged)

            let sl = NSSlider(value: pt.percent, minValue: 0, maxValue: 100, target: self, action: #selector(curvePointChanged))
            sl.controlSize = .mini
            sl.tag = idx

            let pctLbl = NSTextField(labelWithString: String(format: "%.0f%%", pt.percent))
            pctLbl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            pctLbl.alignment = .right
            pctLbl.widthAnchor.constraint(equalToConstant: 36).isActive = true

            let r = NSStackView(views: [tempLbl, st, sl, pctLbl])
            r.orientation = .horizontal
            r.spacing = 6
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            curveRows.append((st, tempLbl, sl, pctLbl))
        }

        curvePreviewLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        curvePreviewLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(curvePreviewLabel)

        curveBox.body.addSubview(stack)
        do {
            let cv = curveBox.body
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: cv.topAnchor),
                stack.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
    }

    @objc private func modeChanged() {
        guard let mode = FanMode(rawValue: modeSegment.selectedSegment) else { return }
        FanController.shared.applyMode(mode, fans: latestFans, currentCPUTemp: latestCPUTemp) { [weak self] ok in
            if !ok {
                self?.modeSegment.selectedSegment = FanController.shared.mode.rawValue
            }
            self?.curveBox.isHidden = (FanController.shared.mode != .custom)
        }
        curveBox.isHidden = (mode != .custom)
    }

    @objc private func restoreAutoClicked() {
        modeSegment.selectedSegment = FanMode.system.rawValue
        modeChanged()
    }

    @objc private func syncToggled() {
        FanController.shared.syncFans = (syncSwitch.state == .on)
    }

    @objc private func curvePointChanged() {
        var pts: [FanCurvePoint] = []
        for row in curveRows {
            row.tempLbl.stringValue = String(format: "%.0f°C", row.temp.doubleValue)
            row.pctLbl.stringValue = String(format: "%.0f%%", row.pct.doubleValue)
            pts.append(FanCurvePoint(tempC: row.temp.doubleValue, percent: row.pct.doubleValue))
        }
        FanController.shared.saveCurvePoints(pts)
        updateCurvePreview()
    }

    @objc private func resetCurve() {
        let def = CustomCurveEngine.defaultPoints
        FanController.shared.saveCurvePoints(def)
        for (i, pt) in def.enumerated() where i < curveRows.count {
            curveRows[i].temp.doubleValue = pt.tempC
            curveRows[i].tempLbl.stringValue = String(format: "%.0f°C", pt.tempC)
            curveRows[i].pct.doubleValue = pt.percent
            curveRows[i].pctLbl.stringValue = String(format: "%.0f%%", pt.percent)
        }
        updateCurvePreview()
    }

    private func updateCurvePreview() {
        guard let t = latestCPUTemp else {
            curvePreviewLabel.stringValue = "当前 CPU 温度不可用"
            return
        }
        let targetPct = FanController.shared.curveEngine.targetPercent(forTemp: t)
        curvePreviewLabel.stringValue = String(format: "当前 CPU %.1f°C → 曲线目标 %.0f%%", t, targetPct)
    }

    @objc private func installHelperClicked() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try HelperClient.shared.installPrivilegedHelper()
                DispatchQueue.main.async {
                    self.helperBanner.isHidden = true
                    FanController.shared.syncHeartbeat()
                }
            } catch {
                DispatchQueue.main.async {
                    if !error.localizedDescription.contains("-128") {
                        self.errorLabel.stringValue = error.localizedDescription
                        self.errorBanner.isHidden = false
                    }
                }
            }
        }
    }

    @objc private func filterChanged() {
        applySensorFilter()
    }

    public func controlTextDidChange(_ obj: Notification) {
        applySensorFilter()
    }

    private func applySensorFilter() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let groupIdx = groupPopup.indexOfSelectedItem
        let favs = AppPreferences.shared.favoriteSensorKeys

        var result = allSensors.filter { s in
            if !q.isEmpty && !s.label.lowercased().contains(q) && !s.key.lowercased().contains(q) {
                return false
            }
            switch groupIdx {
            case 1: return favs.contains(s.key)
            case 2: return s.group == .core
            case 3: return s.group == .cpu
            case 4: return s.group == .gpu
            case 5: return s.group == .chassis
            default: return true
            }
        }

        // Favorites float to top, then honor user-selected column sort or default category order.
        if let sd = tableView.sortDescriptors.first, let key = sd.key {
            let asc = sd.ascending
            result.sort { a, b in
                let fa = favs.contains(a.key)
                let fb = favs.contains(b.key)
                if fa != fb { return fa && !fb }
                if key == "celsius" {
                    if a.celsius != b.celsius { return asc ? a.celsius < b.celsius : a.celsius > b.celsius }
                    return a.label.localizedStandardCompare(b.label) == .orderedAscending
                }
                let cmp = a.label.localizedStandardCompare(b.label)
                return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
        } else {
            result.sort { a, b in
                let fa = favs.contains(a.key)
                let fb = favs.contains(b.key)
                if fa != fb { return fa && !fb }
                if a.categoryOrder != b.categoryOrder { return a.categoryOrder < b.categoryOrder }
                return a.label.localizedStandardCompare(b.label) == .orderedAscending
            }
        }

        filteredSensors = result
        sensorCountLabel.stringValue = "\(filteredSensors.count) 项"
        tableView.reloadData()
    }

    public func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        applySensorFilter()
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < filteredSensors.count else { return }
        let s = filteredSensors[row]
        let isFav = AppPreferences.shared.favoriteSensorKeys.contains(s.key)
        let favItem = menu.addItem(withTitle: isFav ? "取消收藏" : "收藏", action: #selector(toggleFavFromMenu(_:)), keyEquivalent: "")
        favItem.target = self
        favItem.representedObject = s.key
        menu.addItem(.separator())
        let copyReadout = menu.addItem(withTitle: "复制传感器读数", action: #selector(copySensorFromMenu(_:)), keyEquivalent: "")
        copyReadout.target = self
        copyReadout.representedObject = s.isComputed ? "\(s.label): \(MacStatFormat.temp(s.celsius))" : "\(s.label) [\(s.key)]: \(MacStatFormat.temp(s.celsius))"
        if !s.isComputed {
            let copyKey = menu.addItem(withTitle: "复制 SMC 键 (\(s.key))", action: #selector(copySensorFromMenu(_:)), keyEquivalent: "")
            copyKey.target = self
            copyKey.representedObject = s.key
        }
    }

    @objc private func toggleFavFromMenu(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        AppPreferences.shared.toggleFavoriteSensor(key)
        applySensorFilter()
    }

    @objc private func copySensorFromMenu(_ item: NSMenuItem) {
        guard let text = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func update(fans: [FanReading], temps: [TempSensorReading], cpuTemp: Double?) {
        latestFans = fans
        latestCPUTemp = cpuTemp
        let basis = AppPreferences.shared.fanPercentBasis
        let mode = FanController.shared.mode

        // Competing fan app detection
        let competing = SMCService.detectCompetingFanApps()
        if competing.isEmpty {
            competeBanner.isHidden = true
        } else {
            competeLabel.stringValue = "检测到 \(competing.joined(separator: "、")) 同时运行，手动调节风扇可能互相冲突。"
            competeBanner.isHidden = false
        }

        helperBanner.isHidden = HelperClient.shared.isDaemonInstalled
        if let err = FanController.shared.lastErrorMessage, !err.isEmpty {
            errorLabel.stringValue = err
            errorBanner.isHidden = false
        } else {
            errorBanner.isHidden = true
        }

        modeSegment.selectedSegment = mode.rawValue
        let scope = FanController.shared.syncFans ? "双风扇同步" : "独立控制"
        let sleepDesc = AppPreferences.shared.fanSleepPolicy == .restoreAutoOnSleep ? "睡眠时恢复自动" : "唤醒后保持"
        modeStatusLabel.stringValue = "\(mode.title) · \(scope) · \(sleepDesc)"
        basisCaptionLabel.stringValue = NativeUI.fanCaption(basis)
        basisCaptionLabel.toolTip = NativeUI.fanExplanation(basis)
        syncSwitch.state = FanController.shared.syncFans ? .on : .off
        curveBox.isHidden = (mode != .custom)
        if mode == .custom { updateCurvePreview() }

        for row in fanRows {
            if let fan = fans.first(where: { $0.index == row.fanIndex }) {
                row.isHidden = false
                row.update(reading: fan, mode: mode, basis: basis, manualPercent: FanController.shared.manualTargets[fan.index])
            } else {
                row.isHidden = true
            }
        }

        allSensors = temps
        applySensorFilter()
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredSensors.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < filteredSensors.count else { return nil }
        let s = filteredSensors[row]
        let colID = tableColumn?.identifier.rawValue ?? ""

        if colID == "fav" {
            let btn = NSButton()
            btn.isBordered = false
            let isFav = AppPreferences.shared.favoriteSensorKeys.contains(s.key)
            btn.image = NSImage(systemSymbolName: isFav ? "star.fill" : "star", accessibilityDescription: isFav ? "取消收藏" : "收藏")?
                .withSymbolConfiguration(.init(pointSize: 10.5, weight: .regular))
            btn.contentTintColor = isFav ? .systemYellow : .tertiaryLabelColor
            btn.identifier = NSUserInterfaceItemIdentifier(s.key)
            btn.target = self
            btn.action = #selector(starClicked(_:))
            return btn
        }

        if colID == "val" {
            let id = NSUserInterfaceItemIdentifier("valCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
                let cv = NSTableCellView()
                cv.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.alignment = .right
                tf.lineBreakMode = .byClipping // NEVER truncate °C!
                tf.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                tf.setContentCompressionResistancePriority(.required, for: .horizontal)
                tf.setContentHuggingPriority(.required, for: .horizontal)
                tf.translatesAutoresizingMaskIntoConstraints = false
                cv.addSubview(tf)
                cv.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 2),
                    tf.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: cv.centerYAnchor)
                ])
                return cv
            }()
            if let tf = cell.textField {
                let tag = NativeUI.tempStatusTag(s.celsius)
                tf.stringValue = tag == nil ? MacStatFormat.temp(s.celsius) : "▲ \(MacStatFormat.temp(s.celsius))"
                tf.textColor = NativeUI.tempStatusColor(s.celsius)
                tf.toolTip = "\(sourceNote(for: s)): \(MacStatFormat.temp(s.celsius))"
            }
            return cell
        }

        let id = NSUserInterfaceItemIdentifier("nameCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let cv = NSTableCellView()
            cv.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.alignment = .left
            tf.lineBreakMode = .byTruncatingMiddle
            tf.font = .systemFont(ofSize: 11.5)
            tf.textColor = .labelColor
            tf.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(tf)
            cv.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 2),
                tf.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: cv.centerYAnchor)
            ])
            return cv
        }()
        if let tf = cell.textField {
            tf.stringValue = s.label
            tf.toolTip = sourceNote(for: s)
        }
        return cell
    }

    /// Tooltip text: the SMC key for hardware sensors, the source count for derived averages.
    private func sourceNote(for s: TempSensorReading) -> String {
        guard s.isComputed else { return "\(s.label) (SMC: \(s.key))" }
        let count = allSensors.filter { $0.group == s.group && !$0.isComputed }.count
        return "\(s.label)（由 \(count) 个核心计算）"
    }

    @objc private func starClicked(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        AppPreferences.shared.toggleFavoriteSensor(key)
        applySensorFilter()
    }
}
