import Foundation
import CSMC
import IOKit
import Darwin

private func fourCC(_ s: String) -> UInt32 {
    var r: UInt32 = 0
    for b in s.utf8.prefix(4) { r = (r << 8) | UInt32(b) }
    return r
}

private func encodeFloatLE(_ value: Float) -> [UInt8] {
    let bits = value.bitPattern
    return [
        UInt8(bits & 0xFF),
        UInt8((bits >> 8) & 0xFF),
        UInt8((bits >> 16) & 0xFF),
        UInt8((bits >> 24) & 0xFF)
    ]
}

private func fanModeKey(conn: io_connect_t, index: Int) -> UInt32 {
    let lower = fourCC("F\(index)md")
    var dt: UInt32 = 0, ds: UInt32 = 0, attrs: UInt8 = 0
    if csmc_get_key_info(conn, lower, &dt, &ds, &attrs) == kIOReturnSuccess {
        return lower
    }
    return fourCC("F\(index)Md")
}

private func setFan(index: Int, manual: Bool, rpm: Int) -> Bool {
    guard (0...3).contains(index), (0...12000).contains(rpm) else { return false }
    var conn: io_connect_t = 0
    guard csmc_open(&conn) == kIOReturnSuccess else { return false }
    defer { csmc_close(conn) }

    // Write Ftst=1 only if the key exists on this Mac and we are entering manual mode
    let ftstKey = fourCC("Ftst")
    var fdt: UInt32 = 0, fds: UInt32 = 0, fattrs: UInt8 = 0
    if manual && csmc_get_key_info(conn, ftstKey, &fdt, &fds, &fattrs) == kIOReturnSuccess && fds == 1 {
        let one: [UInt8] = [1]
        _ = one.withUnsafeBufferPointer { csmc_write_key(conn, ftstKey, $0.baseAddress, 1) }
    }

    let modeKey = fanModeKey(conn: conn, index: index)
    var mdByte: UInt8 = manual ? 1 : 0
    let kr1 = csmc_write_key(conn, modeKey, &mdByte, 1)
    if kr1 != kIOReturnSuccess {
        return false
    }

    if manual {
        let tgKey = fourCC("F\(index)Tg")
        var dt: UInt32 = 0, ds: UInt32 = 0, attrs: UInt8 = 0
        guard csmc_get_key_info(conn, tgKey, &dt, &ds, &attrs) == kIOReturnSuccess else { return false }
        let fltType = fourCC("flt ")
        let fpe2Type = fourCC("fpe2")
        if dt == fltType && ds == 4 {
            let bytes = encodeFloatLE(Float(rpm))
            let kr2 = bytes.withUnsafeBufferPointer { csmc_write_key(conn, tgKey, $0.baseAddress, 4) }
            return kr2 == kIOReturnSuccess
        } else if dt == fpe2Type && ds == 2 {
            let val = UInt16(min(12000, max(0, rpm))) << 2
            let bytes: [UInt8] = [UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF)]
            let kr2 = bytes.withUnsafeBufferPointer { csmc_write_key(conn, tgKey, $0.baseAddress, 2) }
            return kr2 == kIOReturnSuccess
        }
        return false
    }
    return true
}

private func autoAllFans() -> Bool {
    var conn: io_connect_t = 0
    guard csmc_open(&conn) == kIOReturnSuccess else { return false }
    defer { csmc_close(conn) }

    var buf = [UInt8](repeating: 0, count: 32)
    var sz: UInt32 = 32
    var dt: UInt32 = 0
    var fanCount = 2
    if csmc_read_key(conn, fourCC("FNum"), &buf, &sz, &dt) == kIOReturnSuccess && sz >= 1 {
        fanCount = max(0, min(4, Int(buf[0])))
    }

    var allOK = true
    for i in 0..<fanCount {
        let modeKey = fanModeKey(conn: conn, index: i)
        var zero: UInt8 = 0
        if csmc_write_key(conn, modeKey, &zero, 1) != kIOReturnSuccess {
            allOK = false
        }
    }

    let ftstKey = fourCC("Ftst")
    var fdt: UInt32 = 0, fds: UInt32 = 0, fattrs: UInt8 = 0
    if csmc_get_key_info(conn, ftstKey, &fdt, &fds, &fattrs) == kIOReturnSuccess && fds == 1 {
        var zero: UInt8 = 0
        _ = csmc_write_key(conn, ftstKey, &zero, 1)
    }
    return allOK
}

private func execTool(_ path: String, _ args: [String]) -> Bool {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: path)
    proc.arguments = args
    proc.standardOutput = Pipe()
    proc.standardError = Pipe()
    do {
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus == 0
    } catch {
        return false
    }
}

private func handleCommandLine(_ parts: [String]) -> Bool {
    guard let cmd = parts.first else { return false }
    switch cmd {
    case "set-fan":
        guard parts.count == 4,
              let idx = Int(parts[1]), (0...3).contains(idx),
              let mode = Int(parts[2]), (0...1).contains(mode),
              let rpm = Int(parts[3]), (0...12000).contains(rpm) else { return false }
        return setFan(index: idx, manual: mode == 1, rpm: rpm)
    case "auto-all":
        guard parts.count == 1 else { return false }
        return autoAllFans()
    case "lowpower":
        guard parts.count == 2, let v = Int(parts[1]), (0...1).contains(v) else { return false }
        if execTool("/usr/bin/pmset", ["-a", "lowpowermode", "\(v)"]) {
            return true
        }
        return execTool("/usr/bin/pmset", ["-a", "powermode", "\(v)"])
    case "disablesleep":
        guard parts.count == 2, let v = Int(parts[1]), (0...1).contains(v) else { return false }
        return execTool("/usr/bin/pmset", ["-a", "disablesleep", "\(v)"])
    case "purge":
        guard parts.count == 1 else { return false }
        return execTool("/usr/sbin/purge", [])
    default:
        return false
    }
}

/// Only root and the user logged in at the console may drive the daemon.
/// The socket itself stays world-connectable so the GUI app needs no privileges to reach it.
private func isAuthorizedPeer(uid: uid_t) -> Bool {
    if uid == 0 { return true }
    var st = stat()
    guard stat("/dev/console", &st) == 0 else { return false }
    return st.st_uid != 0 && st.st_uid == uid
}

private func setSocketTimeouts(_ fd: Int32, seconds: Int) {
    var tv = timeval(tv_sec: seconds, tv_usec: 0)
    let len = socklen_t(MemoryLayout<timeval>.size)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, len)
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, len)
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

/// Seconds on a clock that stops while the Mac sleeps, so a lid-closed night never looks like a crash.
private func uptimeSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
}

/// Fan watchdog. While a lease is held the daemon stays resident; if the app stops renewing it
/// (crash, force quit, hang) the daemon hands the fans back to macOS when it expires.
private struct FanLease {
    private(set) var deadline: Double?

    var isActive: Bool { deadline != nil }

    mutating func renew(seconds: Int, now: Double) {
        deadline = seconds > 0 ? now + Double(seconds) : nil
    }

    mutating func cancel() { deadline = nil }

    /// Milliseconds poll() may wait before the lease must be checked again.
    func pollTimeoutMs(now: Double, idleMs: Int32) -> Int32 {
        guard let deadline else { return idleMs }
        let remaining = max(0, deadline - now)
        return Int32(min(5.0, remaining + 0.05) * 1000)
    }

    func isExpired(now: Double) -> Bool {
        guard let deadline else { return false }
        return now >= deadline
    }
}

private func log(_ message: String) {
    fputs("macstat-helper: \(message)\n", stderr)
}

private func runDaemon(socketPath path: String) -> Int32 {
    let sentinel = UnsafeMutablePointer<Int32>.allocate(capacity: 0)
    var fdsPtr: UnsafeMutablePointer<Int32> = sentinel
    var count: Int = 0
    let socketFD: Int32

    let actRes = launch_activate_socket("Listeners", &fdsPtr, &count)
    if actRes == 0, count > 0, fdsPtr != sentinel {
        socketFD = fdsPtr[0]
        free(fdsPtr)
        sentinel.deallocate()
    } else {
        if fdsPtr != sentinel { free(fdsPtr) }
        sentinel.deallocate()
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return 1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            return 1
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() { raw[i] = b }
            raw[pathBytes.count] = 0
        }
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0, listen(fd, 8) == 0 else {
            close(fd)
            return 1
        }
        chmod(path, 0o666)
        socketFD = fd
    }

    // Idle exit after 30 seconds of inactivity so background RAM is 0 MB,
    // except while a fan lease is held: then the daemon must stay to act as the watchdog.
    let idleTimeoutMs: Int32 = 30_000
    var lease = FanLease()
    while true {
        var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, lease.pollTimeoutMs(now: uptimeSeconds(), idleMs: idleTimeoutMs))
        if pr < 0 {
            if errno == EINTR { continue }
            break
        }
        if lease.isExpired(now: uptimeSeconds()) {
            let restored = autoAllFans()
            log("lease expired without renewal; automatic fan control restored: \(restored ? "ok" : "failed")")
            lease.cancel()
        }
        if pr == 0 {
            if lease.isActive { continue }
            break
        }

        let clientFD = accept(socketFD, nil, nil)
        guard clientFD >= 0 else { continue }

        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(clientFD, &uid, &gid) == 0, isAuthorizedPeer(uid: uid) else {
            close(clientFD)
            continue
        }

        // A silent or slow client must never block the single-threaded daemon.
        setSocketTimeouts(clientFD, seconds: 2)

        var buf = [CChar](repeating: 0, count: 256)
        let n = recv(clientFD, &buf, buf.count - 1, 0)
        var ok = false
        if n > 0 {
            let bytes = buf.prefix(n).map { UInt8(bitPattern: $0) }
            let line = String(decoding: bytes, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if parts.first == "lease" {
                if parts.count == 2, let v = Int(parts[1]), (0...600).contains(v) {
                    lease.renew(seconds: v, now: uptimeSeconds())
                    ok = true
                }
            } else {
                ok = handleCommandLine(parts)
                // Fans are back under macOS control: nothing left to guard.
                if ok && parts.first == "auto-all" { lease.cancel() }
            }
        }
        let resp = ok ? "OK\n" : "ERR\n"
        resp.withCString { _ = send(clientFD, $0, strlen($0), 0) }
        close(clientFD)
    }

    return 0
}

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--daemon" {
    // `--socket <path>` exists for local testing only; launchd always passes the fixed system path.
    var socketPath = "/var/run/local.macstat.helper.sock"
    if args.count == 3, args[1] == "--socket" { socketPath = args[2] }
    exit(runDaemon(socketPath: socketPath))
} else if handleCommandLine(args) {
    exit(0)
} else {
    fputs("macstat-helper: invalid command or execution failed\n", stderr)
    exit(1)
}
