import Foundation
import Darwin

public struct ProcessSample: Sendable, Equatable {
    public let pid: Int32
    public let name: String
    public let cpuPercent: Double
    public let memoryMB: Double

    public init(pid: Int32, name: String, cpuPercent: Double, memoryMB: Double) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
    }
}

public final class ProcessSampler: @unchecked Sendable {
    public static let shared = ProcessSampler()

    private let queue = DispatchQueue(label: "local.macstat.procs")
    private var prevCPUTicks: [pid_t: UInt64] = [:]
    private var prevTimestamp: CFAbsoluteTime = 0
    private let ticksToSeconds: Double
    private let cpuCount: Double

    public init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        ticksToSeconds = tb.denom > 0 ? (Double(tb.numer) / Double(tb.denom)) / 1_000_000_000.0 : 1e-9
        cpuCount = Double(max(1, ProcessInfo.processInfo.processorCount))
    }

    public func sampleTop(limit: Int = 5) -> [ProcessSample] {
        queue.sync {
            let estimated = proc_listallpids(nil, 0)
            guard estimated > 0 else { return [] }
            var pids = [pid_t](repeating: 0, count: Int(estimated) + 32)
            let bytesReturned = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
            guard bytesReturned > 0 else { return [] }
            let count = Int(bytesReturned) / MemoryLayout<pid_t>.stride

            let now = CFAbsoluteTimeGetCurrent()
            let dt = prevTimestamp > 0 ? max(0.05, now - prevTimestamp) : 0
            let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.stride)

            var nextTicks: [pid_t: UInt64] = [:]
            nextTicks.reserveCapacity(count)

            var samples: [ProcessSample] = []
            samples.reserveCapacity(128)

            var nameBuf = [CChar](repeating: 0, count: 256)

            for i in 0..<count {
                let pid = pids[i]
                if pid <= 0 { continue }

                var ti = proc_taskinfo()
                guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, taskInfoSize) == taskInfoSize else { continue }

                let totalTicks = ti.pti_total_user &+ ti.pti_total_system
                nextTicks[pid] = totalTicks

                var cpuPct: Double = 0
                if dt > 0, let prev = prevCPUTicks[pid], totalTicks >= prev {
                    let deltaSec = Double(totalTicks - prev) * ticksToSeconds
                    cpuPct = min(100.0 * cpuCount, (deltaSec / dt) * 100.0)
                }

                let memMB = Double(ti.pti_resident_size) / 1_048_576.0
                if memMB < 10 && cpuPct < 0.5 { continue }

                nameBuf[0] = 0
                proc_name(pid, &nameBuf, 256)
                let nameBytes = nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                let name = String(decoding: nameBytes, as: UTF8.self)
                if name.isEmpty { continue }

                samples.append(ProcessSample(pid: pid, name: name, cpuPercent: cpuPct, memoryMB: memMB))
            }

            prevCPUTicks = nextTicks
            prevTimestamp = now

            // Rank primarily by CPU % when active, breaking ties with resident memory.
            samples.sort {
                if abs($0.cpuPercent - $1.cpuPercent) > 1.0 {
                    return $0.cpuPercent > $1.cpuPercent
                }
                return $0.memoryMB > $1.memoryMB
            }
            return Array(samples.prefix(limit))
        }
    }

    public func reset() {
        queue.sync {
            prevCPUTicks.removeAll()
            prevTimestamp = 0
        }
    }
}
