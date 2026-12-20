import Foundation

public enum AlertKind: String, CaseIterable, Sendable {
    case highTemp
    case memoryPressure
    case lowDisk
    case fanZeroAtHighTemp

    public var title: String {
        switch self {
        case .highTemp: return "持续高温"
        case .memoryPressure: return "内存压力偏高"
        case .lowDisk: return "磁盘空间不足"
        case .fanZeroAtHighTemp: return "高温下风扇停转"
        }
    }
}

public struct ActiveAlert: Sendable, Identifiable, Equatable {
    public var id: String { kind.rawValue }
    public let kind: AlertKind
    public let message: String
    public let since: Date
}

public struct AlertEvent: Sendable, Equatable {
    public let timestamp: Date
    public let kind: AlertKind
    public let isRecovery: Bool
    public let message: String
}

public final class AlertEngine: @unchecked Sendable {
    public static let shared = AlertEngine()

    private let queue = DispatchQueue(label: "local.macstat.alerts")
    private var breachedSince: [AlertKind: TimeInterval] = [:]
    private var lastFiredAt: [AlertKind: TimeInterval] = [:]
    private var activeMap: [AlertKind: ActiveAlert] = [:]
    private var dismissedKinds: Set<AlertKind> = []
    private var eventLog: [AlertEvent] = []

    public init() {}

    public var hasActiveAlert: Bool {
        queue.sync { !activeMap.isEmpty }
    }

    public var activeAlerts: [ActiveAlert] {
        queue.sync { activeMap.values.sorted { $0.since < $1.since } }
    }

    public var recentEvents: [AlertEvent] {
        queue.sync { eventLog }
    }

    public func dismiss(_ kind: AlertKind) {
        queue.sync {
            dismissedKinds.insert(kind)
            activeMap.removeValue(forKey: kind)
        }
    }

    /// Evaluates current snapshot against configured thresholds with sustained-duration and cooldown logic.
    /// Returns newly triggered or recovered events so the caller can optionally emit a gentle notification.
    @discardableResult
    public func evaluate(
        cpuTemp: Double?,
        memoryPressure: Int,
        diskAvailableGB: Double,
        fans: [FanReading],
        settings: AlertSettings,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [AlertEvent] {
        queue.sync {
            var newEvents: [AlertEvent] = []

            let fanAllZero = !fans.isEmpty && fans.allSatisfy { $0.actualRPM < 50 }

            let checks: [(AlertKind, AlertRuleConfig, Bool, String, String)] = [
                (
                    .highTemp,
                    settings.highTemp,
                    (cpuTemp ?? 0) >= settings.highTemp.threshold,
                    String(format: "CPU 温度持续达到 %.1f°C（阈值 %.0f°C）", cpuTemp ?? 0, settings.highTemp.threshold),
                    String(format: "CPU 温度已回落至 %.1f°C", cpuTemp ?? 0)
                ),
                (
                    .memoryPressure,
                    settings.memoryPressure,
                    Double(memoryPressure) >= settings.memoryPressure.threshold,
                    memoryPressure >= 4 ? "系统内存压力达到“严重”" : "系统内存压力持续“偏高”",
                    "系统内存压力已恢复正常"
                ),
                (
                    .lowDisk,
                    settings.lowDiskGB,
                    diskAvailableGB > 0 && diskAvailableGB <= settings.lowDiskGB.threshold,
                    String(format: "磁盘可用空间仅剩 %.1f GB（阈值 %.0f GB）", diskAvailableGB, settings.lowDiskGB.threshold),
                    String(format: "磁盘可用空间已恢复至 %.1f GB", diskAvailableGB)
                ),
                (
                    .fanZeroAtHighTemp,
                    settings.fanZeroAtHighTemp,
                    fanAllZero && (cpuTemp ?? 0) >= settings.fanZeroAtHighTemp.threshold,
                    String(format: "CPU %.1f°C 且双风扇仍为 0 RPM，请检查散热模式", cpuTemp ?? 0),
                    "风扇转速异常状态已解除"
                )
            ]

            for (kind, rule, isBreaching, triggerMsg, recoverMsg) in checks {
                if !rule.enabled {
                    breachedSince.removeValue(forKey: kind)
                    activeMap.removeValue(forKey: kind)
                    dismissedKinds.remove(kind)
                    continue
                }

                if isBreaching {
                    if breachedSince[kind] == nil {
                        breachedSince[kind] = now
                    }
                    let duration = now - (breachedSince[kind] ?? now)
                    if duration >= rule.sustainedSeconds {
                        let cooled = (now - (lastFiredAt[kind] ?? 0)) >= rule.cooldownSeconds
                        if activeMap[kind] == nil && !dismissedKinds.contains(kind) && cooled {
                            let evtDate = Date(timeIntervalSince1970: now)
                            activeMap[kind] = ActiveAlert(kind: kind, message: triggerMsg, since: evtDate)
                            lastFiredAt[kind] = now
                            let evt = AlertEvent(timestamp: evtDate, kind: kind, isRecovery: false, message: triggerMsg)
                            appendEvent(evt)
                            newEvents.append(evt)
                        }
                    }
                } else {
                    breachedSince.removeValue(forKey: kind)
                    dismissedKinds.remove(kind)
                    if activeMap[kind] != nil {
                        activeMap.removeValue(forKey: kind)
                        let evt = AlertEvent(timestamp: Date(timeIntervalSince1970: now), kind: kind, isRecovery: true, message: recoverMsg)
                        appendEvent(evt)
                        newEvents.append(evt)
                    }
                }
            }

            return newEvents
        }
    }

    private func appendEvent(_ event: AlertEvent) {
        eventLog.insert(event, at: 0)
        if eventLog.count > 40 {
            eventLog.removeLast(eventLog.count - 40)
        }
    }
}
