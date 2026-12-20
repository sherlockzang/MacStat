import AppKit
import MacStatCore

public final class DiagnosticsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    public var onExportSnapshot: (() -> Void)?

    private let recordSwitch = NSSwitch()
    public let chartView = TimelineChartView()
    private let selectedSummaryLabel = NSTextField(wrappingLabelWithString: "点击或拖动时间轴查看该时刻相关指标与高占用进程。")
    private let procTable = NSTableView()
    private let alertLogLabel = NSTextField(wrappingLabelWithString: "暂无告警记录")
    private var displayedProcs: [ProcessSample] = []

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

        // Interactive timeline chart
        chartView.heightAnchor.constraint(equalToConstant: 148).isActive = true
        chartView.onSelectIndex = { [weak self] idx in
            self?.updateSelection(index: idx)
        }
        stack.addArrangedSubview(chartView)
        chartView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Selected point details
        let detailBox = NativeUI.makeCardBox()
        selectedSummaryLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        selectedSummaryLabel.textColor = .labelColor

        let noteLbl = NSTextField(labelWithString: "资源占用较高的进程")
        noteLbl.font = .systemFont(ofSize: 11)
        noteLbl.textColor = .secondaryLabelColor

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        procTable.backgroundColor = .clear
        scroll.heightAnchor.constraint(equalToConstant: 132).isActive = true

        let nCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pName"))
        nCol.title = "进程"
        nCol.width = 210
        let cCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pCPU"))
        cCol.title = "CPU"
        cCol.width = 62
        cCol.resizingMask = []
        let mCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pMem"))
        mCol.title = "内存"
        mCol.width = 72
        mCol.resizingMask = []
        procTable.addTableColumn(nCol)
        procTable.addTableColumn(cCol)
        procTable.addTableColumn(mCol)
        procTable.rowHeight = 24
        procTable.usesAlternatingRowBackgroundColors = true
        procTable.selectionHighlightStyle = .none
        procTable.dataSource = self
        procTable.delegate = self
        scroll.documentView = procTable

        let detailCol = NSStackView(views: [selectedSummaryLabel, noteLbl, scroll])
        detailCol.orientation = .vertical
        detailCol.alignment = .leading
        detailCol.spacing = 4
        detailCol.translatesAutoresizingMaskIntoConstraints = false
        detailBox.body.addSubview(detailCol)
        do {
            let cv = detailBox.body
            NSLayoutConstraint.activate([
                detailCol.topAnchor.constraint(equalTo: cv.topAnchor),
                detailCol.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                detailCol.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                detailCol.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                scroll.widthAnchor.constraint(equalTo: detailCol.widthAnchor)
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

        selectedSummaryLabel.widthAnchor.constraint(equalTo: detailCol.widthAnchor).isActive = true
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

    public func refresh() {
        recordSwitch.state = AppPreferences.shared.timelineHistoryEnabled ? .on : .off
        let pts = TimelineHistoryStore.shared.pointsSnapshot()
        chartView.points = pts
        if chartView.selectedIndex == nil, !pts.isEmpty {
            chartView.selectLatest()
        } else {
            updateSelection(index: chartView.selectedIndex)
        }

        let events = AlertEngine.shared.recentEvents
        if events.isEmpty {
            alertLogLabel.stringValue = "暂无告警记录"
        } else {
            let tf = DateFormatter()
            tf.dateFormat = "HH:mm:ss"
            alertLogLabel.stringValue = events.prefix(4).map {
                "\(tf.string(from: $0.timestamp)) [\($0.isRecovery ? "恢复" : "告警")] \($0.message)"
            }.joined(separator: "\n")
        }
    }

    private func updateSelection(index: Int?) {
        let pts = chartView.points
        guard let i = index, i >= 0, i < pts.count else {
            selectedSummaryLabel.stringValue = pts.isEmpty ? "等待采样。点击图表可查看对应时刻的数据。" : "点击或用左右方向键选择时间点。"
            displayedProcs = []
            procTable.reloadData()
            return
        }
        let p = pts[i]
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm:ss"
        let pressureTxt = p.memoryPressure >= 4 ? "严重" : (p.memoryPressure >= 2 ? "偏高" : "正常")
        selectedSummaryLabel.stringValue = String(format: "%@ · CPU %.0f%% · GPU %.0f%% · 温度 %@ · 风扇 %.0f%% · 压力 %@",
                                                  tf.string(from: p.timestamp), p.cpuPercent, p.gpuPercent,
                                                  MacStatFormat.temp(p.cpuTemp), p.fanPercent, pressureTxt)
        displayedProcs = p.topProcesses
        procTable.reloadData()
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        displayedProcs.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < displayedProcs.count else { return nil }
        let p = displayedProcs[row]
        let cid = tableColumn?.identifier.rawValue ?? ""
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = cid == "pName" ? .byTruncatingMiddle : .byClipping
        if cid == "pName" {
            tf.stringValue = p.name
            tf.font = .systemFont(ofSize: 11)
            tf.toolTip = "\(p.name) (PID \(p.pid))"
        } else if cid == "pCPU" {
            tf.stringValue = String(format: "%.1f%%", p.cpuPercent)
            tf.alignment = .right
            tf.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        } else {
            tf.stringValue = String(format: "%.0f MB", p.memoryMB)
            tf.alignment = .right
            tf.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            tf.textColor = .secondaryLabelColor
        }
        return tf
    }
}
