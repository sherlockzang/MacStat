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
    /// Circular buffer: `head` is the slot the next point is written to once the buffer is full.
    private var storage: [TimelinePoint] = []
    private var head = 0
    /// Bumped on every mutation so views can skip redundant redraws.
    private var revision: UInt64 = 0
    public let maxPoints: Int

    public init(maxPoints: Int = 300) {
        precondition(maxPoints > 0)
        self.maxPoints = maxPoints
        storage.reserveCapacity(maxPoints)
    }

    public func record(_ point: TimelinePoint) {
        queue.sync {
            if storage.count < maxPoints {
                storage.append(point)
            } else {
                storage[head] = point
                head = (head + 1) % maxPoints
            }
            revision &+= 1
        }
    }

    public func clear() {
        queue.sync {
            storage.removeAll(keepingCapacity: false)
            head = 0
            revision &+= 1
        }
    }

    /// Newest point without copying the whole history.
    public var lastPoint: TimelinePoint? {
        queue.sync {
            guard !storage.isEmpty else { return nil }
            return storage.count < maxPoints ? storage.last : storage[(head + maxPoints - 1) % maxPoints]
        }
    }

    public var currentRevision: UInt64 {
        queue.sync { revision }
    }

    /// Points in chronological order (oldest first).
    public func pointsSnapshot() -> [TimelinePoint] {
        queue.sync {
            guard storage.count == maxPoints, head != 0 else { return storage }
            return Array(storage[head...] + storage[..<head])
        }
    }
}
