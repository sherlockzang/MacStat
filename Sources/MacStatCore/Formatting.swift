import Foundation

public struct RingBuffer<Element>: Sendable where Element: Sendable {
    public let capacity: Int
    private var storage: [Element]
    private var head: Int = 0
    public private(set) var count: Int = 0

    public init(capacity: Int, repeating initial: Element) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.storage = Array(repeating: initial, count: capacity)
    }

    public mutating func push(_ value: Element) {
        storage[head] = value
        head = (head + 1) % capacity
        if count < capacity {
            count += 1
        }
    }

    public var values: [Element] {
        guard count > 0 else { return [] }
        if count < capacity {
            return Array(storage[0..<count])
        }
        return Array(storage[head..<capacity]) + Array(storage[0..<head])
    }

    /// Always returns an array of length `capacity`, left-padded with `pad`.
    public func paddedValues(pad: Element) -> [Element] {
        let current = values
        if current.count >= capacity {
            return Array(current.suffix(capacity))
        }
        return Array(repeating: pad, count: capacity - current.count) + current
    }

    public var last: Element? {
        guard count > 0 else { return nil }
        let idx = (head - 1 + capacity) % capacity
        return storage[idx]
    }
}

public enum MacStatFormat {
    public static func bytes(_ b: UInt64) -> String {
        let gb = Double(b) / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(b) / 1_000_000.0
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(b) / 1_000.0
        return String(format: "%.0f KB", kb)
    }

    public static func ramGB(_ b: UInt64) -> String {
        let gb = Double(b) / 1_073_741_824.0
        return String(format: "%.1f GB", gb)
    }

    public static func speed(_ bytesPerSec: Double) -> String {
        let clamped = max(0, bytesPerSec)
        if clamped >= 1_000_000_000 {
            return String(format: "%.2f GB/s", clamped / 1_000_000_000)
        } else if clamped >= 1_000_000 {
            return String(format: "%.1f MB/s", clamped / 1_000_000)
        } else if clamped >= 1_000 {
            return String(format: "%.0f KB/s", clamped / 1_000)
        } else {
            return String(format: "%.0f B/s", clamped)
        }
    }

    public static func uptime(seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let mins = (total % 3_600) / 60
        if days > 0 {
            return "\(days)天 \(hours)小时 \(mins)分钟"
        } else if hours > 0 {
            return "\(hours)小时 \(mins)分钟"
        } else {
            return "\(mins)分钟"
        }
    }

    public static func temp(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--°C" }
        return String(format: "%.1f°C", celsius)
    }

    public static func tempCompact(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--°C" }
        return String(format: "%.0f°C", celsius)
    }
}
