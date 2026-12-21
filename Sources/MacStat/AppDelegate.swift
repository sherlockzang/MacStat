import AppKit
@preconcurrency import UserNotifications
import MacStatCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController!
    private var settingsWC: SettingsWindowController?
    private var snapshotWC: SnapshotWindowController?
    private var timer: Timer?
    private var isPopoverOpen = false
    private var tickCounter = 0

    private let collector = MetricsCollector.shared
    private let smc = SMCService.shared

    private var lastMenuBarSample = MenuBarSample(
        cpuTemp: nil, cpuPercent: nil, gpuPercent: nil, ramUsedPercent: nil,
        diskFreeGB: nil, netDownBps: nil, netUpBps: nil, fanRPM: 0,
        batteryPercent: nil, batteryCharging: false
    )

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = AppAppearance.current.nsAppearance

        statusBar = StatusBarController()
        Updates.shared.start()
        statusBar.onPopoverVisibilityChanged = { [weak self] open in
            guard let self else { return }
            self.isPopoverOpen = open
            if open {
                self.statusBar.popoverVC.refreshAllToggleStates()
                self.tick()
            }
            self.rescheduleTimer()
        }
        statusBar.onQuickAutoFan = { [weak self] in
            let fans = self?.smc.readFans() ?? []
            FanController.shared.applyMode(.system, fans: fans, currentCPUTemp: nil)
        }
        statusBar.onOpenSettings = { [weak self] in
            self?.openSettings(tab: 0)
        }

        statusBar.popoverVC.onTabChanged = { [weak self] _ in
            if self?.isPopoverOpen == true { self?.tick() }
        }
        statusBar.popoverVC.onRefreshRequested = { [weak self] in
            self?.tick()
        }
        statusBar.popoverVC.onOpenSettings = { [weak self] tab in
            self?.openSettings(tab: tab)
        }
        statusBar.popoverVC.onOpenSnapshot = { [weak self] in
            self?.openSnapshot()
        }

        let overlay = OverlayController.shared
        overlay.onCleanScreenExit = { [weak self] in
            ToggleManager.shared.isCleanScreenActive = false
            self?.statusBar.popoverVC.refreshAllToggleStates()
        }
        overlay.onCleanKeyboardExit = { [weak self] in
            ToggleManager.shared.isCleanKeyboardActive = false
            self?.statusBar.popoverVC.refreshAllToggleStates()
        }

        ToggleManager.shared.onPowerStateChanged = { [weak self] in
            self?.statusBar.popoverVC.refreshAllToggleStates()
        }
        ToggleManager.shared.onToggleOverlay = { [weak self] id, active in
            switch id {
            case .cleanScreen:
                // Keep the keyboard unlock action accessible and the Esc exit usable.
                if active && ToggleManager.shared.isCleanKeyboardActive {
                    OverlayController.shared.setCleanKeyboard(active: false)
                    ToggleManager.shared.isCleanKeyboardActive = false
                }
                if active { self?.statusBar.dismissForCleaning() }
                OverlayController.shared.setCleanScreen(active: active)
            case .hideNotch:
                let ok = OverlayController.shared.setHideNotch(active: active)
                if active && !ok { ToggleManager.shared.isHideNotchActive = false }
            case .cleanKeyboard:
                if active && ToggleManager.shared.isCleanScreenActive {
                    OverlayController.shared.setCleanScreen(active: false)
                    ToggleManager.shared.isCleanScreenActive = false
                }
                if active { self?.statusBar.dismissForCleaning() }
                let ok = OverlayController.shared.setCleanKeyboard(active: active)
                if !ok { ToggleManager.shared.isCleanKeyboardActive = false }
            default:
                break
            }
            self?.statusBar.popoverVC.refreshAllToggleStates()
        }

        ToggleManager.shared.onMessage = { msg in
            DispatchQueue.main.async {
                guard !msg.contains("-128") else { return }
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "操作提示"
                alert.informativeText = msg
                alert.addButton(withTitle: "好")
                alert.runModal()
            }
        }

        ToggleManager.shared.onAutomationDenied = { _ in
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "需要自动化权限"
                alert.informativeText = "该功能需要允许 MacStat 控制“系统事件”或“访达”。请在系统设置 → 隐私与安全性 → 自动化 中开启后重试。"
                alert.addButton(withTitle: "前往系统设置授权")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn,
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                    NSWorkspace.shared.open(url)
                }
            }
        }

        FanController.shared.onError = { msg in
            DispatchQueue.main.async {
                guard !msg.contains("-128") else { return }
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "风扇控制提示"
                alert.informativeText = msg
                alert.addButton(withTitle: "好")
                alert.runModal()
            }
        }

        let nc = NotificationCenter.default
        nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.statusBar.popoverVC.refreshAllToggleStates()
                self?.rescheduleTimer()
            }
        }
        nc.addObserver(forName: .macStatPreferencesChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.statusBar.refreshFromPreferences()
                self?.statusBar.popoverVC.overviewVC.rebuildQuickActions()
                self?.rescheduleTimer()
                FanController.shared.syncHeartbeat()
            }
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.statusBar.popoverVC.refreshAllToggleStates()
            }
        }

        let wsNC = NSWorkspace.shared.notificationCenter
        wsNC.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            FanController.shared.handleWillSleep()
        }
        wsNC.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let summary = self.collector.sampleQuick()
                FanController.shared.handleDidWake(fans: summary.fans, currentCPUTemp: summary.cpuTemp)
            }
        }

        // Fans may still be under manual/curve control from the previous run: resume the watchdog lease.
        FanController.shared.syncHeartbeat()

        // Prime initial snapshot
        _ = collector.sample()
        tick()
        rescheduleTimer()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        ToggleManager.shared.releaseKeepAwake()
        FanController.shared.restoreAutoIfNeededOnQuit()
    }

    private func openSettings(tab: Int) {
        if let wc = settingsWC {
            wc.show(tab: tab)
            return
        }
        let wc = SettingsWindowController(initialTab: tab, sample: lastMenuBarSample)
        wc.onWindowClosed = { [weak self] in
            // Release settings window when closed so idle RAM drops back down.
            self?.settingsWC = nil
        }
        settingsWC = wc
        wc.show(tab: tab)
    }

    /// Most recent full snapshot, reused by the exporter so it does not disturb the collectors' delta state.
    private var lastSnapshot: SystemSnapshot?
    private var preparingSnapshot = false

    private func openSnapshot() {
        guard !preparingSnapshot else { return }
        preparingSnapshot = true
        let cached = lastSnapshot.flatMap { Date().timeIntervalSince($0.sampledAt) < 10 ? $0 : nil }
        Task { [weak self, collector, smc] in
            let (snap, sensors, procs, netDetails) = await Task.detached(priority: .userInitiated) {
                let snap = cached ?? collector.sample()
                let sensors = smc.readAllTemperatures()
                let procs = ProcessSampler.shared.sampleTop(limit: 8)
                let net = NetworkDiagnostics.shared.readDetails(interfaceName: snap.network.interfaceName, ipAddress: snap.network.ipAddress)
                return (snap, sensors, procs, net)
            }.value
            guard let self else { return }
            self.preparingSnapshot = false
            self.presentSnapshot(snap: snap, sensors: sensors, procs: procs, netDetails: netDetails)
        }
    }

    private func presentSnapshot(snap: SystemSnapshot, sensors: [TempSensorReading], procs: [ProcessSample], netDetails: NetworkDetails) {
        let timeline = TimelineHistoryStore.shared.pointsSnapshot()
        let alerts = AlertEngine.shared.recentEvents

        let wc = SnapshotWindowController(
            snapshot: snap,
            sensors: sensors,
            timeline: timeline,
            processes: procs,
            alerts: alerts,
            networkDetails: netDetails,
            chartPNGProvider: { [weak self] in
                self?.statusBar.popoverVC.diagVC.chartView.renderPNGData()
            }
        )
        wc.onWindowClosed = { [weak self] in
            self?.snapshotWC = nil
        }
        snapshotWC = wc
        NSApp.activate(ignoringOtherApps: true)
        wc.window?.makeKeyAndOrderFront(nil)
    }

    private func rescheduleTimer() {
        timer?.invalidate()
        let prefs = AppPreferences.shared
        var interval = isPopoverOpen ? prefs.refreshInterval : max(3.0, prefs.refreshInterval * 2.0)
        if prefs.adaptiveBatteryThrottle && ProcessInfo.processInfo.isLowPowerModeEnabled {
            interval = max(interval, isPopoverOpen ? 2.0 : 5.0)
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = isPopoverOpen ? 0.15 : 0.6
    }

    private func emitNotificationsIfNeeded(_ events: [AlertEvent]) {
        guard AppPreferences.shared.alertSettings.systemNotificationsEnabled,
              Bundle.main.bundleURL.pathExtension == "app",
              !events.isEmpty else { return }

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            for evt in events {
                let content = UNMutableNotificationContent()
                content.title = evt.isRecovery ? "MacStat 已恢复" : "MacStat 告警"
                content.body = evt.message
                let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                center.add(req)
            }
        }
    }

    private func recordTimelineAndAlerts(from snap: SystemSnapshot, sampleProcs: Bool) {
        let basis = AppPreferences.shared.fanPercentBasis
        let fanPct = snap.fans.map { $0.actualPercent(basis: basis) }.max() ?? 0
        if AppPreferences.shared.timelineHistoryEnabled {
            let procs = sampleProcs ? ProcessSampler.shared.sampleTop(limit: 5) : (TimelineHistoryStore.shared.lastPoint?.topProcesses ?? [])
            TimelineHistoryStore.shared.record(TimelinePoint(
                timestamp: snap.sampledAt,
                cpuPercent: snap.cpu.userPercent + snap.cpu.systemPercent,
                gpuPercent: snap.gpu.devicePercent,
                cpuTemp: snap.cpu.temperature,
                fanPercent: fanPct,
                memoryPressure: snap.memoryPressure.rawValue,
                ramUsedPercent: snap.ram.usedFraction * 100,
                batteryWatts: snap.battery.batteryPowerW,
                topProcesses: procs
            ))
        }

        let events = AlertEngine.shared.evaluate(
            cpuTemp: snap.cpu.temperature,
            memoryPressure: snap.memoryPressure.rawValue,
            diskAvailableGB: Double(snap.disk.availableBytes) / 1_000_000_000.0,
            fans: snap.fans,
            settings: AppPreferences.shared.alertSettings
        )
        emitNotificationsIfNeeded(events)
    }

    /// The custom fan curve is evaluated once per tick, whichever tab is visible.
    /// (The curve engine applies its own hysteresis and minimum write interval.)
    private func evaluateFanCurve(tempC: Double?, fans: [FanReading]) {
        guard let tempC, FanController.shared.mode == .custom else { return }
        FanController.shared.evaluateCustomCurve(tempC: tempC, fans: fans)
    }

    // Only one metrics writer at a time. Rapid tab changes need at most one follow-up.
    private var sampling = false
    private var requested = false
    private func tick() {
        guard !sampling else { requested = true; return }
        sampling = true
        Task { [weak self] in
            guard let self else { return }
            await self.sampleAndRender()
            self.sampling = false
            if self.requested {
                self.requested = false
                self.tick()
            }
        }
    }

    private func sampleAndRender() async {
        tickCounter += 1
        let prefs = AppPreferences.shared
        let open = isPopoverOpen
        let tab = statusBar.popoverVC.currentTab
        let sensors = open && tab == .sensors
        let temperatures = sensors || (open && tab == .cooling)
        let keys = sensors ? statusBar.popoverVC.sensorsVC.keys : ["PSTR"]
        let modules = prefs.enabledMenuBarModules
        let even = tickCounter.isMultiple(of:2)
        let needSMC = even || modules.contains(.temperature) || modules.contains(.fan)
        let alerts = prefs.alertSettings
        let full = open || (even && (prefs.timelineHistoryEnabled || alerts.highTemp.enabled ||
            alerts.memoryPressure.enabled || alerts.lowDiskGB.enabled || alerts.fanZeroAtHighTemp.enabled))
        // Exactly one sampler per tick: the collectors keep "previous counter" state, so running the
        // menu bar sampler and the full sampler back to back would compute CPU/network/disk deltas
        // over a few milliseconds and produce noise. A full snapshot is a superset of the menu sample.
        let (power,temps,menu,snapshot) = await Task.detached(priority: open ? .userInitiated : .utility) { [smc,collector] in
            let power = smc.electricalReadings(keys)
            let temps = temperatures ? smc.readAllTemperatures() : []
            let menu = full ? nil : collector.sampleMenuBar(modules:modules,needSMC:needSMC)
            return (power,temps,menu,full ? collector.sample() : nil)
        }.value
        let samePage = isPopoverOpen && statusBar.popoverVC.currentTab == tab
        statusBar.popoverVC.sensorsVC.apply(data:power,temps:temps,visible:sensors && samePage)
        if let (mbSample, summary) = menu {
            lastMenuBarSample = mbSample
            if let summary { evaluateFanCurve(tempC: summary.cpuTemp, fans: summary.fans) }
            statusBar.updateDisplay(sample:mbSample,hasAlert:AlertEngine.shared.hasActiveAlert)
            return
        }
        guard let snap = snapshot else { return }
        lastSnapshot = snap
        evaluateFanCurve(tempC: snap.cpu.temperature, fans: snap.fans)
        let mbSample = MenuBarSample(
            cpuTemp: snap.cpu.temperature,
            cpuPercent: snap.cpu.userPercent + snap.cpu.systemPercent,
            gpuPercent: snap.gpu.devicePercent,
            ramUsedPercent: snap.ram.usedFraction * 100,
            diskFreeGB: Double(snap.disk.availableBytes) / 1_000_000_000.0,
            netDownBps: snap.network.downloadBytesPerSec,
            netUpBps: snap.network.uploadBytesPerSec,
            fanRPM: snap.fans.map(\.actualRPM).max(),
            batteryPercent: snap.battery.isPresent ? snap.battery.percent : nil,
            batteryCharging: snap.battery.isCharging
        )
        lastMenuBarSample = mbSample

        // Process sampling is the costliest step: every 2nd tick while visible, every 4th in the background.
        recordTimelineAndAlerts(from: snap, sampleProcs: tickCounter.isMultiple(of: open ? 2 : 4))
        statusBar.updateDisplay(sample: mbSample, hasAlert: AlertEngine.shared.hasActiveAlert)
        guard samePage else { return }
        statusBar.popoverVC.updateFooter(uptime: snap.uptimeSeconds, updatedAt: snap.sampledAt, selfFootprintMB: snap.selfFootprintMB)

        switch statusBar.popoverVC.currentTab {
        case .status:
            statusBar.popoverVC.overviewVC.update(with: snap, collector: collector)
        case .cooling:
            statusBar.popoverVC.fanVC.update(fans: snap.fans, temps: temps, cpuTemp: snap.cpu.temperature)
        case .diagnostics:
            statusBar.popoverVC.diagVC.refresh()
        case .sensors:
            break
        case .tools:
            statusBar.popoverVC.toolsVC.refreshStates()
        }
    }
}
