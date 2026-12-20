import Foundation

public struct FanCurvePoint: Codable, Sendable, Equatable {
    public var tempC: Double
    public var percent: Double

    public init(tempC: Double, percent: Double) {
        self.tempC = tempC
        self.percent = percent
    }
}

public final class CustomCurveEngine: @unchecked Sendable {
    public static let defaultPoints: [FanCurvePoint] = [
        FanCurvePoint(tempC: 45, percent: 0),
        FanCurvePoint(tempC: 60, percent: 35),
        FanCurvePoint(tempC: 75, percent: 70),
        FanCurvePoint(tempC: 88, percent: 100)
    ]

    public var points: [FanCurvePoint] {
        didSet {
            points.sort { $0.tempC < $1.tempC }
        }
    }

    public let hysteresisC: Double
    public let minWriteInterval: TimeInterval
    public let minRPMDelta: Double

    private var lastAppliedTemp: Double?
    private var lastAppliedRPM: Double?
    private var lastWriteTime: TimeInterval = 0

    public init(
        points: [FanCurvePoint] = CustomCurveEngine.defaultPoints,
        hysteresisC: Double = 2.0,
        minWriteInterval: TimeInterval = 2.0,
        minRPMDelta: Double = 100.0
    ) {
        self.points = points.sorted { $0.tempC < $1.tempC }
        self.hysteresisC = hysteresisC
        self.minWriteInterval = minWriteInterval
        self.minRPMDelta = minRPMDelta
    }

    public func resetState() {
        lastAppliedTemp = nil
        lastAppliedRPM = nil
        lastWriteTime = 0
    }

    /// Pure linear interpolation between sorted control points.
    public func targetPercent(forTemp tempC: Double) -> Double {
        guard !points.isEmpty else { return 0 }
        let sorted = points.sorted { $0.tempC < $1.tempC }
        if tempC <= sorted[0].tempC {
            return clamp(sorted[0].percent)
        }
        if tempC >= sorted[sorted.count - 1].tempC {
            return clamp(sorted[sorted.count - 1].percent)
        }
        for i in 0..<(sorted.count - 1) {
            let a = sorted[i]
            let b = sorted[i + 1]
            if tempC >= a.tempC && tempC <= b.tempC {
                let span = b.tempC - a.tempC
                guard span > 0 else { return clamp(b.percent) }
                let t = (tempC - a.tempC) / span
                return clamp(a.percent + t * (b.percent - a.percent))
            }
        }
        return clamp(sorted[sorted.count - 1].percent)
    }

    /// Decides whether an SMC fan write should happen right now, applying hysteresis,
    /// minimum write interval, and minimum RPM delta.
    public func evaluateWriteRPM(
        tempC: Double,
        minRPM: Double,
        maxRPM: Double,
        now: TimeInterval
    ) -> Double? {
        let pct = targetPercent(forTemp: tempC)
        let desiredRPM = pct <= 0.5 ? 0.0 : (minRPM + (pct / 100.0) * (maxRPM - minRPM))

        if let prevTemp = lastAppliedTemp, let prevRPM = lastAppliedRPM {
            if (now - lastWriteTime) < minWriteInterval {
                return nil
            }
            let tempDelta = abs(tempC - prevTemp)
            let rpmDelta = abs(desiredRPM - prevRPM)
            if tempDelta < hysteresisC && desiredRPM != 0 {
                return nil
            }
            if rpmDelta < minRPMDelta && !(desiredRPM == 0 && prevRPM != 0) {
                return nil
            }
        }

        lastAppliedTemp = tempC
        lastAppliedRPM = desiredRPM
        lastWriteTime = now
        return desiredRPM
    }

    private func clamp(_ p: Double) -> Double {
        max(0, min(100, p))
    }
}
