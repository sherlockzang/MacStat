import AppKit
import UniformTypeIdentifiers
import MacStatCore

@MainActor
public final class SnapshotWindowController: NSWindowController, NSWindowDelegate {
    private var options = SnapshotOptions()
    private let previewTextView = NSTextView()

    private let cbSystem = NSButton(checkboxWithTitle: "系统与当前状态", target: nil, action: nil)
    private let cbTimeline = NSButton(checkboxWithTitle: "近期趋势摘要", target: nil, action: nil)
    private let cbProcesses = NSButton(checkboxWithTitle: "同期高占用进程", target: nil, action: nil)
    private let cbNetwork = NSButton(checkboxWithTitle: "网络信息", target: nil, action: nil)
    private let cbSensors = NSButton(checkboxWithTitle: "温度传感器", target: nil, action: nil)
    private let cbAlerts = NSButton(checkboxWithTitle: "近期告警记录", target: nil, action: nil)
    private let cbRedact = NSButton(checkboxWithTitle: "默认脱敏进程名、IP 与 DNS 地址", target: nil, action: nil)

    private let snapshot: SystemSnapshot
    private let sensors: [TempSensorReading]
    private let timeline: [TimelinePoint]
    private let processes: [ProcessSample]
    private let alerts: [AlertEvent]
    private let networkDetails: NetworkDetails?
    private let chartPNGProvider: () -> Data?

    public var onWindowClosed: (() -> Void)?

    public init(
        snapshot: SystemSnapshot,
        sensors: [TempSensorReading],
        timeline: [TimelinePoint],
        processes: [ProcessSample],
        alerts: [AlertEvent],
        networkDetails: NetworkDetails?,
        chartPNGProvider: @escaping () -> Data?
    ) {
        self.snapshot = snapshot
        self.sensors = sensors
        self.timeline = timeline
        self.processes = processes
        self.alerts = alerts
        self.networkDetails = networkDetails
        self.chartPNGProvider = chartPNGProvider

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "导出问题诊断快照（仅本地保存）"
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        let root = NSView(frame: win.contentLayoutRect)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        for cb in [cbSystem, cbTimeline, cbProcesses, cbNetwork, cbSensors, cbAlerts, cbRedact] {
            cb.state = .on
            cb.target = self
            cb.action = #selector(optionChanged)
        }

        let r1 = NSStackView(views: [cbSystem, cbTimeline, cbProcesses])
        let r2 = NSStackView(views: [cbNetwork, cbSensors, cbAlerts])
        r1.spacing = 12
        r2.spacing = 12
        let cbCard = GroupSurface(side: 14, vertical: 10)
        let cbCol = NSStackView(views: [r1, r2, cbRedact])
        cbCol.orientation = .vertical
        cbCol.alignment = .leading
        cbCol.spacing = 8
        cbCol.translatesAutoresizingMaskIntoConstraints = false
        cbCard.body.addSubview(cbCol)
        NSLayoutConstraint.activate([
            cbCol.topAnchor.constraint(equalTo: cbCard.body.topAnchor),
            cbCol.bottomAnchor.constraint(equalTo: cbCard.body.bottomAnchor),
            cbCol.leadingAnchor.constraint(equalTo: cbCard.body.leadingAnchor),
            cbCol.trailingAnchor.constraint(equalTo: cbCard.body.trailingAnchor)
        ])
        stack.addArrangedSubview(cbCard)
        cbCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        previewTextView.isEditable = false
        previewTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        previewTextView.autoresizingMask = [.width]
        scroll.documentView = previewTextView
        stack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true

        let mdBtn = NSButton(title: "导出 Markdown…", target: self, action: #selector(exportMD))
        mdBtn.bezelStyle = .push
        mdBtn.keyEquivalent = "\r"
        NativeUI.applyCapsuleShape(mdBtn)
        let jsonBtn = NSButton(title: "导出 JSON…", target: self, action: #selector(exportJSON))
        NativeUI.applyCapsuleShape(jsonBtn)
        let pngBtn = NSButton(title: "仅导出趋势图 PNG…", target: self, action: #selector(exportPNG))
        NativeUI.applyCapsuleShape(pngBtn)
        let btns = NSStackView(views: [NSView(), pngBtn, jsonBtn, mdBtn])
        btns.orientation = .horizontal
        btns.spacing = 8
        stack.addArrangedSubview(btns)
        btns.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12)
        ])

        win.contentView = root
        refreshPreview()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func windowWillClose(_ notification: Notification) {
        onWindowClosed?()
    }

    @objc private func optionChanged() {
        options.includeSystemInfo = (cbSystem.state == .on)
        options.includeTimelineSummary = (cbTimeline.state == .on)
        options.includeProcesses = (cbProcesses.state == .on)
        options.includeNetwork = (cbNetwork.state == .on)
        options.includeSensors = (cbSensors.state == .on)
        options.includeAlerts = (cbAlerts.state == .on)
        options.redactSensitive = (cbRedact.state == .on)
        refreshPreview()
    }

    private func refreshPreview() {
        previewTextView.string = SnapshotExporter.generateMarkdown(
            snapshot: snapshot,
            sensors: sensors,
            timeline: timeline,
            processes: processes,
            alerts: alerts,
            networkDetails: networkDetails,
            options: options
        )
    }

    @objc private func exportMD() {
        saveText(content: previewTextView.string, defaultName: "MacStat-Snapshot.md", type: .plainText)
    }

    @objc private func exportJSON() {
        let json = SnapshotExporter.generateJSON(
            snapshot: snapshot,
            sensors: sensors,
            timeline: timeline,
            processes: processes,
            alerts: alerts,
            networkDetails: networkDetails,
            options: options
        )
        saveText(content: json, defaultName: "MacStat-Snapshot.json", type: .json)
    }

    @objc private func exportPNG() {
        guard let png = chartPNGProvider() else {
            let a = NSAlert()
            a.messageText = "暂无趋势图可导出"
            a.informativeText = "请先在“诊断”页记录少量数据后再导出图片。"
            a.addButton(withTitle: "好")
            a.runModal()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacStat-Timeline.png"
        panel.allowedContentTypes = [.png]
        if panel.runModal() == .OK, let url = panel.url {
            try? png.write(to: url)
        }
    }

    private func saveText(content: String, defaultName: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [type]
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
