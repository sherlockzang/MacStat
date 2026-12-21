import Foundation
import AppKit
import CSMC
import IOKit

public enum SensorGroup: Int, CaseIterable, Sendable {
    case core = 0
    case cpu = 1
    case gpu = 2
    case chassis = 3

    public var title: String {
        switch self {
        case .core: return "核心传感器"
        case .cpu: return "CPU 核心"
        case .gpu: return "GPU 核心"
        case .chassis: return "机身与风道"
        }
    }
}

public struct FanReading: Sendable, Equatable {
    public let index: Int
    public let actualRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    public let targetRPM: Double
    public let isManual: Bool

    public init(index: Int, actualRPM: Double, minRPM: Double, maxRPM: Double, targetRPM: Double, isManual: Bool) {
        self.index = index
        self.actualRPM = actualRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.isManual = isManual
    }

    /// Computes percentage using the explicit formula chosen by the user.
    public func actualPercent(basis: FanPercentBasis) -> Double {
        Self.percent(rpm: actualRPM, minRPM: minRPM, maxRPM: maxRPM, basis: basis)
    }

    public func targetPercent(basis: FanPercentBasis) -> Double {
        Self.percent(rpm: targetRPM, minRPM: minRPM, maxRPM: maxRPM, basis: basis)
    }

    public static func percent(rpm: Double, minRPM: Double, maxRPM: Double, basis: FanPercentBasis) -> Double {
        guard rpm > 1, maxRPM > 0 else { return 0 }
        switch basis {
        case .ofMax:
            return max(0.0, min(100.0, rpm / maxRPM * 100.0))
        case .adjustableRange:
            let span = max(1.0, maxRPM - minRPM)
            return max(0.0, min(100.0, (rpm - minRPM) / span * 100.0))
        }
    }

    /// Converts a slider percentage back into hardware RPM, respecting `[minRPM, maxRPM]` floor on Apple Silicon.
    public func targetRPM(forPercent percent: Double, basis: FanPercentBasis) -> Double {
        let p = max(0.0, min(100.0, percent))
        if p <= 0.5 { return 0.0 }
        switch basis {
        case .ofMax:
            return max(minRPM, min(maxRPM, (p / 100.0) * maxRPM))
        case .adjustableRange:
            return minRPM + (p / 100.0) * (maxRPM - minRPM)
        }
    }
}

public struct TempSensorReading: Sendable, Equatable, Identifiable {
    public var id: String { key }
    public let key: String
    public let label: String
    public let group: SensorGroup
    public let categoryOrder: Int
    public let celsius: Double

    /// Keys of readings MacStat derives itself (not SMC keys).
    public static let cpuAverageKey = "avg.cpu"
    public static let gpuAverageKey = "avg.gpu"

    /// True for derived rows such as "CPU 平均": they have no SMC key and must not feed group statistics.
    public var isComputed: Bool { key.hasPrefix("avg.") }

    public init(key: String, label: String, group: SensorGroup, categoryOrder: Int, celsius: Double) {
        self.key = key
        self.label = label
        self.group = group
        self.categoryOrder = categoryOrder
        self.celsius = celsius
    }
}

public struct SMCQuickSummary: Sendable, Equatable {
    public let cpuTemp: Double?
    public let nandTemp: Double?
    public let fans: [FanReading]

    public init(cpuTemp: Double?, nandTemp: Double?, fans: [FanReading]) {
        self.cpuTemp = cpuTemp
        self.nandTemp = nandTemp
        self.fans = fans
    }
}

private struct DiscoveredSensor: Sendable {
    let key: UInt32
    let keyString: String
    let label: String
    let group: SensorGroup
    let categoryOrder: Int
    let isCPU: Bool
    let isNAND: Bool
}

public enum SMCValueCodec {
    public static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    public static func fromFourCC(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    public static func decodeNumeric(typeFourCC: UInt32, bytes: [UInt8]) -> Double? {
        let dt = fromFourCC(typeFourCC)
        switch dt {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) |
                       (UInt32(bytes[1]) << 8) |
                       (UInt32(bytes[2]) << 16) |
                       (UInt32(bytes[3]) << 24)
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let val = (UInt32(bytes[0]) << 24) |
                      (UInt32(bytes[1]) << 16) |
                      (UInt32(bytes[2]) << 8) |
                      UInt32(bytes[3])
            return Double(val)
        default:
            return nil
        }
    }

    public static func encodeFloatLE(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF)
        ]
    }
}

public final class SMCService: @unchecked Sendable {
    public static let shared = SMCService()

    private let queue = DispatchQueue(label: "local.macstat.smc")
    private var conn: io_connect_t = 0
    private var fanCount: Int = 0
    private var fanModeKeys: [UInt32] = []
    /// Per-fan FourCC keys (actual, min, max, target), computed once instead of on every read.
    private var fanKeys: [(ac: UInt32, mn: UInt32, mx: UInt32, tg: UInt32)] = []
    private var discoveredSensors: [DiscoveredSensor] = []
    private var cpuKeys: [UInt32] = []
    private var nandKeys: [UInt32] = []
    private var initialized = false

    public var isAvailable: Bool {
        queue.sync {
            ensureInitialized()
            return conn != 0
        }
    }

    public static func detectCompetingFanApps() -> [String] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let suspects: [(bundleSubstr: String, name: String)] = [
            ("com.better365.iFan", "iFan"),
            ("com.crystalidea.macsfancontrol", "Macs Fan Control"),
            ("com.tunabellysoftware.tgpro", "TG Pro"),
            ("com.eidac.smcFanControl", "smcFanControl")
        ]
        var found: [String] = []
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != selfPID {
            let bid = app.bundleIdentifier ?? ""
            for s in suspects where bid.localizedCaseInsensitiveContains(s.bundleSubstr) {
                if !found.contains(s.name) {
                    found.append(s.name)
                }
            }
        }
        return found
    }

    public init() {}

    deinit {
        if conn != 0 {
            csmc_close(conn)
        }
    }

    private func ensureInitialized() {
        guard !initialized else { return }
        initialized = true
        var c: io_connect_t = 0
        guard csmc_open(&c) == kIOReturnSuccess else { return }
        conn = c

        if let fnum = readNumber(key: SMCValueCodec.fourCC("FNum")) {
            fanCount = max(0, min(4, Int(fnum)))
        } else {
            fanCount = 0
        }

        // Apple Silicon M5 Pro uses lowercase F%dmd (fall back to F%dMd).
        fanModeKeys = (0..<fanCount).map { idx in
            let lower = SMCValueCodec.fourCC("F\(idx)md")
            var dt: UInt32 = 0, ds: UInt32 = 0, attrs: UInt8 = 0
            if csmc_get_key_info(conn, lower, &dt, &ds, &attrs) == kIOReturnSuccess {
                return lower
            }
            return SMCValueCodec.fourCC("F\(idx)Md")
        }

        fanKeys = (0..<fanCount).map { idx in
            (SMCValueCodec.fourCC("F\(idx)Ac"), SMCValueCodec.fourCC("F\(idx)Mn"),
             SMCValueCodec.fourCC("F\(idx)Mx"), SMCValueCodec.fourCC("F\(idx)Tg"))
        }

        discoverTemperatureSensors()
    }

    private func readRaw(key: UInt32) -> (type: UInt32, bytes: [UInt8])? {
        guard conn != 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 32)
        var sz: UInt32 = 32
        var dt: UInt32 = 0
        let kr = csmc_read_key(conn, key, &buf, &sz, &dt)
        guard kr == kIOReturnSuccess else { return nil }
        return (dt, Array(buf.prefix(Int(sz))))
    }

    private func readNumber(key: UInt32) -> Double? {
        guard let raw = readRaw(key: key) else { return nil }
        return SMCValueCodec.decodeNumeric(typeFourCC: raw.type, bytes: raw.bytes)
    }

    private func discoverTemperatureSensors() {
        var keyCount: UInt32 = 0
        guard csmc_get_key_count(conn, &keyCount) == kIOReturnSuccess else { return }

        var rawTemps: [(String, UInt32, Double)] = []
        let fltType = SMCValueCodec.fourCC("flt ")
        let sp78Type = SMCValueCodec.fourCC("sp78")

        for i in 0..<keyCount {
            var key: UInt32 = 0
            guard csmc_get_key_at_index(conn, i, &key) == kIOReturnSuccess else { continue }
            let firstByte = UInt8((key >> 24) & 0xFF)
            guard firstByte == UInt8(ascii: "T") else { continue }

            var dt: UInt32 = 0, ds: UInt32 = 0, attrs: UInt8 = 0
            guard csmc_get_key_info(conn, key, &dt, &ds, &attrs) == kIOReturnSuccess else { continue }
            guard (dt == fltType && ds == 4) || (dt == sp78Type && ds == 2) else { continue }

            guard let val = readNumber(key: key), val > 15.0, val < 110.0 else { continue }
            rawTemps.append((SMCValueCodec.fromFourCC(key), key, val))
        }

        var batteryIdx = 0
        var nandIdx = 0
        var superIdx = 0
        var perfIdx = 0
        var gpuIdx = 0
        var sensors: [DiscoveredSensor] = []

        rawTemps.sort { $0.0 < $1.0 }

        for (ks, k, _) in rawTemps {
            if ks.hasPrefix("TB") && ks.hasSuffix("T") {
                batteryIdx += 1
                if batteryIdx <= 2 {
                    let label = batteryIdx == 1 ? "电池" : "电池 \(batteryIdx)"
                    sensors.append(DiscoveredSensor(key: k, keyString: ks, label: label, group: .core, categoryOrder: 0, isCPU: false, isNAND: false))
                }
            } else if ks == "TW0P" {
                sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "Wi-Fi 模块", group: .core, categoryOrder: 1, isCPU: false, isNAND: false))
            } else if ks == "TH0a" || ks == "TH0b" || ks == "TH0x" {
                nandIdx += 1
                let label = nandIdx == 1 ? "固态硬盘" : "固态硬盘 \(nandIdx)"
                sensors.append(DiscoveredSensor(key: k, keyString: ks, label: label, group: .core, categoryOrder: 2, isCPU: false, isNAND: true))
            } else if ks == "Ts0P" || ks == "Ts1P" {
                let idx = ks == "Ts0P" ? 1 : 2
                sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "掌托 \(idx)", group: .chassis, categoryOrder: 10, isCPU: false, isNAND: false))
            } else if ks.hasPrefix("Ts") {
                superIdx += 1
                if superIdx <= 12 {
                    sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "CPU 超级核心 \(superIdx)", group: .cpu, categoryOrder: 4, isCPU: true, isNAND: false))
                }
            } else if ks.hasPrefix("Tp") {
                perfIdx += 1
                if perfIdx <= 16 {
                    sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "CPU 性能核心 \(perfIdx)", group: .cpu, categoryOrder: 5, isCPU: true, isNAND: false))
                }
            } else if ks.hasPrefix("Tg") {
                gpuIdx += 1
                if gpuIdx <= 12 {
                    sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "GPU 核心 \(gpuIdx)", group: .gpu, categoryOrder: 7, isCPU: false, isNAND: false))
                }
            } else if ks == "TaLP" {
                sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "左侧风道", group: .chassis, categoryOrder: 8, isCPU: false, isNAND: false))
            } else if ks == "TaRF" {
                sensors.append(DiscoveredSensor(key: k, keyString: ks, label: "右侧风道", group: .chassis, categoryOrder: 9, isCPU: false, isNAND: false))
            }
        }

        let firstNANDKey = sensors.first(where: \.isNAND)?.key
        let filtered = sensors.filter { !$0.isNAND || $0.key == firstNANDKey }
        discoveredSensors = filtered.sorted {
            if $0.categoryOrder != $1.categoryOrder { return $0.categoryOrder < $1.categoryOrder }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }

        // Every CPU core sensor, the same set behind the "CPU 平均" row. (Taking only the first 8 picked
        // performance cores alone, since their keys sort first, and read ~5 °C hotter than the true average.)
        cpuKeys = sensors.filter(\.isCPU).map(\.key)
        nandKeys = sensors.filter(\.isNAND).prefix(1).map(\.key)

        if cpuKeys.isEmpty {
            let fallback = rawTemps.filter { $0.0.hasPrefix("Tm") || $0.0.hasPrefix("TC") }.prefix(6)
            cpuKeys = fallback.map { $0.1 }
            for (idx, item) in fallback.enumerated() {
                discoveredSensors.append(DiscoveredSensor(key: item.1, keyString: item.0, label: "CPU 核心 \(idx + 1)", group: .cpu, categoryOrder: 4, isCPU: true, isNAND: false))
            }
        }
    }

    public func readQuickSummary() -> SMCQuickSummary {
        queue.sync {
            ensureInitialized()
            let fans = readFansUnlocked()
            // Same plausibility range as readAllTemperatures(), so this equals the list's "CPU 平均".
            let cpuTemps = cpuKeys.compactMap { readNumber(key: $0) }.filter { $0 > 10 && $0 < 120 }
            let cpuAvg: Double? = cpuTemps.isEmpty ? nil : (cpuTemps.reduce(0, +) / Double(cpuTemps.count))
            let nandTemp = nandKeys.compactMap { readNumber(key: $0) }.first { $0 > 10 && $0 < 100 }
            return SMCQuickSummary(cpuTemp: cpuAvg, nandTemp: nandTemp, fans: fans)
        }
    }

    public func readFans() -> [FanReading] {
        queue.sync {
            ensureInitialized()
            return readFansUnlocked()
        }
    }

    private func readFansUnlocked() -> [FanReading] {
        guard conn != 0, fanCount > 0 else { return [] }
        var list: [FanReading] = []
        list.reserveCapacity(fanCount)
        for idx in 0..<fanCount {
            let keys = fanKeys[idx]
            let ac = readNumber(key: keys.ac) ?? 0
            let mn = readNumber(key: keys.mn) ?? 1200
            let mx = readNumber(key: keys.mx) ?? 7000
            let tg = readNumber(key: keys.tg) ?? 0
            let md = Int(readNumber(key: fanModeKeys[idx]) ?? 0)
            list.append(FanReading(index: idx, actualRPM: max(0, ac), minRPM: mn, maxRPM: max(mn + 1, mx), targetRPM: max(0, tg), isManual: md != 0))
        }
        return list
    }

    public func readAllTemperatures() -> [TempSensorReading] {
        queue.sync {
            ensureInitialized()
            var out: [TempSensorReading] = []
            out.reserveCapacity(discoveredSensors.count)
            for sensor in discoveredSensors {
                if let val = readNumber(key: sensor.key), val > 10, val < 120 {
                    out.append(TempSensorReading(key: sensor.keyString, label: sensor.label, group: sensor.group, categoryOrder: sensor.categoryOrder, celsius: val))
                }
            }
            Self.insertAverage(into: &out, group: .cpu, key: TempSensorReading.cpuAverageKey, label: "CPU 平均", order: 3)
            Self.insertAverage(into: &out, group: .gpu, key: TempSensorReading.gpuAverageKey, label: "GPU 平均", order: 6)
            return out
        }
    }

    /// Adds a derived "平均" row just before the first reading of `group` (nothing if the group is empty).
    static func insertAverage(into readings: inout [TempSensorReading], group: SensorGroup, key: String, label: String, order: Int) {
        let values = readings.filter { $0.group == group && !$0.isComputed }.map(\.celsius)
        guard !values.isEmpty, let index = readings.firstIndex(where: { $0.group == group }) else { return }
        let average = values.reduce(0, +) / Double(values.count)
        readings.insert(TempSensorReading(key: key, label: label, group: group, categoryOrder: order, celsius: average), at: index)
    }

    public func electricalReadings(_ keys: [String]) -> [String: Double] {
        queue.sync {
            ensureInitialized()
            var readings = [String: Double]()
            for key in keys where key.utf8.count == 4 {
                readings[key] = readNumber(key: SMCValueCodec.fourCC(key))
            }
            return readings
        }
    }
}
