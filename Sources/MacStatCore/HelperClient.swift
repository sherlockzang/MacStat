import Foundation
import Darwin

public enum HelperCommand: Sendable, Equatable {
    case setFan(index: Int, manual: Bool, rpm: Int)
    case autoAll
    case lowPower(Bool)
    case disableSleep(Bool)
    case purge
    /// Watchdog lease (daemon only): if no new lease arrives within `seconds`, the daemon restores
    /// automatic fan control. 0 cancels the lease. Lets fans recover when the app crashes or is killed.
    case lease(seconds: Int)

    public static let leaseRange = 0...600

    public var wireString: String {
        switch self {
        case let .setFan(index, manual, rpm):
            return "set-fan \(index) \(manual ? 1 : 0) \(rpm)"
        case .autoAll:
            return "auto-all"
        case let .lowPower(enabled):
            return "lowpower \(enabled ? 1 : 0)"
        case let .disableSleep(enabled):
            return "disablesleep \(enabled ? 1 : 0)"
        case .purge:
            return "purge"
        case let .lease(seconds):
            return "lease \(seconds)"
        }
    }

    /// Strict whitelist validator shared by client and helper daemon.
    public static func parse(_ line: String) -> HelperCommand? {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
        guard let cmd = parts.first else { return nil }
        switch cmd {
        case "set-fan":
            guard parts.count == 4,
                  let idx = Int(parts[1]), (0...3).contains(idx),
                  let mode = Int(parts[2]), (0...1).contains(mode),
                  let rpm = Int(parts[3]), (0...12000).contains(rpm) else { return nil }
            return .setFan(index: idx, manual: mode == 1, rpm: rpm)
        case "auto-all":
            guard parts.count == 1 else { return nil }
            return .autoAll
        case "lowpower":
            guard parts.count == 2, let v = Int(parts[1]), (0...1).contains(v) else { return nil }
            return .lowPower(v == 1)
        case "disablesleep":
            guard parts.count == 2, let v = Int(parts[1]), (0...1).contains(v) else { return nil }
            return .disableSleep(v == 1)
        case "purge":
            guard parts.count == 1 else { return nil }
            return .purge
        case "lease":
            guard parts.count == 2, let v = Int(parts[1]), leaseRange.contains(v) else { return nil }
            return .lease(seconds: v)
        default:
            return nil
        }
    }
}

public enum HelperClientError: LocalizedError {
    case helperBinaryMissing
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .helperBinaryMissing:
            return "未找到 macstat-helper 组件"
        case let .failed(msg):
            return msg
        }
    }
}

public final class HelperClient: @unchecked Sendable {
    public static let shared = HelperClient()

    public static let daemonLabel = "local.macstat.helper"
    public static let socketPath = "/var/run/local.macstat.helper.sock"
    public static let installDir = "/Library/Application Support/MacStat"
    public static let installBinaryPath = "/Library/Application Support/MacStat/macstat-helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/local.macstat.helper.plist"

    private let queue = DispatchQueue(label: "local.macstat.helperclient")

    public init() {}

    public var isDaemonInstalled: Bool {
        FileManager.default.fileExists(atPath: Self.launchDaemonPlistPath) &&
        FileManager.default.fileExists(atPath: Self.installBinaryPath)
    }

    public var bundledHelperPath: String? {
        let bundlePath = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/macstat-helper").path
        if FileManager.default.isExecutableFile(atPath: bundlePath) {
            return bundlePath
        }
        return nil
    }

    public func send(_ command: HelperCommand, allowAdminPrompt: Bool = true) throws {
        try queue.sync {
            if isDaemonInstalled {
                if trySendOverSocket(command) {
                    return
                }
            }
            guard allowAdminPrompt else {
                throw HelperClientError.failed("免密服务未安装")
            }
            try runWithAdminPrompt(command)
        }
    }

    public func sendAsync(_ command: HelperCommand, allowAdminPrompt: Bool = true, completion: (@Sendable (Result<Void, Error>) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.send(command, allowAdminPrompt: allowAdminPrompt)
                completion?(.success(()))
            } catch {
                completion?(.failure(error))
            }
        }
    }

    private func trySendOverSocket(_ command: HelperCommand) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var tv = timeval(tv_sec: 3, tv_usec: 0)
        let tvLen = socklen_t(MemoryLayout<timeval>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, tvLen)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, tvLen)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(Self.socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() {
                raw[i] = b
            }
            raw[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, addrLen)
            }
        }
        guard connected == 0 else { return false }

        let payload = command.wireString + "\n"
        let sent = payload.withCString { cstr in
            Darwin.send(fd, cstr, strlen(cstr), 0)
        }
        guard sent > 0 else { return false }

        var resp = [CChar](repeating: 0, count: 256)
        let n = recv(fd, &resp, resp.count - 1, 0)
        guard n > 0 else { return false }
        let bytes = resp.prefix(n).map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "OK"
    }

    private func runWithAdminPrompt(_ command: HelperCommand) throws {
        guard let helperPath = bundledHelperPath else {
            throw HelperClientError.helperBinaryMissing
        }
        let escapedHelper = shellSingleQuote(helperPath)
        let cmdLine = "\(escapedHelper) \(command.wireString)"
        let script = "do shell script \"\(appleScriptEscape(cmdLine))\" with administrator privileges"
        try runOSAScript(script)
    }

    public func installPrivilegedHelper() throws {
        guard let helperPath = bundledHelperPath else {
            throw HelperClientError.helperBinaryMissing
        }
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(Self.daemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(Self.installBinaryPath)</string>
                <string>--daemon</string>
            </array>
            <key>Sockets</key>
            <dict>
                <key>Listeners</key>
                <dict>
                    <key>SockPathName</key>
                    <string>\(Self.socketPath)</string>
                    <key>SockPathMode</key>
                    <integer>438</integer>
                </dict>
            </dict>
            <key>RunAtLoad</key>
            <false/>
            <key>KeepAlive</key>
            <false/>
        </dict>
        </plist>
        """

        let tmpPlist = FileManager.default.temporaryDirectory.appendingPathComponent("local.macstat.helper.plist")
        try plist.write(to: tmpPlist, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpPlist) }

        let cmds = [
            "mkdir -p \(shellSingleQuote(Self.installDir))",
            "cp -f \(shellSingleQuote(helperPath)) \(shellSingleQuote(Self.installBinaryPath))",
            "chown root:wheel \(shellSingleQuote(Self.installBinaryPath))",
            "chmod 755 \(shellSingleQuote(Self.installBinaryPath))",
            "cp -f \(shellSingleQuote(tmpPlist.path)) \(shellSingleQuote(Self.launchDaemonPlistPath))",
            "chown root:wheel \(shellSingleQuote(Self.launchDaemonPlistPath))",
            "chmod 644 \(shellSingleQuote(Self.launchDaemonPlistPath))",
            "launchctl bootout system/\(Self.daemonLabel) 2>/dev/null || true",
            "launchctl bootstrap system \(shellSingleQuote(Self.launchDaemonPlistPath))"
        ].joined(separator: " && ")

        let script = "do shell script \"\(appleScriptEscape(cmds))\" with administrator privileges"
        try runOSAScript(script)
    }

    public func uninstallPrivilegedHelper() throws {
        // Try restoring auto fans first if possible
        if isDaemonInstalled {
            try? send(.autoAll, allowAdminPrompt: false)
        }
        let cmds = [
            "launchctl bootout system/\(Self.daemonLabel) 2>/dev/null || true",
            "rm -f \(shellSingleQuote(Self.launchDaemonPlistPath)) \(shellSingleQuote(Self.socketPath))",
            "rm -rf \(shellSingleQuote(Self.installDir))"
        ].joined(separator: " && ")
        let script = "do shell script \"\(appleScriptEscape(cmds))\" with administrator privileges"
        try runOSAScript(script)
    }

    private func runOSAScript(_ source: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "操作取消或失败"
            throw HelperClientError.failed(errMsg)
        }
    }

    private func shellSingleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
