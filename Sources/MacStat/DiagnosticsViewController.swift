import AppKit
import MacStatCore

public final class DiagnosticsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    public var onExportSnapshot: (() -> Void)?

    private let recordSwitch = NSSwitch()
    public let chartView = TimelineChartView()

    // Selected point KPI header
    private let timeLabel = NSTextField(labelWithString: "等待采样…")
    private let pressureLabel = NSTextField(labelWithString: "")
    private let kpiRow = NSStackView()
    private let cpuValLabel = NSTextField(labelWithString: "—")
    private let gpuValLabel = NSTextField(labelWithString: "—")
    private let tempValLabel = NSTextField(labelWithString: "—")
    private let fanValLabel = NSTextField(labelWithString: "—")

    // Process list
    private let sortSegment = NSSegmentedControl(labels: ["按 CPU", "按内存"], trackingMode: .selectOne, target: nil, action: nil)
    private let emptyProcLabel = NSTextField(labelWithString: "暂无进程采样")
    private let procScroll = NSScrollView()
    private let procTable = NSTableView()
    private var procTableHeight: NSLayoutConstraint!
    private var displayedProcs: [ProcessSample] = []

    private let alertLogLabel = NSTextField(wrappingLabelWithString: "暂无告警记录")
    private let rowHeight: CGFloat = 28

    public override func loadView() {
        let stack = NSStackView()
        view = NativeUI.scrolling(stack, gap: 12)

        // Top controls
        recordSwitch.controlSize = .small
        recordSwitch.state = AppPreferences.shared.timelineHistoryEnabled ? .on : .off
        recordSwitch.target = self
        recordSwitch.action = #selector(recordToggled)
        let recLbl = NSTextField(labelWithString: "记录近 5 分钟趋势")
        recLbl.font = .systemFont(ofSize: 11, weight: .medium)

        let clearBtn = NativeUI.makeSmallActionButton(title: "清除", target: self, action: #selector(clearClicked))
        let exportBtn = NativeUI.makeSmallActionButton(title: "导出快照…", target: self, action: #selector(exportClicked))

        let topRow = NSStackView(views: [recordSwitch, recLbl, NSView(), clearBtn, exportBtn])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        stack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Legend checkboxes
        let c1 = makeLegendCheck("CPU", color: .systemBlue, action: #selector(legendToggled(_:)), tag: 0)
        let c2 = makeLegendCheck("GPU", color: .systemTeal, action: #selector(legendToggled(_:)), tag: 1)
        let c3 = makeLegendCheck("温度", color: .systemOrange, action: #selector(legendToggled(_:)), tag: 2)
        let c4 = makeLegendCheck("风扇", color: .secondaryLabelColor, action: #selector(legendToggled(_:)), tag: 3)
        let legendRow = NSStackView(views: [c1, c2, c3, c4, NSView()])
        legendRow.orientation = .horizontal
        legendRow.spacing = 8
        stack.addArrangedSubview(legendRow)
        legendRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Interactive timeline chart wrapped in native grouped card
        let chartCard = NativeUI.makeCardBox()
        chartView.translatesAutoresizingMaskIntoConstraints = false
        chartView.heightAnchor.constraint(equalToConstant: 148).isActive = true
        chartView.onSelectIndex = { [weak self] idx in
            self?.updateSelection(index: idx)
        }
        chartCard.body.addSubview(chartView)
        do {
            let cv = chartCard.body
            NSLayoutConstraint.activate([
                chartView.topAnchor.constraint(equalTo: cv.topAnchor),
                chartView.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                chartView.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                chartView.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
        stack.addArrangedSubview(chartCard)
        chartCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Selected point details (structured KPI + transparent App-icon list)
        let detailBox = NativeUI.makeCardBox()

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .labelColor
        pressureLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        pressureLabel.isHidden = true
        let headRow = NSStackView(views: [timeLabel, NSView(), pressureLabel])
        headRow.orientation = .horizontal
        headRow.alignment = .centerY

        kpiRow.orientation = .horizontal
        kpiRow.distribution = .fillEqually
        kpiRow.alignment = .top
        kpiRow.spacing = 8
        kpiRow.addArrangedSubview(makeKPIColumn(title: "CPU", valueLabel: cpuValLabel))
        kpiRow.addArrangedSubview(makeKPIColumn(title: "GPU", valueLabel: gpuValLabel))
        kpiRow.addArrangedSubview(makeKPIColumn(title: "温度", valueLabel: tempValLabel))
        kpiRow.addArrangedSubview(makeKPIColumn(title: "风扇", valueLabel: fanValLabel))

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        let procTitle = NSTextField(labelWithString: "高占用进程")
        procTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        procTitle.textColor = .secondaryLabelColor

        sortSegment.controlSize = .small
        sortSegment.selectedSegment = 0
        sortSegment.target = self
        sortSegment.action = #selector(sortModeChanged)
        NativeUI.applyCapsuleShape(sortSegment)

        let procHeader = NSStackView(views: [procTitle, NSView(), sortSegment])
        procHeader.orientation = .horizontal
        procHeader.alignment = .centerY

        emptyProcLabel.font = .systemFont(ofSize: 11.5)
        emptyProcLabel.textColor = .secondaryLabelColor
        emptyProcLabel.isHidden = true

        procScroll.hasVerticalScroller = false
        procScroll.borderType = .noBorder
        procScroll.drawsBackground = false
        procScroll.automaticallyAdjustsContentInsets = false
        procTableHeight = procScroll.heightAnchor.constraint(equalToConstant: 0)
        procTableHeight.isActive = true

        let nCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pName"))
        nCol.width = 230
        nCol.minWidth = 140
        let cCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pCPU"))
        cCol.width = 62
        cCol.minWidth = 56
        cCol.maxWidth = 70
        cCol.resizingMask = []
        let mCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pMem"))
        mCol.width = 68
        mCol.minWidth = 60
        mCol.maxWidth = 78
        mCol.resizingMask = []

        procTable.addTableColumn(nCol)
        procTable.addTableColumn(cCol)
        procTable.addTableColumn(mCol)
        procTable.headerView = nil
        procTable.backgroundColor = .clear
        procTable.usesAlternatingRowBackgroundColors = false
        procTable.gridStyleMask = .solidHorizontalGridLineMask
        procTable.gridColor = .separatorColor
        procTable.rowHeight = rowHeight
        procTable.intercellSpacing = NSSize(width: 0, height: 0)
        procTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        procTable.selectionHighlightStyle = .regular

        let procMenu = NSMenu()
        procMenu.delegate = self
        procTable.menu = procMenu
        procTable.dataSource = self
        procTable.delegate = self
        procScroll.documentView = procTable

        let detailCol = NSStackView(views: [headRow, kpiRow, sep, procHeader, emptyProcLabel, procScroll])
        detailCol.orientation = .vertical
        detailCol.alignment = .leading
        detailCol.spacing = 8
        detailCol.setCustomSpacing(10, after: kpiRow)
        detailCol.setCustomSpacing(6, after: procHeader)
        detailCol.translatesAutoresizingMaskIntoConstraints = false
        detailBox.body.addSubview(detailCol)
        do {
            let cv = detailBox.body
            NSLayoutConstraint.activate([
                detailCol.topAnchor.constraint(equalTo: cv.topAnchor),
                detailCol.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                detailCol.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                detailCol.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                headRow.widthAnchor.constraint(equalTo: detailCol.widthAnchor),
                kpiRow.widthAnchor.constraint(equalTo: detailCol.widthAnchor),
                sep.widthAnchor.constraint(equalTo: detailCol.widthAnchor),
                procHeader.widthAnchor.constraint(equalTo: detailCol.widthAnchor),
                procScroll.widthAnchor.constraint(equalTo: detailCol.widthAnchor)
            ])
        }
        stack.addArrangedSubview(detailBox)
        detailBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Recent alerts log
        let alertTitle = NativeUI.makeSectionTitle("近期告警")
        stack.addArrangedSubview(alertTitle)
        let alertBox = NativeUI.makeCardBox()
        alertLogLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        alertLogLabel.textColor = .secondaryLabelColor
        alertLogLabel.translatesAutoresizingMaskIntoConstraints = false
        alertBox.body.addSubview(alertLogLabel)
        do {
            let cv = alertBox.body
            NSLayoutConstraint.activate([
                alertLogLabel.topAnchor.constraint(equalTo: cv.topAnchor),
                alertLogLabel.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                alertLogLabel.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                alertLogLabel.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
        stack.addArrangedSubview(alertBox)
        alertBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func makeKPIColumn(title: String, valueLabel: NSTextField) -> NSStackView {
        let cap = NSTextField(labelWithString: title)
        cap.font = .systemFont(ofSize: 10.5, weight: .medium)
        cap.textColor = .secondaryLabelColor
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        valueLabel.textColor = .labelColor
        let col = NSStackView(views: [cap, valueLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        return col
    }

    private func makeLegendCheck(_ title: String, color: NSColor, action: Selector, tag: Int) -> NSButton {
        let cb = NSButton(checkboxWithTitle: title, target: self, action: action)
        cb.state = .on
        cb.tag = tag
        cb.controlSize = .small
        cb.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: color
        ])
        return cb
    }

    @objc private func recordToggled() {
        AppPreferences.shared.timelineHistoryEnabled = (recordSwitch.state == .on)
    }

    @objc private func clearClicked() {
        TimelineHistoryStore.shared.clear()
        refresh()
    }

    @objc private func exportClicked() {
        onExportSnapshot?()
    }

    @objc private func legendToggled(_ sender: NSButton) {
        let on = (sender.state == .on)
        switch sender.tag {
        case 0: chartView.showCPU = on
        case 1: chartView.showGPU = on
        case 2: chartView.showTemp = on
        case 3: chartView.showFan = on
        default: break
        }
    }

    @objc private func sortModeChanged() {
        sortDisplayedProcs()
        procTable.reloadData()
    }

    public func refresh() {
        recordSwitch.state = AppPreferences.shared.timelineHistoryEnabled ? .on : .off
        // Only hand new data to the chart when the history actually changed: every assignment
        // copies up to 300 points and triggers a full redraw.
        let revision = TimelineHistoryStore.shared.currentRevision
        if revision != shownRevision {
            shownRevision = revision
            let pts = TimelineHistoryStore.shared.pointsSnapshot()
            chartView.points = pts
            if chartView.selectedIndex == nil, !pts.isEmpty {
                chartView.selectLatest()
            } else {
                updateSelection(index: chartView.selectedIndex)
            }
        }

        let events = AlertEngine.shared.recentEvents
        let text: String
        if events.isEmpty {
            text = "暂无告警记录"
        } else {
            text = events.prefix(4).map {
                "\(clockFormatter.string(from: $0.timestamp)) [\($0.isRecovery ? "恢复" : "告警")] \($0.message)"
            }.joined(separator: "\n")
        }
        if alertLogLabel.stringValue != text { alertLogLabel.stringValue = text }
    }

    private var shownRevision: UInt64?

    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func updateSelection(index: Int?) {
        let pts = chartView.points
        guard let i = index, i >= 0, i < pts.count else {
            timeLabel.font = .systemFont(ofSize: 12, weight: .regular)
            timeLabel.textColor = .secondaryLabelColor
            timeLabel.stringValue = pts.isEmpty
                ? "等待采样。点击图表可查看对应时刻的数据。"
                : "点击图表或用左右方向键选择时间点。"
            pressureLabel.isHidden = true
            cpuValLabel.stringValue = "—"
            gpuValLabel.stringValue = "—"
            tempValLabel.stringValue = "—"
            tempValLabel.textColor = .labelColor
            fanValLabel.stringValue = "—"
            displayedProcs = []
            reloadProcessList()
            return
        }

        let p = pts[i]
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .labelColor
        timeLabel.stringValue = clockFormatter.string(from: p.timestamp)

        pressureLabel.isHidden = false
        if p.memoryPressure >= 4 {
            pressureLabel.stringValue = "内存压力 严重"
            pressureLabel.textColor = .systemRed
        } else if p.memoryPressure >= 2 {
            pressureLabel.stringValue = "内存压力 偏高"
            pressureLabel.textColor = .systemOrange
        } else {
            pressureLabel.stringValue = "内存压力 正常"
            pressureLabel.textColor = .systemGreen
        }

        cpuValLabel.stringValue = String(format: "%.0f%%", p.cpuPercent)
        gpuValLabel.stringValue = String(format: "%.0f%%", p.gpuPercent)
        tempValLabel.stringValue = MacStatFormat.temp(p.cpuTemp)
        tempValLabel.textColor = NativeUI.tempStatusColor(p.cpuTemp)
        fanValLabel.stringValue = String(format: "%.0f%%", p.fanPercent)

        displayedProcs = p.topProcesses
        sortDisplayedProcs()
        reloadProcessList()
    }

    private func reloadProcessList() {
        let isEmpty = displayedProcs.isEmpty
        emptyProcLabel.isHidden = !isEmpty
        procScroll.isHidden = isEmpty
        procTableHeight.constant = isEmpty ? 0 : CGFloat(displayedProcs.count) * rowHeight
        procTable.reloadData()
    }

    private func sortDisplayedProcs() {
        if sortSegment.selectedSegment == 1 {
            displayedProcs.sort { $0.memoryMB > $1.memoryMB }
        } else {
            displayedProcs.sort {
                if abs($0.cpuPercent - $1.cpuPercent) > 0.05 {
                    return $0.cpuPercent > $1.cpuPercent
                }
                return $0.memoryMB > $1.memoryMB
            }
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = procTable.clickedRow
        guard row >= 0, row < displayedProcs.count else { return }
        let p = displayedProcs[row]
        let copyName = menu.addItem(withTitle: "复制进程名", action: #selector(copyProcText(_:)), keyEquivalent: "")
        copyName.target = self
        copyName.representedObject = p.name
        let copyPID = menu.addItem(withTitle: "复制 PID (\(p.pid))", action: #selector(copyProcText(_:)), keyEquivalent: "")
        copyPID.target = self
        copyPID.representedObject = "\(p.pid)"
        menu.addItem(.separator())
        let copySummary = menu.addItem(withTitle: "复制进程摘要", action: #selector(copyProcText(_:)), keyEquivalent: "")
        copySummary.target = self
        copySummary.representedObject = String(format: "%@ (PID %d) · CPU %.1f%% · %.0f MB", p.name, p.pid, p.cpuPercent, p.memoryMB)
    }

    @objc private func copyProcText(_ item: NSMenuItem) {
        guard let text = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        displayedProcs.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < displayedProcs.count else { return nil }
        let p = displayedProcs[row]
        let cid = tableColumn?.identifier.rawValue ?? ""

        if cid == "pName" {
            let id = NSUserInterfaceItemIdentifier("pNameCell")
            let cv = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
                let cell = NSTableCellView()
                cell.identifier = id
                let iv = NSImageView()
                iv.imageScaling = .scaleProportionallyDown
                iv.translatesAutoresizingMaskIntoConstraints = false
                let tf = NSTextField(labelWithString: "")
                tf.lineBreakMode = .byTruncatingMiddle
                tf.font = .systemFont(ofSize: 12)
                tf.textColor = .labelColor
                tf.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(iv)
                cell.addSubview(tf)
                cell.imageView = iv
                cell.textField = tf
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 16),
                    iv.heightAnchor.constraint(equalToConstant: 16),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 7),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
                return cell
            }()
            if let appIcon = NSRunningApplication(processIdentifier: p.pid)?.icon {
                cv.imageView?.image = appIcon
                cv.imageView?.contentTintColor = nil
            } else {
                cv.imageView?.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
                cv.imageView?.contentTintColor = .secondaryLabelColor
            }
            cv.textField?.stringValue = p.name
            cv.textField?.toolTip = "\(p.name) (PID \(p.pid))"
            return cv
        }

        let isCPU = (cid == "pCPU")
        let id = NSUserInterfaceItemIdentifier(isCPU ? "pCPUCell" : "pMemCell")
        let cv = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byClipping
            tf.alignment = .right
            tf.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: isCPU ? .medium : .regular)
            tf.textColor = isCPU ? .labelColor : .secondaryLabelColor
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: isCPU ? -4 : 0),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }()
        cv.textField?.stringValue = isCPU ? String(format: "%.1f%%", p.cpuPercent) : String(format: "%.0f MB", p.memoryMB)
        return cv
    }
}
