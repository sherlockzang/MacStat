import Foundation

public extension Notification.Name {
    static let macStatPreferencesChanged = Notification.Name("local.macstat.preferencesChanged")
}

public enum MenuBarModule: String, CaseIterable, Codable, Sendable {
    case temperature
    case cpu
    case gpu
    case ram
    case disk
    case network
    case fan
    case battery

    public var title: String {
        switch self {
        case .temperature: return "温度"
        case .cpu: return "CPU 利用率"
        case .gpu: return "GPU 利用率"
        case .ram: return "内存已用%"
        case .disk: return "磁盘可用"
        case .network: return "网速"
        case .fan: return "风扇转速"
        case .battery: return "电池电量"
        }
    }

    public var shortTag: String {
        switch self {
        case .temperature: return "TEM"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .ram: return "RAM"
        case .disk: return "SSD"
        case .network: return "NET"
        case .fan: return "FAN"
        case .battery: return "BAT"
        }
    }
}

public enum MenuBarLayoutMode: String, CaseIterable, Codable, Sendable {
    case stacked
    case singleLine
    case compact

    public var title: String {
        switch self {
        case .stacked: return "双行紧凑"
        case .singleLine: return "单行"
        case .compact: return "极简"
        }
    }
}

public enum MenuBarPreset: String, CaseIterable, Sendable {
    case tempOnly
    case performance
    case full
    case iconOnly

    public var title: String {
        switch self {
        case .tempOnly: return "仅温度（默认）"
        case .performance: return "性能（温度 + CPU + 风扇）"
        case .full: return "全面（温度 + CPU + 内存 + 网速 + 风扇）"
        case .iconOnly: return "仅图标"
        }
    }
}

public enum FanPercentBasis: String, CaseIterable, Codable, Sendable {
    case ofMax
    case adjustableRange

    public var title: String {
        switch self {
        case .ofMax: return "占最高转速 (RPM / Max)"
        case .adjustableRange: return "可调区间 ((RPM - Min) / (Max - Min))"
        }
    }

    public var shortCaption: String {
        switch self {
        case .ofMax: return "口径: 占最高转速 (RPM/Max)"
        case .adjustableRange: return "口径: 可调区间 (Min→0%, Max→100%)"
        }
    }

    public var explanation: String {
        switch self {
        case .ofMax:
            return "例如 2320 / 7826 RPM ≈ 30%。与硬件实际转速比例一致，通常与 iFan 接近。"
        case .adjustableRange:
            return "例如 2320 RPM 在 [2317, 7826] 区间内 ≈ 0%。体现距离最低/最高可调转速的位置。"
        }
    }
}

public enum FanSleepPolicy: String, CaseIterable, Codable, Sendable {
    case restoreAutoOnSleep
    case reapplyOnWake

    public var title: String {
        switch self {
        case .restoreAutoOnSleep: return "睡眠前恢复系统自动（安全推荐）"
        case .reapplyOnWake: return "唤醒后恢复当前手动/曲线"
        }
    }
}

public struct AlertRuleConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var threshold: Double
    public var sustainedSeconds: TimeInterval
    public var cooldownSeconds: TimeInterval

    public init(enabled: Bool, threshold: Double, sustainedSeconds: TimeInterval, cooldownSeconds: TimeInterval) {
        self.enabled = enabled
        self.threshold = threshold
        self.sustainedSeconds = sustainedSeconds
        self.cooldownSeconds = cooldownSeconds
    }
}

public struct AlertSettings: Codable, Sendable, Equatable {
    public var highTemp: AlertRuleConfig
    public var memoryPressure: AlertRuleConfig
    public var lowDiskGB: AlertRuleConfig
    public var fanZeroAtHighTemp: AlertRuleConfig
    public var systemNotificationsEnabled: Bool

    /// Defaults tuned against the all-core CPU average (every CPU core sensor), measured on an
    /// M5 Pro MacBook Pro (15-core CPU, 24 GB, 1 TB): idle average ~47 °C, hottest core ~50 °C,
    /// fans never stop at idle (minimum ~2,300 RPM).
    public static let `default` = AlertSettings(
        // Average ≥ 92 °C for a minute: the hottest cores are then in Apple silicon's throttling range;
        // short compile/export spikes are ignored. Repeat at most every 10 minutes.
        highTemp: AlertRuleConfig(enabled: true, threshold: 92, sustainedSeconds: 60, cooldownSeconds: 600),
        // "Warning" pressure that lasts two minutes, not the brief spikes of launching a large app.
        memoryPressure: AlertRuleConfig(enabled: true, threshold: 2, sustainedSeconds: 120, cooldownSeconds: 1800),
        // 50 GB keeps room for macOS updates and swap; disk space changes slowly, so remind every 6 hours.
        lowDiskGB: AlertRuleConfig(enabled: true, threshold: 50, sustainedSeconds: 60, cooldownSeconds: 21_600),
        // These fans keep turning at idle, so 0 RPM with a warm CPU means a stalled or failed fan.
        fanZeroAtHighTemp: AlertRuleConfig(enabled: true, threshold: 60, sustainedSeconds: 15, cooldownSeconds: 600),
        systemNotificationsEnabled: false
    )
}

public final class AppPreferences: @unchecked Sendable {
    public static let shared = AppPreferences()

    private let defaults = UserDefaults.standard
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private enum Keys {
        static let menuBarOrder = "macstat.prefs.menuBarOrder"
        static let enabledModules = "macstat.prefs.enabledMenuBarModules"
        static let iconOnly = "macstat.prefs.menuBarIconOnly"
        static let layoutMode = "macstat.prefs.menuBarLayoutMode"
        static let pinnedToggles = "macstat.prefs.pinnedQuickToggles"
        static let favoriteSensors = "macstat.prefs.favoriteSensorKeys"
        static let fanBasis = "macstat.prefs.fanPercentBasis"
        static let fanSleepPolicy = "macstat.prefs.fanSleepPolicy"
        static let fanWatchdog = "macstat.prefs.fanWatchdogEnabled"
        static let refreshInterval = "macstat.prefs.refreshInterval"
        static let adaptiveBattery = "macstat.prefs.adaptiveBatteryThrottle"
        static let timelineEnabled = "macstat.prefs.timelineHistoryEnabled"
        static let alertSettings = "macstat.prefs.alertSettings"
    }

    public init() {}

    private func notify() {
        NotificationCenter.default.post(name: .macStatPreferencesChanged, object: nil)
    }

    public var menuBarOrder: [MenuBarModule] {
        get {
            guard let raw = defaults.stringArray(forKey: Keys.menuBarOrder) else {
                return MenuBarModule.allCases
            }
            var list = raw.compactMap(MenuBarModule.init(rawValue:))
            for m in MenuBarModule.allCases where !list.contains(m) {
                list.append(m)
            }
            return list
        }
        set {
            defaults.set(newValue.map(\.rawValue), forKey: Keys.menuBarOrder)
            notify()
        }
    }

    public var enabledMenuBarModules: Set<MenuBarModule> {
        get {
            guard let raw = defaults.stringArray(forKey: Keys.enabledModules) else {
                return [.temperature]
            }
            return Set(raw.compactMap(MenuBarModule.init(rawValue:)))
        }
        set {
            defaults.set(newValue.map(\.rawValue), forKey: Keys.enabledModules)
            notify()
        }
    }

    public var menuBarShowIconOnly: Bool {
        get { defaults.bool(forKey: Keys.iconOnly) }
        set {
            defaults.set(newValue, forKey: Keys.iconOnly)
            notify()
        }
    }

    public var menuBarLayoutMode: MenuBarLayoutMode {
        get {
            guard let raw = defaults.string(forKey: Keys.layoutMode),
                  let mode = MenuBarLayoutMode(rawValue: raw) else { return .stacked }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.layoutMode)
            notify()
        }
    }

    public func applyMenuBarPreset(_ preset: MenuBarPreset) {
        switch preset {
        case .tempOnly:
            menuBarShowIconOnly = false
            enabledMenuBarModules = [.temperature]
            menuBarLayoutMode = .stacked
        case .performance:
            menuBarShowIconOnly = false
            enabledMenuBarModules = [.temperature, .cpu, .fan]
            menuBarOrder = [.temperature, .cpu, .fan, .gpu, .ram, .disk, .network, .battery]
            menuBarLayoutMode = .stacked
        case .full:
            menuBarShowIconOnly = false
            enabledMenuBarModules = [.temperature, .cpu, .ram, .network, .fan]
            menuBarOrder = [.temperature, .cpu, .ram, .network, .fan, .gpu, .disk, .battery]
            menuBarLayoutMode = .compact
        case .iconOnly:
            menuBarShowIconOnly = true
        }
    }

    public var pinnedQuickToggles: [QuickToggleID] {
        get {
            guard let raw = defaults.stringArray(forKey: Keys.pinnedToggles) else {
                return [.lowPower, .keepAwake, .darkMode, .lockScreen]
            }
            return raw.compactMap(QuickToggleID.init(rawValue:))
        }
        set {
            defaults.set(newValue.map(\.rawValue), forKey: Keys.pinnedToggles)
            notify()
        }
    }

    public var favoriteSensorKeys: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.favoriteSensors) ?? []) }
        set {
            defaults.set(Array(newValue), forKey: Keys.favoriteSensors)
            notify()
        }
    }

    public func toggleFavoriteSensor(_ key: String) {
        var set = favoriteSensorKeys
        if set.contains(key) {
            set.remove(key)
        } else {
            set.insert(key)
        }
        favoriteSensorKeys = set
    }

    /// Default is `.ofMax` (RPM / MaxRPM), matching hardware speed ratio.
    public var fanPercentBasis: FanPercentBasis {
        get {
            guard let raw = defaults.string(forKey: Keys.fanBasis),
                  let b = FanPercentBasis(rawValue: raw) else { return .ofMax }
            return b
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.fanBasis)
            notify()
        }
    }

    public var fanSleepPolicy: FanSleepPolicy {
        get {
            guard let raw = defaults.string(forKey: Keys.fanSleepPolicy),
                  let p = FanSleepPolicy(rawValue: raw) else { return .restoreAutoOnSleep }
            return p
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.fanSleepPolicy)
            notify()
        }
    }

    /// When on, the helper daemon restores automatic fan control if MacStat stops sending
    /// heartbeats (crash or force quit) while fans are under manual, max or curve control.
    public var fanWatchdogEnabled: Bool {
        get { defaults.object(forKey: Keys.fanWatchdog) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.fanWatchdog)
            notify()
        }
    }

    public var refreshInterval: TimeInterval {
        get {
            let v = defaults.double(forKey: Keys.refreshInterval)
            return v >= 1.0 ? v : 1.0
        }
        set {
            defaults.set(max(1.0, min(10.0, newValue)), forKey: Keys.refreshInterval)
            notify()
        }
    }

    public var adaptiveBatteryThrottle: Bool {
        get { defaults.object(forKey: Keys.adaptiveBattery) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.adaptiveBattery)
            notify()
        }
    }

    public var timelineHistoryEnabled: Bool {
        get { defaults.object(forKey: Keys.timelineEnabled) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.timelineEnabled)
            notify()
        }
    }

    public var alertSettings: AlertSettings {
        get {
            guard let data = defaults.data(forKey: Keys.alertSettings),
                  let s = try? decoder.decode(AlertSettings.self, from: data) else {
                return .default
            }
            return s
        }
        set {
            if let data = try? encoder.encode(newValue) {
                defaults.set(data, forKey: Keys.alertSettings)
            }
            notify()
        }
    }
}
