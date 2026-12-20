import AppKit
import MacStatCore

public final class OverviewViewController: NSViewController, NSMenuDelegate {
    public var onOpenFanTab: (() -> Void)?
    public var onRequestRefresh: (() -> Void)?
    public var onToggleStateChanged: (() -> Void)?
    public var onOpenQuickActionsSettings: (() -> Void)?

    private let mainStack = NSStackView()

    // Alert banner
    private let alertBox = NativeUI.makeBannerBox(tint: .systemOrange)
    private let alertLabel = NSTextField(wrappingLabelWithString: "")
    private var currentAlertKind: AlertKind?

    // CPU
    private let cpuLoad = NSTextField(labelWithString: "—")
    private let cpuTempLabel = NSTextField(labelWithString: "--°C")
    private let cpuChipLabel = NSTextField(labelWithString: "Apple Silicon")
    private let cpuChart = SparklineView()
    private let cpuLegendLabel = NSTextField(labelWithString: "用户 0% · 系统 0% · 闲置 100%")

    // GPU
    private let gpuCoresLabel = NSTextField(labelWithString: "—")
    private let gpuHeadlineLabel = NSTextField(labelWithString: "利用率 0%")
    private let gpuChart = SparklineView()
    private let gpuLegendLabel = NSTextField(labelWithString: "渲染 0% · Tiler 0%")

    // RAM
    private let ramPressureBadge = NSTextField(labelWithString: "正常")
    private let ramUsageLabel = NSTextField(labelWithString: "可用 -- / --")
    private let ramProgress = NativeUI.makeLinearProgress()
    private let ramUsedLabel = NSTextField(labelWithString: "已用 --")

    // Disk
    private let diskTitleLabel = NSTextField(labelWithString: "Macintosh HD")
    private let diskTempLabel = NSTextField(labelWithString: "--°C")
    private let diskUsageLabel = NSTextField(labelWithString: "可用 -- / --")
    private let diskProgress = NativeUI.makeLinearProgress()
    private let diskIOLabel = NSTextField(labelWithString: "R 0 B/s · W 0 B/s")
    private let diskDisclosure = NSButton()
    private let diskDetailLabel = NSTextField(wrappingLabelWithString: "")
    private var diskExpanded = false

    // Battery
    private let batteryCard = NativeUI.makeCardBox()
    private let batteryStatusLabel = NSTextField(labelWithString: "—")
    private let batteryMainLabel = NSTextField(labelWithString: "--%")
    private let batteryPowerLabel = NSTextField(labelWithString: "功率 不可用")
    private let batteryHealthLabel = NSTextField(labelWithString: "健康度 不可用 · 循环 —")
    private let batteryDisclosure = NSButton()
    private let batteryDetailLabel = NSTextField(wrappingLabelWithString: "")
    private var batteryExpanded = false

    // Fan
    private let fanModeLabel = NSTextField(labelWithString: "系统自动")
    private let fanRPMLabel = NSTextField(labelWithString: "左 0 · 右 0 RPM")
    private let fanBasisLabel = NSTextField(labelWithString: "")

    // Network
    private let netIfaceLabel = NSTextField(labelWithString: "en0")
    private let netSpeedLabel = NSTextField(labelWithString: "↓ 0 B/s  ↑ 0 B/s")
    private let netDisclosure = NSButton()
    private let netDetailBox = NSStackView()
    private let netDetailText = NSTextField(wrappingLabelWithString: "")
    private let diagTargetPopup = NSPopUpButton()
    private let diagRunButton = NSButton()
    private let diagResultLabel = NSTextField(wrappingLabelWithString: "")
    private var netExpanded = false
    private var latestSnapshot: SystemSnapshot?
    private var latestGateway: String?

    // Quick actions
    private let quickStack = NSStackView()
    private var quickButtons: [QuickToggleID: NSButton] = [:]

    var hasDetailState: Bool {
        isViewLoaded && (diskExpanded || batteryExpanded || netExpanded || !diagRunButton.isEnabled ||
            diagTargetPopup.indexOfSelectedItem > 0 || !diagResultLabel.stringValue.hasPrefix("默认不自动探测"))
    }

    private func attachCopyMenu(to view: NSView, tag: Int) {
        let menu = NSMenu()
        menu.delegate = self
        menu.identifier = NSUserInterfaceItemIdentifier("overviewCopy.\(tag)")
        view.menu = menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard let raw = menu.identifier?.rawValue,
              raw.hasPrefix("overviewCopy."),
              let tag = Int(raw.dropFirst("overviewCopy.".count)),
              let snap = latestSnapshot else {
            return
        }
        menu.removeAllItems()
        let text: String
        let label: String
        switch tag {
        case 0:
            label = "复制 CPU 状态"
            text = String(format: "%@ · %.0f%% · %@", snap.cpu.chipName, snap.cpu.userPercent + snap.cpu.systemPercent, MacStatFormat.temp(snap.cpu.temperature))
        case 1:
            label = "复制 GPU 状态"
            text = String(format: "GPU %d 核 · %.0f%% (渲染 %.0f%% / Tiler %.0f%%)", snap.gpu.coreCount, snap.gpu.devicePercent, snap.gpu.rendererPercent, snap.gpu.tilerPercent)
        case 2:
            label = "复制内存状态"
            text = "可用 \(MacStatFormat.ramGB(snap.ram.availableBytes)) / \(MacStatFormat.ramGB(snap.ram.totalBytes)) · 压力 \(snap.memoryPressure.title)"
        case 3:
            label = "复制磁盘状态"
            let availG = Double(snap.disk.availableBytes) / 1_000_000_000
            let totalG = Double(snap.disk.totalBytes) / 1_000_000_000
            text = String(format: "%@ · 可用 %.0f / %.0f GB · %@", snap.disk.volumeName, availG, totalG, MacStatFormat.temp(snap.disk.temperature))
        case 4:
            label = "复制电池状态"
            text = "电池 \(snap.battery.percent)% · \(snap.battery.statusDescription)"
        case 5:
            label = "复制风扇状态"
            text = fanRPMLabel.stringValue.replacingOccurrences(of: "\n", with: " / ")
        case 6:
            label = "复制 IP 地址"
            text = snap.network.ipAddress
        default:
            return
        }
        let item = menu.addItem(withTitle: label, action: #selector(copyCardText(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = text
    }

    @objc private func copyCardText(_ item: NSMenuItem) {
        guard let text = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public override func loadView() {
        let scroll = NativeUI.scrolling(mainStack)
        buildAlertBanner()
        addFullWidth(alertBox)
        alertBox.isHidden = true

        // CPU + GPU row
        let cpuCard = buildCPUCard()
        let gpuCard = buildGPUCard()
        attachCopyMenu(to: cpuCard, tag: 0)
        attachCopyMenu(to: gpuCard, tag: 1)
        addFullWidth(makeTwoCol(cpuCard, gpuCard))

        // RAM + Disk row
        let ramCard = buildRAMCard()
        let diskCard = buildDiskCard()
        attachCopyMenu(to: ramCard, tag: 2)
        attachCopyMenu(to: diskCard, tag: 3)
        addFullWidth(makeTwoCol(ramCard, diskCard))

        // Battery card
        buildBatteryCard()
        attachCopyMenu(to: batteryCard, tag: 4)
        addFullWidth(batteryCard)

        // Fan + Network row
        let fanCard = buildFanCard()
        let netCard = buildNetCard()
        attachCopyMenu(to: fanCard, tag: 5)
        attachCopyMenu(to: netCard, tag: 6)
        addFullWidth(makeTwoCol(fanCard, netCard))

        // Network detail expandable box (full width so DNS & diagnostics breathe!)
        buildNetDetailSection()
        addFullWidth(netDetailBox)
        netDetailBox.isHidden = true

        // Quick Actions header + row
        let qaHeader = NSStackView()
        qaHeader.orientation = .horizontal
        qaHeader.alignment = .centerY
        let qaTitle = NativeUI.makeSectionTitle("快捷操作")
        let customizeBtn = NSButton(title: "编辑…", target: self, action: #selector(openQuickSettings))
        customizeBtn.isBordered = false
        customizeBtn.font = .systemFont(ofSize: 11)
        customizeBtn.contentTintColor = .controlAccentColor
        qaHeader.addArrangedSubview(qaTitle)
        qaHeader.addArrangedSubview(NSView())
        qaHeader.addArrangedSubview(customizeBtn)
        addFullWidth(qaHeader)

        quickStack.orientation = .vertical
        quickStack.alignment = .leading
        quickStack.spacing = 6
        addFullWidth(quickStack)
        rebuildQuickActions()

        self.view = scroll
    }

    private func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        mainStack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func makeTwoCol(_ left: NSView, _ right: NSView) -> NSView {
        let row = NSStackView(views: [left, right])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.alignment = .top
        left.heightAnchor.constraint(equalTo: right.heightAnchor).isActive = true
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func buildAlertBanner() {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "告警")
        icon.contentTintColor = .systemOrange
        alertLabel.font = .systemFont(ofSize: 11, weight: .medium)
        alertLabel.textColor = .labelColor
        let dismiss = NativeUI.makeSmallActionButton(title: "忽略", target: self, action: #selector(dismissAlertClicked))
        let row = NSStackView(views: [icon, alertLabel, dismiss])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        alertBox.body.addSubview(row)
        do {
            let cv = alertBox.body
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
    }

    private func buildCPUCard() -> GroupSurface {
        let box = NativeUI.makeCardBox()
        let hdr = NativeUI.makeCardHeader(icon: "cpu", title: "CPU")
        cpuTempLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        cpuTempLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = NSStackView(views: [hdr, NSView(), cpuTempLabel])
        top.orientation = .horizontal
        top.alignment = .centerY

        cpuChipLabel.font = .systemFont(ofSize: 11)
        cpuChipLabel.textColor = .secondaryLabelColor
        cpuChipLabel.lineBreakMode = .byTruncatingTail

        cpuLoad.font = .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
        cpuChipLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let load = NSStackView(views: [cpuLoad, NSView(), cpuChipLabel])
        load.orientation = .horizontal
        load.alignment = .firstBaseline
        cpuChart.heightAnchor.constraint(equalToConstant: 38).isActive = true
        cpuLegendLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        cpuLegendLabel.textColor = .secondaryLabelColor
        cpuLegendLabel.lineBreakMode = .byTruncatingTail

        let col = NSStackView(views: [top, load, cpuChart, cpuLegendLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor),
                load.widthAnchor.constraint(equalTo: col.widthAnchor),
                cpuChart.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
        return box
    }

    private func buildGPUCard() -> GroupSurface {
        let box = NativeUI.makeCardBox()
        let hdr = NativeUI.makeCardHeader(icon: "rectangle.3.group", title: "GPU")
        gpuCoresLabel.font = .systemFont(ofSize: 11, weight: .medium)
        gpuCoresLabel.textColor = .secondaryLabelColor
        let top = NSStackView(views: [hdr, NSView(), gpuCoresLabel])
        top.orientation = .horizontal
        top.alignment = .centerY

        gpuHeadlineLabel.font = .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
        gpuHeadlineLabel.textColor = .labelColor

        gpuChart.heightAnchor.constraint(equalToConstant: 38).isActive = true
        gpuLegendLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        gpuLegendLabel.textColor = .secondaryLabelColor
        gpuLegendLabel.lineBreakMode = .byTruncatingTail

        let col = NSStackView(views: [top, gpuHeadlineLabel, gpuChart, gpuLegendLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor),
                gpuChart.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
        return box
    }

    private func buildRAMCard() -> GroupSurface {
        let box = NativeUI.makeCardBox()
        let hdr = NativeUI.makeCardHeader(icon: "memorychip", title: "内存")
        let purgeBtn = NativeUI.makeSmallActionButton(title: "释放", target: self, action: #selector(purgeRAMClicked))
        let top = NSStackView(views: [hdr, NSView(), purgeBtn])
        top.orientation = .horizontal
        top.alignment = .centerY

        ramUsageLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        ramUsageLabel.textColor = .labelColor
        ramUsedLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        ramUsedLabel.textColor = .secondaryLabelColor
        ramPressureBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        ramPressureBadge.textColor = .systemGreen

        let bot = NSStackView(views: [ramUsedLabel, NSView(), ramPressureBadge])
        bot.orientation = .horizontal

        let col = NSStackView(views: [top, ramUsageLabel, ramProgress, bot])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 5
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor),
                ramProgress.widthAnchor.constraint(equalTo: col.widthAnchor),
                bot.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
        return box
    }

    private func buildDiskCard() -> GroupSurface {
        let box = NativeUI.makeCardBox()
        let iv = NSImageView()
        iv.image = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: "磁盘")?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
        iv.contentTintColor = .systemOrange
        diskTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        diskTitleLabel.textColor = .labelColor
        diskTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        diskTitleLabel.lineBreakMode = .byTruncatingTail
        diskTempLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        diskTempLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = NSStackView(views: [iv, diskTitleLabel, NSView(), diskTempLabel])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 4

        diskUsageLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        diskIOLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        diskIOLabel.lineBreakMode = .byTruncatingTail
        diskIOLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        diskIOLabel.textColor = .secondaryLabelColor

        diskDisclosure.bezelStyle = .disclosure
        diskDisclosure.title = ""
        diskDisclosure.target = self
        diskDisclosure.action = #selector(toggleDiskDetail)
        diskDisclosure.setButtonType(.pushOnPushOff)
        diskDisclosure.setAccessibilityLabel("展开磁盘详情")

        let bot = NSStackView(views: [diskIOLabel, NSView(), diskDisclosure])
        bot.orientation = .horizontal
        bot.alignment = .centerY

        diskDetailLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        diskDetailLabel.textColor = .secondaryLabelColor
        diskDetailLabel.isHidden = true

        let col = NSStackView(views: [top, diskUsageLabel, diskProgress, bot, diskDetailLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 5
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                diskDetailLabel.widthAnchor.constraint(equalTo: col.widthAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor),
                diskProgress.widthAnchor.constraint(equalTo: col.widthAnchor),
                bot.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
        return box
    }

    private func buildBatteryCard() {
        let hdr = NativeUI.makeCardHeader(icon: "battery.100", title: "电池与电源")
        batteryStatusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        batteryStatusLabel.textColor = .secondaryLabelColor
        batteryMainLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        batteryDisclosure.bezelStyle = .disclosure
        batteryDisclosure.title = ""
        batteryDisclosure.setButtonType(.pushOnPushOff)
        batteryDisclosure.target = self
        batteryDisclosure.action = #selector(toggleBatteryDetail)
        batteryDisclosure.setAccessibilityLabel("展开电池详情")

        let top = NSStackView(views: [hdr, batteryStatusLabel, NSView(), batteryMainLabel, batteryDisclosure])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 6

        batteryPowerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        batteryPowerLabel.textColor = .labelColor
        batteryHealthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        batteryHealthLabel.textColor = .secondaryLabelColor
        let mid = NSStackView(views: [batteryPowerLabel, NSView(), batteryHealthLabel])
        mid.orientation = .horizontal

        batteryDetailLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        batteryDetailLabel.textColor = .secondaryLabelColor
        batteryDetailLabel.isHidden = true

        let col = NSStackView(views: [top, mid, batteryDetailLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        batteryCard.body.addSubview(col)
        do {
            let cv = batteryCard.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor),
                mid.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
    }

    private func buildFanCard() -> GroupSurface {
        let box = NativeUI.makeCardBox()
        let hdr = NativeUI.makeCardHeader(icon: "fan.fill", title: "风扇转速")
        let adjustBtn = NativeUI.makeSmallActionButton(title: "调节", target: self, action: #selector(openFanClicked))
        let top = NSStackView(views: [hdr, NSView(), adjustBtn])
        top.orientation = .horizontal
        top.alignment = .centerY

        fanModeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        fanModeLabel.textColor = .secondaryLabelColor
        fanRPMLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        fanRPMLabel.maximumNumberOfLines = 2
        fanRPMLabel.cell?.wraps = true
        fanBasisLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        fanBasisLabel.textColor = .secondaryLabelColor

        let col = NSStackView(views: [top, fanRPMLabel, fanModeLabel, fanBasisLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
        return box
    }

    private func buildNetCard() -> GroupSurface {
        let box = NativeUI.makeCardBox()
        let hdr = NativeUI.makeCardHeader(icon: "network", title: "网络")
        netIfaceLabel.font = .systemFont(ofSize: 11, weight: .medium)
        netIfaceLabel.textColor = .secondaryLabelColor
        netDisclosure.bezelStyle = .disclosure
        netDisclosure.title = ""
        netDisclosure.setButtonType(.pushOnPushOff)
        netDisclosure.target = self
        netDisclosure.action = #selector(toggleNetDetail)
        netDisclosure.setAccessibilityLabel("展开网络详情与诊断")
        let top = NSStackView(views: [hdr, NSView(), netIfaceLabel, netDisclosure])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 4

        netSpeedLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        netSpeedLabel.maximumNumberOfLines = 2
        netSpeedLabel.cell?.wraps = true
        let hint = NSTextField(labelWithString: "地址、DNS 与网络诊断")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let col = NSStackView(views: [top, netSpeedLabel, hint])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                top.widthAnchor.constraint(equalTo: col.widthAnchor)
            ])
        }
        return box
    }

    private func buildNetDetailSection() {
        let box = NativeUI.makeCardBox()
        netDetailText.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        netDetailText.textColor = .secondaryLabelColor

        diagTargetPopup.addItems(withTitles: ["223.5.5.5", "1.1.1.1", "apple.com", "默认网关"])
        diagTargetPopup.controlSize = .small

        diagRunButton.title = "手动诊断"
        diagRunButton.bezelStyle = .push
        diagRunButton.controlSize = .small
        NativeUI.applyCapsuleShape(diagRunButton)
        diagRunButton.target = self
        diagRunButton.action = #selector(runNetDiagnostic)

        let diagRow = NSStackView(views: [
            NSTextField(labelWithString: "目标:"),
            diagTargetPopup,
            diagRunButton,
            NSView()
        ])
        diagRow.orientation = .horizontal
        diagRow.alignment = .centerY
        diagRow.spacing = 6

        diagResultLabel.font = .systemFont(ofSize: 11)
        diagResultLabel.textColor = .secondaryLabelColor
        diagResultLabel.stringValue = "默认不自动探测，点击“手动诊断”执行短时延迟与丢包对照。"

        let col = NSStackView(views: [netDetailText, diagRow, diagResultLabel])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 6
        col.translatesAutoresizingMaskIntoConstraints = false
        box.body.addSubview(col)
        do {
            let cv = box.body
            NSLayoutConstraint.activate([
                col.topAnchor.constraint(equalTo: cv.topAnchor),
                col.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
                col.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                col.trailingAnchor.constraint(equalTo: cv.trailingAnchor)
            ])
        }
        netDetailBox.orientation = .vertical
        netDetailBox.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: netDetailBox.widthAnchor).isActive = true
    }

    private var pinOrder: [QuickToggleID]?
    public func rebuildQuickActions() {
        let pinned = AppPreferences.shared.pinnedQuickToggles
        if pinned == pinOrder {
            refreshPinnedStates()
            return
        }
        pinOrder = pinned
        for v in quickStack.arrangedSubviews {
            quickStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        quickButtons.removeAll()

        guard !pinned.isEmpty else {
            let empty = NSTextField(labelWithString: "尚未固定快捷操作，点击“编辑…”添加。")
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = .secondaryLabelColor
            quickStack.addArrangedSubview(empty)
            return
        }

        var idx = 0
        let cols = pinned.count < 3 || pinned.count == 4 ? 2 : 3
        while idx < pinned.count {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            for c in 0..<cols {
                if idx + c < pinned.count {
                    let id = pinned[idx + c]
                    let btn = NSButton(title: id.title, target: self, action: #selector(quickActionClicked(_:)))
                    btn.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
                    btn.image = NSImage(systemSymbolName: id.symbolName, accessibilityDescription: id.title)
                    btn.imagePosition = .imageLeading
                    btn.controlSize = .regular
                    btn.font = .systemFont(ofSize: 12, weight: .medium)
                    btn.bezelStyle = .push
                    btn.heightAnchor.constraint(equalToConstant: 30).isActive = true
                    if !id.isAction {
                        btn.setButtonType(.pushOnPushOff)
                        btn.state = ToggleManager.shared.displayState(id) ? .on : .off
                    }
                    NativeUI.applyCapsuleShape(btn)
                    btn.setAccessibilityLabel(id.title)
                    let qm = NSMenu()
                    let unpin = qm.addItem(withTitle: "从状态页取消固定", action: #selector(unpinQuickAction(_:)), keyEquivalent: "")
                    unpin.target = self
                    unpin.representedObject = id.rawValue
                    btn.menu = qm
                    quickButtons[id] = btn
                    row.addArrangedSubview(btn)
                } else {
                    row.addArrangedSubview(NSView())
                }
            }
            quickStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: quickStack.widthAnchor).isActive = true
            idx += cols
        }
    }

    public func update(with snapshot: SystemSnapshot, collector: MetricsCollector) {
        latestSnapshot = snapshot

        // Active alert banner
        if let first = AlertEngine.shared.activeAlerts.first {
            currentAlertKind = first.kind
            alertLabel.stringValue = first.message
            alertBox.isHidden = false
        } else {
            currentAlertKind = nil
            alertBox.isHidden = true
        }

        // CPU
        cpuLoad.stringValue = String(format: "%.0f%%", snapshot.cpu.userPercent + snapshot.cpu.systemPercent)
        cpuTempLabel.stringValue = MacStatFormat.temp(snapshot.cpu.temperature)
        cpuTempLabel.textColor = NativeUI.tempStatusColor(snapshot.cpu.temperature)
        cpuChipLabel.stringValue = snapshot.cpu.chipName
        cpuLegendLabel.stringValue = String(format: "用户 %.0f%%  系统 %.0f%%  闲置 %.0f%%", snapshot.cpu.userPercent, snapshot.cpu.systemPercent, snapshot.cpu.idlePercent)
        cpuChart.series = [
            SparklineSeries(values: collector.cpuSysHistory.paddedValues(pad: 0), strokeColor: .systemRed, fillColor: NSColor.systemRed.withAlphaComponent(0.28)),
            SparklineSeries(values: collector.cpuUserHistory.paddedValues(pad: 0), strokeColor: .systemBlue, fillColor: NSColor.systemBlue.withAlphaComponent(0.32))
        ]
        cpuChart.setAccessibilityValue(String(format: "CPU 用户 %.0f%%，系统 %.0f%%，温度 %@", snapshot.cpu.userPercent, snapshot.cpu.systemPercent, MacStatFormat.temp(snapshot.cpu.temperature)))

        // GPU
        gpuCoresLabel.stringValue = snapshot.gpu.coreCount > 0 ? "\(snapshot.gpu.coreCount) 核" : "—"
        gpuHeadlineLabel.stringValue = String(format: "%.0f%%", snapshot.gpu.devicePercent)
        gpuLegendLabel.stringValue = String(format: "渲染 %.0f%% · Tiler %.0f%%", snapshot.gpu.rendererPercent, snapshot.gpu.tilerPercent)
        gpuChart.series = [
            SparklineSeries(values: collector.gpuDeviceHistory.paddedValues(pad: 0), strokeColor: .systemTeal, fillColor: NSColor.systemTeal.withAlphaComponent(0.26)),
            SparklineSeries(values: collector.gpuRendererHistory.paddedValues(pad: 0), strokeColor: .systemIndigo, fillColor: NSColor.systemIndigo.withAlphaComponent(0.16)),
            SparklineSeries(values: collector.gpuTilerHistory.paddedValues(pad: 0), strokeColor: .systemCyan, fillColor: NSColor.systemCyan.withAlphaComponent(0.18))
        ]
        gpuChart.setAccessibilityValue(String(format: "GPU 利用率 %.0f%%，渲染 %.0f%%，Tiler %.0f%%", snapshot.gpu.devicePercent, snapshot.gpu.rendererPercent, snapshot.gpu.tilerPercent))

        // RAM
        ramUsageLabel.stringValue = "可用 \(MacStatFormat.ramGB(snapshot.ram.availableBytes)) / \(MacStatFormat.ramGB(snapshot.ram.totalBytes))"
        ramProgress.doubleValue = snapshot.ram.usedFraction * 100.0
        ramUsedLabel.stringValue = "已用 \(MacStatFormat.ramGB(snapshot.ram.usedBytes))"
        ramPressureBadge.stringValue = "压力 \(snapshot.memoryPressure.title)"
        switch snapshot.memoryPressure {
        case .normal: ramPressureBadge.textColor = .systemGreen
        case .warning: ramPressureBadge.textColor = .systemOrange
        case .critical: ramPressureBadge.textColor = .systemRed
        }

        // Disk
        diskTitleLabel.stringValue = snapshot.disk.volumeName
        diskTempLabel.stringValue = MacStatFormat.temp(snapshot.disk.temperature)
        diskTempLabel.textColor = NativeUI.tempStatusColor(snapshot.disk.temperature)
        let availG = Double(snapshot.disk.availableBytes) / 1_000_000_000
        let totalG = Double(snapshot.disk.totalBytes) / 1_000_000_000
        diskUsageLabel.stringValue = String(format: "可用 %.0f / %.0f GB", availG, totalG)
        diskProgress.doubleValue = snapshot.disk.usedFraction * 100.0
        diskIOLabel.stringValue = "R \(MacStatFormat.speed(snapshot.disk.readBytesPerSec)) · W \(MacStatFormat.speed(snapshot.disk.writeBytesPerSec))"
        if diskExpanded {
            diskDetailLabel.stringValue = String(format: "文件系统: %@ · 已用 %.1f%%\nNAND 温度: %@", snapshot.disk.fileSystem, snapshot.disk.usedFraction * 100, MacStatFormat.temp(snapshot.disk.temperature))
        }

        diskIOLabel.toolTip = diskIOLabel.stringValue

        // Battery
        let b = snapshot.battery
        if !b.isPresent {
            batteryCard.isHidden = true
        } else {
            batteryCard.isHidden = false
            batteryStatusLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            if b.isExternalConnected || b.isCharging {
                batteryStatusLabel.stringValue = b.statusDescription
            } else if let minutes = b.systemTimeRemainingMin {
                batteryStatusLabel.stringValue = minutes == 0 ? "剩余不足 1 分钟" : String(format: "预计剩余 %d:%02d", minutes / 60, minutes % 60)
            } else {
                batteryStatusLabel.stringValue = "续航估算中…"
            }
            batteryStatusLabel.toolTip = "macOS 系统估算 · 小时:分钟"
            batteryMainLabel.stringValue = "\(b.percent)%"
            let sysLoad = b.systemLoadW.map { String(format: "整机 %.1f W", $0) } ?? "整机功率 不可用"
            let batPwr = b.batteryPowerW.map { String(format: "电池 %.1f W", $0) } ?? "电池功率 不可用"
            batteryPowerLabel.stringValue = b.isExternalConnected ? "\(sysLoad) · \(b.adapterWatts.map { "适配器 \($0)W" } ?? "适配器 未知")" : "\(batPwr) · \(sysLoad)"
            let healthStr = b.healthPercent.map { String(format: "%.1f%%", $0) } ?? "不可用"
            let cycleStr = b.cycleCount.map(String.init) ?? "不可用"
            batteryHealthLabel.stringValue = "健康度 \(healthStr) · 循环 \(cycleStr)"

            if batteryExpanded {
                let rawMax = b.rawMaxCapacityMah.map { "\($0) mAh" } ?? "不可用"
                let design = b.designCapacityMah.map { "\($0) mAh" } ?? "不可用"
                let sysTime = b.systemTimeRemainingMin.map { "\($0 / 60)小时\($0 % 60)分（系统报告）" } ?? "不可用（系统报告）"
                let estTime = b.estimatedTimeRemainingMin.map { "\($0 / 60)小时\($0 % 60)分（本地估算）" } ?? "不可用（仅放电采样后估算）"
                batteryDetailLabel.stringValue = "容量: \(rawMax) / 设计 \(design)\n续航: \(sysTime)\n参考: \(estTime)"
            }
        }

        // Fan
        let basis = AppPreferences.shared.fanPercentBasis
        fanModeLabel.stringValue = FanController.shared.mode.title
        if snapshot.fans.count >= 2 {
            fanRPMLabel.stringValue = String(
                format: "左 %.0f RPM · %.0f%%\n右 %.0f RPM · %.0f%%",
                snapshot.fans[0].actualRPM, snapshot.fans[0].actualPercent(basis: basis),
                snapshot.fans[1].actualRPM, snapshot.fans[1].actualPercent(basis: basis)
            )
        } else if let f = snapshot.fans.first {
            fanRPMLabel.stringValue = String(format: "%.0f RPM (%.0f%%)", f.actualRPM, f.actualPercent(basis: basis))
        } else {
            fanRPMLabel.stringValue = "无可用风扇传感器"
        }
        fanBasisLabel.stringValue = "RPM · " + NativeUI.fanCaption(basis)
        fanBasisLabel.toolTip = NativeUI.fanExplanation(basis)

        // Network
        netIfaceLabel.stringValue = snapshot.network.interfaceName
        netSpeedLabel.stringValue = "↓ \(MacStatFormat.speed(snapshot.network.downloadBytesPerSec))\n↑ \(MacStatFormat.speed(snapshot.network.uploadBytesPerSec))"

        refreshPinnedStates()
    }

    func refreshPinnedStates() {
        for (id, btn) in quickButtons where !id.isAction {
            btn.state = ToggleManager.shared.displayState(id) ? .on : .off
        }
    }

    @objc private func toggleDiskDetail() {
        diskExpanded = (diskDisclosure.state == .on)
        diskDetailLabel.isHidden = !diskExpanded
    }

    @objc private func toggleBatteryDetail() {
        batteryExpanded = (batteryDisclosure.state == .on)
        batteryDetailLabel.isHidden = !batteryExpanded
    }

    @objc private func toggleNetDetail() {
        netExpanded = (netDisclosure.state == .on)
        netDetailBox.isHidden = !netExpanded
        if netExpanded, let snap = latestSnapshot {
            let details = NetworkDiagnostics.shared.readDetails(interfaceName: snap.network.interfaceName, ipAddress: snap.network.ipAddress)
            latestGateway = details.gateway
            var lines: [String] = []
            lines.append("接口: \(details.interfaceName) · IPv4: \(details.ipAddress)")
            lines.append("默认网关: \(details.gateway ?? "不可用")")
            lines.append("DNS: \(details.dnsServers.isEmpty ? "不可用" : details.dnsServers.joined(separator: ", "))")
            if let rssi = details.wifiRSSI {
                let q = details.signalQualityText ?? ""
                lines.append(String(format: "Wi‑Fi: %d dBm (%@) · 噪声 %@ · 速率 %@ (%@)",
                                    rssi, q,
                                    details.wifiNoise.map { "\($0) dBm" } ?? "—",
                                    details.wifiTxRateMbps.map { String(format: "%.0f Mbps", $0) } ?? "—",
                                    details.wifiPHY ?? "Wi‑Fi"))
            }
            netDetailText.stringValue = lines.joined(separator: "\n")
        }
    }

    @objc private func runNetDiagnostic() {
        let choice = diagTargetPopup.titleOfSelectedItem ?? "223.5.5.5"
        let target = (choice == "默认网关") ? (latestGateway ?? "223.5.5.5") : choice
        diagRunButton.isEnabled = false
        diagResultLabel.stringValue = "正在诊断 \(target)…"
        NetworkDiagnostics.shared.runDiagnostic(target: target, gateway: latestGateway) { [weak self] res in
            DispatchQueue.main.async {
                self?.diagRunButton.isEnabled = true
                var parts: [String] = []
                if let dns = res.dnsLatencyMs { parts.append(String(format: "DNS %.1f ms", dns)) }
                if let ping = res.avgPingMs { parts.append(String(format: "Ping %.1f ms", ping)) }
                if let loss = res.packetLossPercent { parts.append(String(format: "丢包 %.0f%%", loss)) }
                let metrics = parts.isEmpty ? "" : (parts.joined(separator: " · ") + "\n")
                self?.diagResultLabel.stringValue = metrics + res.summary
            }
        }
    }

    @objc private func dismissAlertClicked() {
        if let kind = currentAlertKind {
            AlertEngine.shared.dismiss(kind)
            alertBox.isHidden = true
        }
    }

    @objc private func openFanClicked() { onOpenFanTab?() }
    @objc private func openQuickSettings() { onOpenQuickActionsSettings?() }

    @objc private func unpinQuickAction(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let id = QuickToggleID(rawValue: raw) else { return }
        var list = AppPreferences.shared.pinnedQuickToggles
        list.removeAll { $0 == id }
        AppPreferences.shared.pinnedQuickToggles = list
        rebuildQuickActions()
    }

    @objc private func quickActionClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = QuickToggleID(rawValue: raw) else { return }
        ToggleManager.shared.perform(id) { [weak self] in
            if !id.isAction {
                sender.state = ToggleManager.shared.displayState(id) ? .on : .off
            }
            self?.onToggleStateChanged?()
        }
    }

    @objc private func purgeRAMClicked() {
        HelperClient.shared.sendAsync(.purge) { [weak self] res in
            DispatchQueue.main.async {
                if case let .failure(err) = res, !err.localizedDescription.contains("-128") {
                    NSApp.activate(ignoringOtherApps: true)
                    let alert = NSAlert()
                    alert.messageText = "释放内存失败"
                    alert.informativeText = err.localizedDescription
                    alert.addButton(withTitle: "好")
                    alert.runModal()
                } else {
                    self?.onRequestRefresh?()
                }
            }
        }
    }
}
