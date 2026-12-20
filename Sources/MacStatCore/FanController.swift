import Foundation

public enum FanMode: Int, Codable, Sendable {
    case system = 0
    case max = 1
    case manual = 2
    case custom = 3

    public var title: String {
        switch self {
        case .system: return "系统自动"
        case .max: return "全速"
        case .manual: return "手动"
        case .custom: return "曲线"
        }
    }
}

public final class FanController: @unchecked Sendable {
    public static let shared = FanController()

    private let defaults = UserDefaults.standard
    private let modeKey = "macstat.fan.mode"
    private let curveKey = "macstat.fan.curvePoints"
    private let restoreOnQuitKey = "macstat.fan.restoreAutoOnQuit"
    private let syncFansKey = "macstat.fan.syncFans"

    private let helper = HelperClient.shared
    private let smc = SMCService.shared
    public let curveEngine: CustomCurveEngine

    private var debounceWorkItems: [Int: DispatchWorkItem] = [:]
    public var manualTargets: [Int: Double] = [:] // fanIndex -> percent 0..100 (in active FanPercentBasis)
    public var lastErrorMessage: String?
    public var lastStatusNote: String?

    public var onError: (@Sendable (String) -> Void)?

    public var mode: FanMode {
        didSet {
            defaults.set(mode.rawValue, forKey: modeKey)
            curveEngine.resetState()
        }
    }

    public var restoreAutoOnQuit: Bool {
        get { defaults.object(forKey: restoreOnQuitKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: restoreOnQuitKey) }
    }

    public var syncFans: Bool {
        get { defaults.object(forKey: syncFansKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: syncFansKey) }
    }

    public init() {
        let savedMode = FanMode(rawValue: defaults.integer(forKey: modeKey)) ?? .system
        self.mode = savedMode
        if let data = defaults.data(forKey: curveKey),
           let decoded = try? JSONDecoder().decode([FanCurvePoint].self, from: data),
           decoded.count >= 2 {
            self.curveEngine = CustomCurveEngine(points: decoded)
        } else {
            self.curveEngine = CustomCurveEngine()
        }
    }

    public func saveCurvePoints(_ points: [FanCurvePoint]) {
        curveEngine.points = points
        curveEngine.resetState()
        if let data = try? JSONEncoder().encode(curveEngine.points) {
            defaults.set(data, forKey: curveKey)
        }
    }

    @MainActor
    public func applyMode(
        _ newMode: FanMode,
        fans: [FanReading],
        currentCPUTemp: Double?,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        let previousMode = mode
        let basis = AppPreferences.shared.fanPercentBasis
        mode = newMode
        lastErrorMessage = nil

        switch newMode {
        case .system:
            manualTargets.removeAll()
            lastStatusNote = "由 macOS 自动管理风扇转速"
            helper.sendAsync(.autoAll) { [weak self] res in
                DispatchQueue.main.async {
                    switch res {
                    case .success:
                        completion?(true)
                    case let .failure(err):
                        self?.mode = previousMode
                        self?.lastErrorMessage = err.localizedDescription
                        if !err.localizedDescription.contains("-128") {
                            self?.onError?(err.localizedDescription)
                        }
                        completion?(false)
                    }
                }
            }
        case .max:
            guard !fans.isEmpty else {
                completion?(true)
                return
            }
            let group = DispatchGroup()
            final class ResultBox: @unchecked Sendable { var ok = true; var errMsg: String? }
            let box = ResultBox()
            for fan in fans {
                group.enter()
                let rpm = Int(fan.maxRPM.rounded())
                helper.sendAsync(.setFan(index: fan.index, manual: true, rpm: rpm)) { res in
                    if case let .failure(err) = res {
                        box.ok = false
                        box.errMsg = err.localizedDescription
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                if box.ok {
                    for fan in fans { self?.manualTargets[fan.index] = 100 }
                    self?.lastStatusNote = "已锁定最高转速，退出/睡眠时按策略恢复"
                    completion?(true)
                } else {
                    self?.mode = previousMode
                    self?.lastErrorMessage = box.errMsg
                    if let msg = box.errMsg, !msg.contains("-128") {
                        self?.onError?(msg)
                    }
                    completion?(false)
                }
            }
        case .manual:
            for fan in fans where manualTargets[fan.index] == nil {
                manualTargets[fan.index] = fan.isManual ? fan.targetPercent(basis: basis) : fan.actualPercent(basis: basis)
            }
            lastStatusNote = syncFans ? "手动模式 · 双风扇同步调节" : "手动模式 · 独立调节"
            completion?(true)
        case .custom:
            lastStatusNote = "自定义温控曲线（需免密服务）"
            if let temp = currentCPUTemp {
                evaluateCustomCurve(tempC: temp, fans: fans)
            }
            completion?(true)
        }
    }

    public func setManualPercent(_ percent: Double, for fan: FanReading, allFans: [FanReading]) {
        let clamped = max(0, min(100, percent))
        let basis = AppPreferences.shared.fanPercentBasis
        let targets = syncFans ? allFans : [fan]
        for t in targets {
            manualTargets[t.index] = clamped
        }
        mode = .manual
        lastErrorMessage = nil

        for t in targets {
            debounceWorkItems[t.index]?.cancel()
            let rpm = Int(t.targetRPM(forPercent: clamped, basis: basis).rounded())
            let fanIndex = t.index
            let item = DispatchWorkItem { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.helper.sendAsync(.setFan(index: fanIndex, manual: true, rpm: rpm)) { [weak strongSelf] res in
                    if case let .failure(err) = res {
                        strongSelf?.lastErrorMessage = err.localizedDescription
                        if !err.localizedDescription.contains("-128") {
                            strongSelf?.onError?(err.localizedDescription)
                        }
                    }
                }
            }
            debounceWorkItems[t.index] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
        }
    }

    public func evaluateCustomCurve(tempC: Double, fans: [FanReading]) {
        guard mode == .custom, helper.isDaemonInstalled, !fans.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        let first = fans[0]
        guard let targetRPM = curveEngine.evaluateWriteRPM(tempC: tempC, minRPM: first.minRPM, maxRPM: first.maxRPM, now: now) else {
            return
        }
        if targetRPM <= 0.5 {
            helper.sendAsync(.autoAll, allowAdminPrompt: false)
        } else {
            let pct = curveEngine.targetPercent(forTemp: tempC)
            let basis = AppPreferences.shared.fanPercentBasis
            for fan in fans {
                let rpm = Int(fan.targetRPM(forPercent: pct, basis: basis).rounded())
                helper.sendAsync(.setFan(index: fan.index, manual: true, rpm: rpm), allowAdminPrompt: false)
            }
        }
    }

    public func handleWillSleep() {
        guard AppPreferences.shared.fanSleepPolicy == .restoreAutoOnSleep else { return }
        guard helper.isDaemonInstalled else { return }
        if mode != .system {
            try? helper.send(.autoAll, allowAdminPrompt: false)
            lastStatusNote = "睡眠前已自动恢复系统风扇策略"
        }
    }

    public func handleDidWake(fans: [FanReading], currentCPUTemp: Double?) {
        guard helper.isDaemonInstalled else { return }
        if AppPreferences.shared.fanSleepPolicy == .reapplyOnWake {
            let basis = AppPreferences.shared.fanPercentBasis
            switch mode {
            case .system:
                break
            case .max:
                for fan in fans {
                    helper.sendAsync(.setFan(index: fan.index, manual: true, rpm: Int(fan.maxRPM.rounded())), allowAdminPrompt: false)
                }
            case .manual:
                for fan in fans {
                    let pct = manualTargets[fan.index] ?? 0
                    let rpm = Int(fan.targetRPM(forPercent: pct, basis: basis).rounded())
                    helper.sendAsync(.setFan(index: fan.index, manual: true, rpm: rpm), allowAdminPrompt: false)
                }
            case .custom:
                if let temp = currentCPUTemp {
                    curveEngine.resetState()
                    evaluateCustomCurve(tempC: temp, fans: fans)
                }
            }
            lastStatusNote = "唤醒后已恢复风扇设置"
        } else if mode != .system {
            // If policy was restoreAutoOnSleep, reflect system auto honestly
            mode = .system
            manualTargets.removeAll()
            lastStatusNote = "睡眠恢复后已切回系统自动"
        }
    }

    public func restoreAutoIfNeededOnQuit() {
        guard restoreAutoOnQuit, helper.isDaemonInstalled else { return }
        let anyManual = smc.readFans().contains(where: \.isManual)
        if mode != .system || anyManual {
            try? helper.send(.autoAll, allowAdminPrompt: false)
        }
    }
}
