import Foundation

public struct SnapshotOptions: Sendable, Equatable {
    public var includeSystemInfo: Bool = true
    public var includeTimelineSummary: Bool = true
    public var includeSensors: Bool = true
    public var includeProcesses: Bool = true
    public var includeNetwork: Bool = true
    public var includeAlerts: Bool = true
    /// Default ON: redact process names, IP addresses, and DNS servers.
    public var redactSensitive: Bool = true

    public init() {}
}

public enum SnapshotExporter {
    public static func generateMarkdown(
        snapshot: SystemSnapshot,
        sensors: [TempSensorReading],
        timeline: [TimelinePoint],
        processes: [ProcessSample],
        alerts: [AlertEvent],
        networkDetails: NetworkDetails?,
        options: SnapshotOptions
    ) -> String {
        let df = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("# MacStat 问题诊断快照")
        lines.append("")
        lines.append("- 生成时间：\(df.string(from: Date()))")
        lines.append("- 脱敏模式：\(options.redactSensitive ? "已开启（隐藏进程名与网络地址）" : "已关闭")")
        lines.append("")

        if options.includeSystemInfo {
            lines.append("## 系统与当前状态")
            lines.append("- macOS：\(ProcessInfo.processInfo.operatingSystemVersionString)")
            lines.append("- 芯片：\(snapshot.cpu.chipName)（GPU \(snapshot.gpu.coreCount) 核）")
            lines.append("- 运行时间：\(MacStatFormat.uptime(seconds: snapshot.uptimeSeconds))")
            lines.append(String(format: "- CPU：用户 %.0f%% / 系统 %.0f%% / 温度 %@", snapshot.cpu.userPercent, snapshot.cpu.systemPercent, MacStatFormat.temp(snapshot.cpu.temperature)))
            lines.append(String(format: "- GPU：利用率 %.0f%% / 渲染 %.0f%% / Tiler %.0f%%", snapshot.gpu.devicePercent, snapshot.gpu.rendererPercent, snapshot.gpu.tilerPercent))
            lines.append("- 内存：可用 \(MacStatFormat.ramGB(snapshot.ram.availableBytes)) / 总计 \(MacStatFormat.ramGB(snapshot.ram.totalBytes))（压力：\(snapshot.memoryPressure.title)）")
            lines.append("- 磁盘：\(snapshot.disk.volumeName) 可用 \(MacStatFormat.bytes(snapshot.disk.availableBytes)) / 总计 \(MacStatFormat.bytes(snapshot.disk.totalBytes))（\(MacStatFormat.temp(snapshot.disk.temperature))）")
            let basis = AppPreferences.shared.fanPercentBasis
            let fanSummary = snapshot.fans.map {
                String(format: "F%d %.0f RPM (%.0f%%, 范围 %.0f–%.0f)", $0.index, $0.actualRPM, $0.actualPercent(basis: basis), $0.minRPM, $0.maxRPM)
            }.joined(separator: "；")
            lines.append("- 风扇：\(fanSummary.isEmpty ? "不可用" : fanSummary)")
            if snapshot.battery.isPresent {
                let hp = snapshot.battery.healthPercent.map { String(format: "%.1f%%", $0) } ?? "不可用"
                lines.append("- 电池：\(snapshot.battery.percent)%（\(snapshot.battery.statusDescription)），健康度 \(hp)，循环 \(snapshot.battery.cycleCount.map(String.init) ?? "不可用")")
            }
            lines.append(String(format: "- MacStat 自身内存：%.1f MB", snapshot.selfFootprintMB))
            lines.append("")
        }

        if options.includeTimelineSummary && !timeline.isEmpty {
            let maxCPU = timeline.map(\.cpuPercent).max() ?? 0
            let maxGPU = timeline.map(\.gpuPercent).max() ?? 0
            let maxTemp = timeline.compactMap(\.cpuTemp).max()
            lines.append("## 近期趋势摘要（\(timeline.count) 个采样点）")
            lines.append(String(format: "- 峰值 CPU：%.0f%%", maxCPU))
            lines.append(String(format: "- 峰值 GPU：%.0f%%", maxGPU))
            lines.append("- 峰值 CPU 温度：\(MacStatFormat.temp(maxTemp))")
            lines.append("")
        }

        if options.includeProcesses && !processes.isEmpty {
            lines.append("## 同期高占用进程（仅展示相关性）")
            for (i, p) in processes.enumerated() {
                let name = options.redactSensitive ? "进程 #\(i + 1)" : p.name
                lines.append(String(format: "- %@：CPU %.1f%% / 内存 %.0f MB", name, p.cpuPercent, p.memoryMB))
            }
            lines.append("")
        }

        if options.includeNetwork {
            lines.append("## 网络状态")
            let ip = options.redactSensitive ? "[已脱敏]" : snapshot.network.ipAddress
            lines.append("- 接口：\(snapshot.network.interfaceName)（IPv4：\(ip)）")
            lines.append("- 速率：↓ \(MacStatFormat.speed(snapshot.network.downloadBytesPerSec)) / ↑ \(MacStatFormat.speed(snapshot.network.uploadBytesPerSec))")
            if let nd = networkDetails {
                if let rssi = nd.wifiRSSI {
                    lines.append("- Wi‑Fi 信号：\(rssi) dBm（噪声 \(nd.wifiNoise.map { "\($0) dBm" } ?? "—")，速率 \(nd.wifiTxRateMbps.map { String(format: "%.0f Mbps", $0) } ?? "—")）")
                }
                let dnsText = options.redactSensitive ? "[已脱敏]" : nd.dnsServers.joined(separator: ", ")
                lines.append("- DNS：\(dnsText.isEmpty ? "不可用" : dnsText)")
            }
            lines.append("")
        }

        if options.includeSensors && !sensors.isEmpty {
            lines.append("## 温度传感器（前 24 项）")
            for s in sensors.prefix(24) {
                lines.append("- \(s.label)：\(MacStatFormat.temp(s.celsius))")
            }
            lines.append("")
        }

        if options.includeAlerts {
            lines.append("## 近期告警记录")
            if alerts.isEmpty {
                lines.append("- 暂无告警记录")
            } else {
                for a in alerts.prefix(15) {
                    let tag = a.isRecovery ? "[已恢复]" : "[告警]"
                    lines.append("- \(df.string(from: a.timestamp)) \(tag) \(a.message)")
                }
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    public static func generateJSON(
        snapshot: SystemSnapshot,
        sensors: [TempSensorReading],
        timeline: [TimelinePoint],
        processes: [ProcessSample],
        alerts: [AlertEvent],
        networkDetails: NetworkDetails?,
        options: SnapshotOptions
    ) -> String {
        var root: [String: Any] = [
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "redacted": options.redactSensitive
        ]
        if options.includeSystemInfo {
            root["system"] = [
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "chip": snapshot.cpu.chipName,
                "gpuCores": snapshot.gpu.coreCount,
                "cpuUserPct": snapshot.cpu.userPercent,
                "cpuSysPct": snapshot.cpu.systemPercent,
                "cpuTempC": snapshot.cpu.temperature as Any,
                "gpuUtilPct": snapshot.gpu.devicePercent,
                "ramAvailBytes": snapshot.ram.availableBytes,
                "ramTotalBytes": snapshot.ram.totalBytes,
                "memoryPressure": snapshot.memoryPressure.title,
                "diskAvailBytes": snapshot.disk.availableBytes,
                "selfFootprintMB": snapshot.selfFootprintMB
            ]
        }
        if options.includeTimelineSummary {
            root["timeline"] = [
                "sampleCount": timeline.count,
                "maxCPUPct": timeline.map(\.cpuPercent).max() ?? 0,
                "maxGPUPct": timeline.map(\.gpuPercent).max() ?? 0,
                "maxTempC": timeline.compactMap(\.cpuTemp).max() as Any
            ]
        }
        if options.includeProcesses {
            root["processes"] = processes.enumerated().map { (i, p) in
                [
                    "name": options.redactSensitive ? "进程 #\(i + 1)" : p.name,
                    "cpuPct": p.cpuPercent,
                    "memoryMB": p.memoryMB
                ] as [String: Any]
            }
        }
        if options.includeNetwork {
            root["network"] = [
                "interface": snapshot.network.interfaceName,
                "ip": options.redactSensitive ? "[已脱敏]" : snapshot.network.ipAddress,
                "downBps": snapshot.network.downloadBytesPerSec,
                "upBps": snapshot.network.uploadBytesPerSec,
                "dns": options.redactSensitive ? "[已脱敏]" : (networkDetails?.dnsServers ?? [])
            ] as [String: Any]
        }
        if options.includeSensors {
            root["sensors"] = sensors.map {
                ["label": $0.label, "key": $0.key, "celsius": $0.celsius] as [String: Any]
            }
        }
        if options.includeAlerts {
            root["alerts"] = alerts.prefix(20).map {
                [
                    "time": ISO8601DateFormatter().string(from: $0.timestamp),
                    "recovery": $0.isRecovery,
                    "message": $0.message
                ] as [String: Any]
            }
        }

        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }
}
