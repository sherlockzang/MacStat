import IOKit.ps
import Foundation
import IOKit

public struct BatteryMetrics: Sendable, Equatable {
    public let isPresent: Bool
    public let percent: Int
    public let isExternalConnected: Bool
    public let isCharging: Bool
    public let isFullyCharged: Bool
    public let cycleCount: Int?
    public let designCycleCount: Int?
    public let rawMaxCapacityMah: Int?
    public let designCapacityMah: Int?
    public let currentCapacityMah: Int?
    public let healthPercent: Double?
    public let voltageV: Double?
    public let amperageA: Double?
    public let batteryPowerW: Double?
    public let systemLoadW: Double?
    public let adapterWatts: Int?
    /// System-reported minutes remaining (nil when unavailable / 65535).
    public let systemTimeRemainingMin: Int?
    /// Locally estimated minutes remaining based on rolling discharge wattage (clearly tagged as estimate).
    public let estimatedTimeRemainingMin: Int?

    public static let unavailable = BatteryMetrics(
        isPresent: false, percent: 0, isExternalConnected: true, isCharging: false, isFullyCharged: false,
        cycleCount: nil, designCycleCount: nil, rawMaxCapacityMah: nil, designCapacityMah: nil,
        currentCapacityMah: nil, healthPercent: nil, voltageV: nil, amperageA: nil,
        batteryPowerW: nil, systemLoadW: nil, adapterWatts: nil,
        systemTimeRemainingMin: nil, estimatedTimeRemainingMin: nil
    )

    public var statusDescription: String {
        guard isPresent else { return "无电池" }
        if isCharging { return "充电中" }
        if isExternalConnected && isFullyCharged { return "已充满" }
        if isExternalConnected { return "电源供电" }
        return "电池供电"
    }
}

public final class BatteryCollector: @unchecked Sendable {
    public static let shared = BatteryCollector()

    private let queue = DispatchQueue(label: "local.macstat.battery")
    private var recentDischargeWatts = RingBuffer<Double>(capacity: 12, repeating: 0)
    private var dischargeSamples = 0

    public init() {}

    public func read() -> BatteryMetrics {
        queue.sync {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            guard service != 0 else { return .unavailable }
            defer { IOObjectRelease(service) }

            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                  let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
                return .unavailable
            }

            let percent = (dict["CurrentCapacity"] as? NSNumber)?.intValue ?? 0
            let external = (dict["ExternalConnected"] as? NSNumber)?.boolValue ?? false
            let charging = (dict["IsCharging"] as? NSNumber)?.boolValue ?? false
            let cycle = (dict["CycleCount"] as? NSNumber)?.intValue
            let designCycle = (dict["DesignCycleCount9C"] as? NSNumber)?.intValue

            let batData = dict["BatteryData"] as? [String: Any]
            let fullyCharged = (batData?["FullyCharged"] as? NSNumber)?.boolValue ?? (dict["FullyCharged"] as? NSNumber)?.boolValue ?? false
            let rawMax = (batData?["AppleRawMaxCapacity"] as? NSNumber)?.intValue
            let designCap = (batData?["DesignCapacity"] as? NSNumber)?.intValue
            let curCap = (batData?["AppleRawCurrentCapacity"] as? NSNumber)?.intValue

            let health: Double? = {
                guard let rm = rawMax, let dc = designCap, dc > 0 else { return nil }
                return min(100.0, max(0.0, Double(rm) / Double(dc) * 100.0))
            }()

            let voltageMV = (dict["Voltage"] as? NSNumber)?.doubleValue
            let voltageV = voltageMV.map { $0 / 1000.0 }

            let ampSigned: Double? = {
                guard let num = dict["Amperage"] as? NSNumber else { return nil }
                let raw = Int64(bitPattern: num.uint64Value)
                return Double(raw) / 1000.0
            }()

            let telemetry = dict["PowerTelemetryData"] as? [String: Any]
            let systemLoadW: Double? = (telemetry?["SystemLoad"] as? NSNumber).map { Double($0.int64Value) / 1000.0 }
            let batteryPowerW: Double? = {
                if let bp = telemetry?["BatteryPower"] as? NSNumber {
                    let signed = Int64(bitPattern: bp.uint64Value)
                    return Double(signed) / 1000.0
                }
                if let v = voltageV, let a = ampSigned {
                    return v * a
                }
                return nil
            }()

            let adapter = dict["AdapterDetails"] as? [String: Any]
            let adapterWatts = (adapter?["Watts"] as? NSNumber)?.intValue

            let seconds = IOPSGetTimeRemainingEstimate()
            let sysTime = !external && !charging && seconds.isFinite && seconds > 0
                ? Int(seconds / 60) : nil

            // Local rolling discharge estimate (only on battery, clearly labeled as estimate).
            var estMinutes: Int? = nil
            if !external, let bp = batteryPowerW, bp < -0.5 {
                let drawW = abs(bp)
                recentDischargeWatts.push(drawW)
                dischargeSamples = min(12, dischargeSamples + 1)
                let avgW = recentDischargeWatts.values.suffix(dischargeSamples).reduce(0, +) / Double(dischargeSamples)
                if avgW > 0.5, let cc = curCap, let v = voltageV, v > 5 {
                    let whLeft = (Double(cc) / 1000.0) * v
                    estMinutes = max(1, Int((whLeft / avgW) * 60.0))
                }
            } else if external {
                dischargeSamples = 0
            }

            return BatteryMetrics(
                isPresent: true,
                percent: max(0, min(100, percent)),
                isExternalConnected: external,
                isCharging: charging,
                isFullyCharged: fullyCharged,
                cycleCount: cycle,
                designCycleCount: designCycle,
                rawMaxCapacityMah: rawMax,
                designCapacityMah: designCap,
                currentCapacityMah: curCap,
                healthPercent: health,
                voltageV: voltageV,
                amperageA: ampSigned,
                batteryPowerW: batteryPowerW,
                systemLoadW: systemLoadW,
                adapterWatts: adapterWatts,
                systemTimeRemainingMin: sysTime,
                estimatedTimeRemainingMin: estMinutes
            )
        }
    }
}
