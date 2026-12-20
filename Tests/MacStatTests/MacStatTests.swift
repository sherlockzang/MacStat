import Foundation
import Testing
@testable import MacStatCore

@Suite("MacStat Core Tests")
struct MacStatTests {
    @Test func fourCCAndCodecs() {
        let f0ac = SMCValueCodec.fourCC("F0Ac")
        #expect(SMCValueCodec.fromFourCC(f0ac) == "F0Ac")

        let fltBytes = SMCValueCodec.encodeFloatLE(2317.0)
        let decodedFlt = SMCValueCodec.decodeNumeric(typeFourCC: SMCValueCodec.fourCC("flt "), bytes: fltBytes)
        #expect(decodedFlt != nil)
        #expect(abs((decodedFlt ?? 0) - 2317.0) < 0.01)

        // sp78: 37.5°C -> 37.5 * 256 = 9600 = 0x2580
        let sp78Val = SMCValueCodec.decodeNumeric(typeFourCC: SMCValueCodec.fourCC("sp78"), bytes: [0x25, 0x80])
        #expect(abs((sp78Val ?? 0) - 37.5) < 0.01)

        // fpe2: 2000 RPM -> 8000 = 0x1F40
        let fpe2Val = SMCValueCodec.decodeNumeric(typeFourCC: SMCValueCodec.fourCC("fpe2"), bytes: [0x1F, 0x40])
        #expect(abs((fpe2Val ?? 0) - 2000.0) < 0.01)

        // ui8
        let ui8Val = SMCValueCodec.decodeNumeric(typeFourCC: SMCValueCodec.fourCC("ui8 "), bytes: [2])
        #expect(ui8Val == 2.0)
    }

    @Test func ringBuffer() {
        var buf = RingBuffer<Double>(capacity: 4, repeating: 0)
        buf.push(1)
        buf.push(2)
        buf.push(3)
        #expect(buf.values == [1, 2, 3])
        #expect(buf.paddedValues(pad: 0) == [0, 1, 2, 3])
        buf.push(4)
        buf.push(5)
        #expect(buf.values == [2, 3, 4, 5])
        #expect(buf.last == 5)
    }

    @Test func customCurveInterpolationAndHysteresis() {
        let engine = CustomCurveEngine(
            points: [
                FanCurvePoint(tempC: 45, percent: 0),
                FanCurvePoint(tempC: 60, percent: 40),
                FanCurvePoint(tempC: 80, percent: 100)
            ],
            hysteresisC: 2.0,
            minWriteInterval: 2.0,
            minRPMDelta: 100.0
        )

        #expect(abs(engine.targetPercent(forTemp: 35) - 0.0) < 0.01)
        #expect(abs(engine.targetPercent(forTemp: 45) - 0.0) < 0.01)
        #expect(abs(engine.targetPercent(forTemp: 52.5) - 20.0) < 0.01)
        #expect(abs(engine.targetPercent(forTemp: 60) - 40.0) < 0.01)
        #expect(abs(engine.targetPercent(forTemp: 70) - 70.0) < 0.01)
        #expect(abs(engine.targetPercent(forTemp: 95) - 100.0) < 0.01)

        // First evaluation writes immediately
        let r1 = engine.evaluateWriteRPM(tempC: 60, minRPM: 2000, maxRPM: 7000, now: 100)
        #expect(r1 != nil)
        #expect(abs((r1 ?? 0) - 4000.0) < 1.0)

        // Too soon -> throttled
        let r2 = engine.evaluateWriteRPM(tempC: 75, minRPM: 2000, maxRPM: 7000, now: 101)
        #expect(r2 == nil)

        // Enough time but within hysteresis -> skipped
        let r3 = engine.evaluateWriteRPM(tempC: 61, minRPM: 2000, maxRPM: 7000, now: 105)
        #expect(r3 == nil)

        // Significant change after interval -> writes
        let r4 = engine.evaluateWriteRPM(tempC: 70, minRPM: 2000, maxRPM: 7000, now: 106)
        #expect(r4 != nil)
        #expect(abs((r4 ?? 0) - 5500.0) < 1.0)
    }

    @Test func formatting() {
        #expect(MacStatFormat.speed(500) == "500 B/s")
        #expect(MacStatFormat.speed(8_500) == "8 KB/s")
        #expect(MacStatFormat.speed(2_500_000) == "2.5 MB/s")
        #expect(MacStatFormat.uptime(seconds: 3 * 86400 + 19 * 3600 + 27 * 60) == "3天 19小时 27分钟")
        #expect(MacStatFormat.temp(37.24) == "37.2°C")
        #expect(MacStatFormat.tempCompact(37.6) == "38°C")
    }

    @Test func helperCommandWhitelist() {
        #expect(HelperCommand.parse("set-fan 0 1 3500") == .setFan(index: 0, manual: true, rpm: 3500))
        #expect(HelperCommand.parse("auto-all") == .autoAll)
        #expect(HelperCommand.parse("lowpower 1") == .lowPower(true))
        #expect(HelperCommand.parse("disablesleep 0") == .disableSleep(false))
        #expect(HelperCommand.parse("purge") == .purge)

        // Invalid commands must be rejected
        #expect(HelperCommand.parse("set-fan 9 1 3500") == nil)
        #expect(HelperCommand.parse("set-fan 0 2 3500") == nil)
        #expect(HelperCommand.parse("set-fan 0 1 99999") == nil)
        #expect(HelperCommand.parse("rm -rf /") == nil)
        #expect(HelperCommand.parse("lowpower 2") == nil)
        #expect(HelperCommand.parse("purge extra") == nil)
    }

    @Test func liveHardwareReadOnly() {
        let summary = SMCService.shared.readQuickSummary()
        #expect(summary.fans.count == 2)
        #expect(summary.fans[0].minRPM > 1000)
        #expect(summary.fans[0].maxRPM > 5000)
        #expect(summary.cpuTemp != nil)

        let temps = SMCService.shared.readAllTemperatures()
        #expect(temps.count > 5)
        #expect(temps.contains { $0.label.contains("Battery") })
        #expect(temps.contains { $0.label.contains("NAND") })

        let snap = MetricsCollector.shared.sample()
        #expect(snap.gpu.coreCount > 0)
        #expect(snap.ram.totalBytes > 1_000_000_000)
        #expect(snap.disk.totalBytes > 1_000_000_000)
        print("LIVE CHECK -> CPU: \(snap.cpu.chipName) \(MacStatFormat.temp(snap.cpu.temperature)), GPU: \(snap.gpu.name) \(snap.gpu.coreCount) cores, Fans: \(summary.fans.map { "\($0.actualRPM) [\($0.minRPM)-\($0.maxRPM)]" }), Temps: \(temps.count) sensors")
    }
}
