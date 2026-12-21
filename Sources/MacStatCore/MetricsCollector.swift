import Foundation
import IOKit
import Darwin

public enum MemoryPressureLevel: Int, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var title: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "严重"
        }
    }
}

public struct CPUMetrics: Sendable {
    public let chipName: String
    public let userPercent: Double
    public let systemPercent: Double
    public let idlePercent: Double
    public let temperature: Double?
}

public struct GPUMetrics: Sendable {
    public let name: String
    public let coreCount: Int
    public let devicePercent: Double
    public let rendererPercent: Double
    public let tilerPercent: Double
}

public struct DiskMetrics: Sendable {
    public let volumeName: String
    public let availableBytes: UInt64
    public let totalBytes: UInt64
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double
    public let temperature: Double?
    public let usedFraction: Double
    public let fileSystem: String
}

public struct RAMMetrics: Sendable {
    public let availableBytes: UInt64
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let usedFraction: Double
}

public struct NetworkMetrics: Sendable {
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double
    public let interfaceName: String
    public let ipAddress: String
}

public struct SystemSnapshot: Sendable {
    public let cpu: CPUMetrics
    public let gpu: GPUMetrics
    public let disk: DiskMetrics
    public let ram: RAMMetrics
    public let memoryPressure: MemoryPressureLevel
    public let network: NetworkMetrics
    public let battery: BatteryMetrics
    public let fans: [FanReading]
    public let uptimeSeconds: TimeInterval
    public let selfFootprintMB: Double
    public let sampledAt: Date
}

public struct MenuBarSample: Sendable {
    public let cpuTemp: Double?
    public let cpuPercent: Double?
    public let gpuPercent: Double?
    public let ramUsedPercent: Double?
    public let diskFreeGB: Double?
    public let netDownBps: Double?
    public let netUpBps: Double?
    public let fanRPM: Double?
    public let batteryPercent: Int?
    public let batteryCharging: Bool

    public init(
        cpuTemp: Double?,
        cpuPercent: Double?,
        gpuPercent: Double?,
        ramUsedPercent: Double?,
        diskFreeGB: Double?,
        netDownBps: Double?,
        netUpBps: Double?,
        fanRPM: Double?,
        batteryPercent: Int?,
        batteryCharging: Bool
    ) {
        self.cpuTemp = cpuTemp
        self.cpuPercent = cpuPercent
        self.gpuPercent = gpuPercent
        self.ramUsedPercent = ramUsedPercent
        self.diskFreeGB = diskFreeGB
        self.netDownBps = netDownBps
        self.netUpBps = netUpBps
        self.fanRPM = fanRPM
        self.batteryPercent = batteryPercent
        self.batteryCharging = batteryCharging
    }
}

public final class MetricsCollector: @unchecked Sendable {
    public static let shared = MetricsCollector()

    private let queue = DispatchQueue(label: "local.macstat.metrics")
    private let smc = SMCService.shared
    private let batteryCollector = BatteryCollector.shared

    private var prevCPUInfo: processor_info_array_t?
    private var prevCPUInfoCount: mach_msg_type_number_t = 0
    private var prevNumCPUs: natural_t = 0

    private var prevDiskRead: UInt64 = 0
    private var prevDiskWrite: UInt64 = 0
    private var prevDiskTime: CFAbsoluteTime = 0

    private var prevNetIn: UInt64 = 0
    private var prevNetOut: UInt64 = 0
    private var prevNetTime: CFAbsoluteTime = 0

    private var cachedChipName: String = "Apple Silicon"
    private var cachedGPUName: String = "Apple GPU"
    private var cachedGPUCores: Int = 0
    private var cachedTotalRAM: UInt64 = 0
    private var cachedPageSize: UInt64 = 0

    public var cpuUserHistory = RingBuffer<Double>(capacity: 48, repeating: 0)
    public var cpuSysHistory = RingBuffer<Double>(capacity: 48, repeating: 0)
    public var gpuDeviceHistory = RingBuffer<Double>(capacity: 48, repeating: 0)
    public var gpuRendererHistory = RingBuffer<Double>(capacity: 48, repeating: 0)
    public var gpuTilerHistory = RingBuffer<Double>(capacity: 48, repeating: 0)

    public init() {
        cachedChipName = Self.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        var mem: UInt64 = 0
        var sz = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &mem, &sz, nil, 0) == 0 {
            cachedTotalRAM = mem
        }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        cachedPageSize = UInt64(pageSize)
        let gpuStatic = Self.readGPUStaticInfo()
        cachedGPUName = gpuStatic.name ?? cachedChipName
        cachedGPUCores = gpuStatic.cores
    }

    deinit {
        if let prev = prevCPUInfo {
            let size = vm_size_t(prevCPUInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prev), size)
        }
    }

    public func sample() -> SystemSnapshot {
        queue.sync {
            let smcSummary = smc.readQuickSummary()
            let cpuLoad = readCPULoad()
            let gpuLoad = readGPULoad()
            let disk = readDisk(temp: smcSummary.nandTemp)
            let ram = readRAM()
            let pressure = Self.readMemoryPressure()
            let net = readNetwork()
            let battery = batteryCollector.read()
            let uptime = Self.readUptime()
            let selfMB = Self.readSelfFootprintMB()

            cpuUserHistory.push(cpuLoad.user)
            cpuSysHistory.push(cpuLoad.user + cpuLoad.system)
            gpuDeviceHistory.push(gpuLoad.device)
            gpuRendererHistory.push(gpuLoad.renderer)
            gpuTilerHistory.push(gpuLoad.tiler)

            return SystemSnapshot(
                cpu: CPUMetrics(
                    chipName: cachedChipName,
                    userPercent: cpuLoad.user,
                    systemPercent: cpuLoad.system,
                    idlePercent: cpuLoad.idle,
                    temperature: smcSummary.cpuTemp
                ),
                gpu: GPUMetrics(
                    name: cachedGPUName,
                    coreCount: cachedGPUCores,
                    devicePercent: gpuLoad.device,
                    rendererPercent: gpuLoad.renderer,
                    tilerPercent: gpuLoad.tiler
                ),
                disk: disk,
                ram: ram,
                memoryPressure: pressure,
                network: net,
                battery: battery,
                fans: smcSummary.fans,
                uptimeSeconds: uptime,
                selfFootprintMB: selfMB,
                sampledAt: Date()
            )
        }
    }

    /// Reads only the subsystems needed for the active menu bar modules (low idle overhead).
    public func sampleMenuBar(modules: Set<MenuBarModule>, needSMC: Bool) -> (MenuBarSample, SMCQuickSummary?) {
        queue.sync {
            let smcSummary: SMCQuickSummary? = (needSMC || modules.contains(.temperature) || modules.contains(.fan)) ? smc.readQuickSummary() : nil
            let cpuPct: Double? = modules.contains(.cpu) ? {
                let c = readCPULoad()
                return c.user + c.system
            }() : nil
            let gpuPct: Double? = modules.contains(.gpu) ? readGPULoad().device : nil
            let ramPct: Double? = modules.contains(.ram) ? (readRAM().usedFraction * 100.0) : nil
            let diskFree: Double? = modules.contains(.disk) ? {
                let d = readDisk(temp: smcSummary?.nandTemp)
                return Double(d.availableBytes) / 1_000_000_000.0
            }() : nil
            let net: NetworkMetrics? = modules.contains(.network) ? readNetwork() : nil
            let bat: BatteryMetrics? = modules.contains(.battery) ? batteryCollector.read() : nil

            let sample = MenuBarSample(
                cpuTemp: smcSummary?.cpuTemp,
                cpuPercent: cpuPct,
                gpuPercent: gpuPct,
                ramUsedPercent: ramPct,
                diskFreeGB: diskFree,
                netDownBps: net?.downloadBytesPerSec,
                netUpBps: net?.uploadBytesPerSec,
                fanRPM: smcSummary?.fans.map(\.actualRPM).max(),
                batteryPercent: bat?.isPresent == true ? bat?.percent : nil,
                batteryCharging: bat?.isCharging == true
            )
            return (sample, smcSummary)
        }
    }

    public func sampleQuick() -> SMCQuickSummary {
        smc.readQuickSummary()
    }

    public static func readSelfFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    public static func readMemoryPressure() -> MemoryPressureLevel {
        var level: Int32 = 1
        var sz = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &sz, nil, 0) == 0 {
            if level >= 4 { return .critical }
            if level >= 2 { return .warning }
        }
        return .normal
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func readUptime() -> TimeInterval {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boottime, &size, nil, 0) == 0 else { return 0 }
        let bootSec = Double(boottime.tv_sec) + Double(boottime.tv_usec) / 1_000_000.0
        return max(0, Date().timeIntervalSince1970 - bootSec)
    }

    private func readCPULoad() -> (user: Double, system: Double, idle: Double) {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
        guard kr == KERN_SUCCESS, let current = cpuInfo else {
            return (0, 0, 100)
        }

        defer {
            if let prev = prevCPUInfo {
                let prevSize = vm_size_t(prevCPUInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
                vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prev), prevSize)
            }
            prevCPUInfo = current
            prevCPUInfoCount = numCPUInfo
            prevNumCPUs = numCPUs
        }

        guard let prev = prevCPUInfo, prevNumCPUs == numCPUs else {
            return (0, 0, 100)
        }

        var totalUser: UInt64 = 0
        var totalSys: UInt64 = 0
        var totalIdle: UInt64 = 0
        var totalNice: UInt64 = 0

        let stride = Int(CPU_STATE_MAX)
        for i in 0..<Int(numCPUs) {
            let base = i * stride
            totalUser += UInt64(current[base + Int(CPU_STATE_USER)] &- prev[base + Int(CPU_STATE_USER)])
            totalSys  += UInt64(current[base + Int(CPU_STATE_SYSTEM)] &- prev[base + Int(CPU_STATE_SYSTEM)])
            totalIdle += UInt64(current[base + Int(CPU_STATE_IDLE)] &- prev[base + Int(CPU_STATE_IDLE)])
            totalNice += UInt64(current[base + Int(CPU_STATE_NICE)] &- prev[base + Int(CPU_STATE_NICE)])
        }

        let sum = Double(totalUser + totalSys + totalIdle + totalNice)
        guard sum > 0 else { return (0, 0, 100) }

        let user = Double(totalUser + totalNice) / sum * 100.0
        let sys = Double(totalSys) / sum * 100.0
        let idle = max(0, 100.0 - user - sys)
        return (user, sys, idle)
    }

    private static func readGPUStaticInfo() -> (name: String?, cores: Int) {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == kIOReturnSuccess else {
            return (nil, 0)
        }
        defer { IOObjectRelease(iter) }

        var service = IOIteratorNext(iter)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }
            let model = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            let cores = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            if model != nil || cores != nil {
                return (model, cores?.intValue ?? 0)
            }
        }
        return (nil, 0)
    }

    private func readGPULoad() -> (device: Double, renderer: Double, tiler: Double) {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == kIOReturnSuccess else {
            return (0, 0, 0)
        }
        defer { IOObjectRelease(iter) }

        var service = IOIteratorNext(iter)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }
            if let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                let dev = (stats["Device Utilization %"] as? NSNumber)?.doubleValue ?? 0
                let ren = (stats["Renderer Utilization %"] as? NSNumber)?.doubleValue ?? dev
                let til = (stats["Tiler Utilization %"] as? NSNumber)?.doubleValue ?? 0
                return (min(100, max(0, dev)), min(100, max(0, ren)), min(100, max(0, til)))
            }
        }
        return (0, 0, 0)
    }

    private func readDisk(temp: Double?) -> DiskMetrics {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeLocalizedFormatDescriptionKey
        ]
        let rv = try? rootURL.resourceValues(forKeys: keys)
        let volumeName = rv?.volumeName ?? "Macintosh HD"
        let total = UInt64(max(0, rv?.volumeTotalCapacity ?? 0))
        let avail = UInt64(max(0, rv?.volumeAvailableCapacityForImportantUsage ?? 0))
        let usedFrac = total > 0 ? max(0, min(1, Double(total - min(total, avail)) / Double(total))) : 0
        let fs = rv?.volumeLocalizedFormatDescription ?? "APFS"

        var curRead: UInt64 = 0
        var curWrite: UInt64 = 0
        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == kIOReturnSuccess {
            defer { IOObjectRelease(iter) }
            var service = IOIteratorNext(iter)
            while service != 0 {
                if let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                    curRead &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                    curWrite &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                }
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        var rps: Double = 0
        var wps: Double = 0
        if prevDiskTime > 0 && now > prevDiskTime {
            let dt = now - prevDiskTime
            if curRead >= prevDiskRead { rps = Double(curRead - prevDiskRead) / dt }
            if curWrite >= prevDiskWrite { wps = Double(curWrite - prevDiskWrite) / dt }
        }
        prevDiskRead = curRead
        prevDiskWrite = curWrite
        prevDiskTime = now

        return DiskMetrics(
            volumeName: volumeName,
            availableBytes: avail,
            totalBytes: total,
            readBytesPerSec: rps,
            writeBytesPerSec: wps,
            temperature: temp,
            usedFraction: usedFrac,
            fileSystem: fs
        )
    }

    private func readRAM() -> RAMMetrics {
        let total = cachedTotalRAM
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)

        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS, total > 0, cachedPageSize > 0 else {
            return RAMMetrics(availableBytes: 0, totalBytes: total, usedBytes: total, usedFraction: 0)
        }

        let ps = cachedPageSize
        let appPages = UInt64(stats.internal_page_count) - min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        let wired = UInt64(stats.wire_count)
        let compressed = UInt64(stats.compressor_page_count)
        let used = min(total, (appPages + wired + compressed) * ps)
        let avail = total > used ? (total - used) : 0
        let frac = Double(used) / Double(total)
        return RAMMetrics(availableBytes: avail, totalBytes: total, usedBytes: used, usedFraction: frac)
    }

    private func readNetwork() -> NetworkMetrics {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return NetworkMetrics(downloadBytesPerSec: 0, uploadBytesPerSec: 0, interfaceName: "—", ipAddress: "—")
        }
        defer { freeifaddrs(first) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var activeIface = "en0"
        var activeIP = "—"
        var foundIP = false

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            let isUp = (Int32(current.pointee.ifa_flags) & IFF_UP) != 0
            if isUp && name.hasPrefix("en"), let addr = current.pointee.ifa_addr {
                let family = addr.pointee.sa_family
                if family == UInt8(AF_LINK), let data = current.pointee.ifa_data {
                    let netData = data.assumingMemoryBound(to: if_data.self).pointee
                    totalIn &+= UInt64(netData.ifi_ibytes)
                    totalOut &+= UInt64(netData.ifi_obytes)
                } else if family == UInt8(AF_INET) && !foundIP {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ipBytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                        activeIP = String(decoding: ipBytes, as: UTF8.self)
                        activeIface = name
                        foundIP = true
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        let now = CFAbsoluteTimeGetCurrent()
        var down: Double = 0
        var up: Double = 0
        if prevNetTime > 0 && now > prevNetTime {
            let dt = now - prevNetTime
            if totalIn >= prevNetIn { down = Double(totalIn - prevNetIn) / dt }
            if totalOut >= prevNetOut { up = Double(totalOut - prevNetOut) / dt }
        }
        prevNetIn = totalIn
        prevNetOut = totalOut
        prevNetTime = now

        return NetworkMetrics(downloadBytesPerSec: down, uploadBytesPerSec: up, interfaceName: activeIface, ipAddress: activeIP)
    }
}
