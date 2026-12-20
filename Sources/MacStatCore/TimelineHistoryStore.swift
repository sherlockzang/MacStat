import Foundation

public struct TimelinePoint: Sendable {
    public let timestamp: Date
    public let cpuPercent: Double
    public let gpuPercent: Double
    public let cpuTemp: Double?
    public let fanPercent: Double
    public let memoryPressure: Int // 1=normal, 2=warning, 4=critical
    public let ramUsedPercent: Double
    public let batteryWatts: Double?
    public let topProcesses: [ProcessSample]

    public init(
        timestamp: Date,
        cpuPercent: Double,
        gpuPercent: Double,
        cpuTemp: Double?,
        fanPercent: Double,
        memoryPressure: Int,
        ramUsedPercent: Double,
        batteryWatts: Double?,
        topProcesses: [ProcessSample]
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.gpuPercent = gpuPercent
        self.cpuTemp = cpuTemp
        self.fanPercent = fanPercent
        self.memoryPressure = memoryPressure
        self.ramUsedPercent = ramUsedPercent
        self.batteryWatts = batteryWatts
        self.topProcesses = topProcesses
    }
}

public final class TimelineHistoryStore: @unchecked Sendable {
    public static let shared = TimelineHistoryStore()

    private let queue = DispatchQueue(label: "local.macstat.timeline")
    private var storage: [TimelinePoint] = []
    public let maxPoints: Int

    public init(maxPoints: Int = 300) {
        self.maxPoints = maxPoints
        storage.reserveCapacity(maxPoints)
    }

    public func record(_ point: TimelinePoint) {
        queue.sync {
            if storage.count >= maxPoints {
                storage.removeFirst(storage.count - maxPoints + 1)
            }
            storage.append(point)
        }
    }

    public func clear() {
        queue.sync {
            storage.removeAll(keepingCapacity: false)
        }
    }

    public func pointsSnapshot() -> [TimelinePoint] {
        queue.sync { storage }
    }
}
