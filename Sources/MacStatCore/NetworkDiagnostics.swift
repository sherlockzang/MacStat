import Foundation
import CoreWLAN
import Darwin

public struct NetworkDetails: Sendable {
    public let interfaceName: String
    public let ipAddress: String
    public let gateway: String?
    public let dnsServers: [String]
    public let wifiRSSI: Int?
    public let wifiNoise: Int?
    public let wifiTxRateMbps: Double?
    public let wifiPHY: String?

    public var signalQualityText: String? {
        guard let rssi = wifiRSSI else { return nil }
        if rssi >= -55 { return "优秀" }
        if rssi >= -67 { return "良好" }
        if rssi >= -78 { return "一般" }
        return "较弱"
    }
}

public struct NetworkDiagnosticResult: Sendable {
    public let target: String
    public let dnsLatencyMs: Double?
    public let avgPingMs: Double?
    public let packetLossPercent: Double?
    public let gatewayPingMs: Double?
    public let summary: String
    public let testedAt: Date
}

public final class NetworkDiagnostics: @unchecked Sendable {
    public static let shared = NetworkDiagnostics()

    public init() {}

    /// On-demand only (called when user expands Network details). Never run in idle loop.
    public func readDetails(interfaceName: String, ipAddress: String) -> NetworkDetails {
        let iface = CWWiFiClient.shared().interface()
        let isWiFi = (iface?.interfaceName == interfaceName) || (iface?.powerOn() == true && iface?.rssiValue() != 0)
        let rssi: Int? = isWiFi ? iface.map { $0.rssiValue() } : nil
        let noise: Int? = isWiFi ? iface.map { $0.noiseMeasurement() } : nil
        let txRate: Double? = isWiFi ? iface.map { $0.transmitRate() } : nil
        let phy: String? = isWiFi ? iface.map { Self.phyString($0.activePHYMode()) } : nil

        let dns = readDNSServers()
        let gw = readDefaultGateway()

        return NetworkDetails(
            interfaceName: interfaceName,
            ipAddress: ipAddress,
            gateway: gw,
            dnsServers: dns,
            wifiRSSI: (rssi == 0 ? nil : rssi),
            wifiNoise: (noise == 0 ? nil : noise),
            wifiTxRateMbps: (txRate == 0 ? nil : txRate),
            wifiPHY: phy
        )
    }

    /// Manual user-triggered short diagnostic. Never runs automatically.
    public func runDiagnostic(target: String, gateway: String?, completion: @escaping @Sendable (NetworkDiagnosticResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeTarget = trimmed.isEmpty ? "223.5.5.5" : trimmed

            // DNS lookup latency if target is a hostname
            var dnsMs: Double? = nil
            let isIP = Self.isNumericIP(safeTarget)
            if !isIP {
                let t0 = CFAbsoluteTimeGetCurrent()
                var resPtr: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(safeTarget, nil, nil, &resPtr)
                if status == 0 {
                    dnsMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    if let r = resPtr { freeaddrinfo(r) }
                }
            }

            let ping = Self.runPing(host: safeTarget, count: 3, timeoutSec: 4)
            var gwMs: Double? = nil
            if let gw = gateway, !gw.isEmpty, gw != safeTarget {
                gwMs = Self.runPing(host: gw, count: 2, timeoutSec: 3).avgMs
            }

            let summary: String
            if let loss = ping.lossPercent, loss >= 100 {
                if let g = gwMs {
                    summary = String(format: "网关可达 (%.1f ms)，目标不可达，可能是外网或目标限制 ICMP。", g)
                } else {
                    summary = "网关与目标均未响应，请检查 Wi‑Fi 连接或路由器。"
                }
            } else if let avg = ping.avgMs, let loss = ping.lossPercent {
                if let g = gwMs, g > 25 {
                    summary = String(format: "网关延迟偏高 (%.1f ms)，可能为局域网/Wi‑Fi 波动。", g)
                } else if loss > 0 {
                    summary = String(format: "存在丢包 (%.0f%%)，平均延迟 %.1f ms。", loss, avg)
                } else {
                    summary = String(format: "连接正常，平均 %.1f ms，无丢包。", avg)
                }
            } else {
                summary = "诊断完成，部分指标不可用。"
            }

            completion(NetworkDiagnosticResult(
                target: safeTarget,
                dnsLatencyMs: dnsMs,
                avgPingMs: ping.avgMs,
                packetLossPercent: ping.lossPercent,
                gatewayPingMs: gwMs,
                summary: summary,
                testedAt: Date()
            ))
        }
    }

    private func readDNSServers() -> [String] {
        let out = Self.runTool("/usr/sbin/scutil", ["--dns"])
        var servers: [String] = []
        for raw in out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("nameserver[") {
                if let colon = line.firstIndex(of: ":") {
                    let ip = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !ip.isEmpty && !servers.contains(ip) {
                        servers.append(ip)
                    }
                }
            }
            if servers.count >= 4 { break }
        }
        return servers
    }

    private func readDefaultGateway() -> String? {
        let out = Self.runTool("/sbin/route", ["-n", "get", "default"])
        for raw in out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("gateway:") {
                let gw = line.replacingOccurrences(of: "gateway:", with: "").trimmingCharacters(in: .whitespaces)
                return gw.isEmpty ? nil : gw
            }
        }
        return nil
    }

    private static func runPing(host: String, count: Int, timeoutSec: Int) -> (avgMs: Double?, lossPercent: Double?) {
        // Basic safety check: only allow hostname/IP characters
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
        guard host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return (nil, nil) }

        let out = runTool("/sbin/ping", ["-n", "-c", "\(count)", "-t", "\(timeoutSec)", host])
        var loss: Double? = nil
        var avg: Double? = nil

        for raw in out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.contains("packet loss") {
                if let range = line.range(of: #"[0-9]+(?:\.[0-9]+)?%"#, options: .regularExpression) {
                    let pctStr = line[range].dropLast()
                    loss = Double(pctStr)
                }
            } else if line.contains("min/avg/max") {
                if let eq = line.firstIndex(of: "=") {
                    let stats = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    let nums = stats.split(separator: "/")
                    if nums.count >= 2 {
                        avg = Double(nums[1])
                    }
                }
            }
        }
        return (avg, loss)
    }

    private static func isNumericIP(_ s: String) -> Bool {
        var addr4 = in_addr()
        var addr6 = in6_addr()
        return inet_pton(AF_INET, s, &addr4) == 1 || inet_pton(AF_INET6, s, &addr6) == 1
    }

    private static func phyString(_ mode: CWPHYMode) -> String {
        switch mode {
        case .mode11ax: return "Wi‑Fi 6"
        case .mode11ac: return "Wi‑Fi 5"
        case .mode11n: return "Wi‑Fi 4"
        case .mode11a, .mode11b, .mode11g: return "802.11"
        default: return "Wi‑Fi"
        }
    }

    private static func runTool(_ path: String, _ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return "" }
        proc.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
