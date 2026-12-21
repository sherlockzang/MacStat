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

        #expect(HelperCommand.parse("lease 30") == .lease(seconds: 30))
        #expect(HelperCommand.parse("lease 0") == .lease(seconds: 0))
        #expect(HelperCommand.lease(seconds: 30).wireString == "lease 30")
        #expect(HelperCommand.parse("lease 601") == nil)
        #expect(HelperCommand.parse("lease -1") == nil)
        #expect(HelperCommand.parse("lease") == nil)
    }

    private func point(_ i: Int) -> TimelinePoint {
        TimelinePoint(timestamp: Date(timeIntervalSince1970: Double(i)), cpuPercent: Double(i), gpuPercent: 0,
                      cpuTemp: nil, fanPercent: 0, memoryPressure: 1, ramUsedPercent: 0, batteryWatts: nil, topProcesses: [])
    }

    @Test func timelineRingBufferKeepsChronologicalOrder() {
        let store = TimelineHistoryStore(maxPoints: 4)
        #expect(store.lastPoint == nil)
        #expect(store.pointsSnapshot().isEmpty)

        for i in 0..<3 { store.record(point(i)) }
        #expect(store.pointsSnapshot().map(\.cpuPercent) == [0, 1, 2])
        #expect(store.lastPoint?.cpuPercent == 2)

        let before = store.currentRevision
        for i in 3..<11 { store.record(point(i)) }
        #expect(store.currentRevision != before)
        #expect(store.pointsSnapshot().map(\.cpuPercent) == [7, 8, 9, 10])
        #expect(store.lastPoint?.cpuPercent == 10)

        store.clear()
        #expect(store.pointsSnapshot().isEmpty)
        #expect(store.lastPoint == nil)
        store.record(point(42))
        #expect(store.pointsSnapshot().map(\.cpuPercent) == [42])
    }

    @Test func alertSustainCooldownAndRecovery() {
        let engine = AlertEngine()
        var settings = AlertSettings.default
        settings.highTemp = AlertRuleConfig(enabled: true, threshold: 90, sustainedSeconds: 30, cooldownSeconds: 100)
        settings.memoryPressure.enabled = false
        settings.lowDiskGB.enabled = false
        settings.fanZeroAtHighTemp.enabled = false

        // Offsets from a realistic epoch time (the engine treats "never fired" as t = 0).
        let t0: TimeInterval = 1_800_000_000
        func eval(_ temp: Double, at t: TimeInterval) -> [AlertEvent] {
            engine.evaluate(cpuTemp: temp, memoryPressure: 1, diskAvailableGB: 500, fans: [], settings: settings, now: t0 + t)
        }

        #expect(eval(95, at: 0).isEmpty)          // breach starts
        #expect(eval(95, at: 29).isEmpty)         // not sustained long enough
        let fired = eval(95, at: 30)
        #expect(fired.count == 1 && fired[0].kind == .highTemp && !fired[0].isRecovery)
        #expect(engine.hasActiveAlert)
        #expect(eval(95, at: 40).isEmpty)         // already active, no duplicate

        let recovered = eval(60, at: 50)
        #expect(recovered.count == 1 && recovered[0].isRecovery)
        #expect(!engine.hasActiveAlert)

        #expect(eval(95, at: 60).isEmpty)
        #expect(eval(95, at: 95).isEmpty)         // sustained, but still inside the cooldown
        #expect(eval(95, at: 130).count == 1)     // cooldown over (130 - 30 >= 100)
    }

    @Test func defaultAlertsStayQuietAtIdleAndCatchRealProblems() {
        let settings = AlertSettings.default
        let spinning = [FanReading(index: 0, actualRPM: 2314, minRPM: 2317, maxRPM: 7826, targetRPM: 0, isManual: false),
                        FanReading(index: 1, actualRPM: 2495, minRPM: 2317, maxRPM: 7826, targetRPM: 0, isManual: false)]
        let stopped = spinning.map { FanReading(index: $0.index, actualRPM: 0, minRPM: $0.minRPM, maxRPM: $0.maxRPM, targetRPM: 0, isManual: false) }
        let t0: TimeInterval = 1_800_000_000

        // Idle M5 Pro as measured: 47 °C average, normal pressure, 568 GB free, fans at minimum. Ten minutes, no alerts.
        let idle = AlertEngine()
        for t in stride(from: 0.0, through: 600, by: 5) {
            #expect(idle.evaluate(cpuTemp: 47, memoryPressure: 1, diskAvailableGB: 568, fans: spinning, settings: settings, now: t0 + t).isEmpty)
        }

        // A 45-second burst at 95 °C (a build) is not "sustained" heat.
        let burst = AlertEngine()
        for t in stride(from: 0.0, through: 45, by: 5) {
            #expect(burst.evaluate(cpuTemp: 95, memoryPressure: 1, diskAvailableGB: 568, fans: spinning, settings: settings, now: t0 + t).isEmpty)
        }

        // A minute at 93 °C does alert.
        let hot = AlertEngine()
        var fired: [AlertEvent] = []
        for t in stride(from: 0.0, through: 65, by: 5) {
            fired += hot.evaluate(cpuTemp: 93, memoryPressure: 1, diskAvailableGB: 568, fans: spinning, settings: settings, now: t0 + t)
        }
        #expect(fired.map(\.kind) == [.highTemp])

        // Both fans at 0 RPM with a warm (62 °C) CPU alerts within ~15 s.
        let fan = AlertEngine()
        var fanEvents: [AlertEvent] = []
        for t in stride(from: 0.0, through: 20, by: 5) {
            fanEvents += fan.evaluate(cpuTemp: 62, memoryPressure: 1, diskAvailableGB: 568, fans: stopped, settings: settings, now: t0 + t)
        }
        #expect(fanEvents.map(\.kind) == [.fanZeroAtHighTemp])

        // 40 GB free is below the 50 GB floor.
        let disk = AlertEngine()
        var diskEvents: [AlertEvent] = []
        for t in stride(from: 0.0, through: 65, by: 5) {
            diskEvents += disk.evaluate(cpuTemp: 47, memoryPressure: 1, diskAvailableGB: 40, fans: spinning, settings: settings, now: t0 + t)
        }
        #expect(diskEvents.map(\.kind) == [.lowDisk])
    }

    @Test func groupAveragesAreInsertedBeforeTheirGroup() {
        func r(_ key: String, _ g: SensorGroup, _ c: Double) -> TempSensorReading {
            TempSensorReading(key: key, label: key, group: g, categoryOrder: 0, celsius: c)
        }
        var list = [r("TB0T", .core, 30), r("Ts00", .cpu, 60), r("Tp00", .cpu, 70), r("Tg00", .gpu, 40)]
        SMCService.insertAverage(into: &list, group: .cpu, key: TempSensorReading.cpuAverageKey, label: "CPU 平均", order: 3)
        SMCService.insertAverage(into: &list, group: .gpu, key: TempSensorReading.gpuAverageKey, label: "GPU 平均", order: 6)
        #expect(list.map(\.key) == ["TB0T", "avg.cpu", "Ts00", "Tp00", "avg.gpu", "Tg00"])
        #expect(list[1].celsius == 65 && list[1].isComputed && list[1].group == .cpu)
        #expect(list[4].celsius == 40 && list[4].isComputed)
        #expect(!list[0].isComputed)

        var noGPU = [r("Ts00", .cpu, 50)]
        SMCService.insertAverage(into: &noGPU, group: .gpu, key: TempSensorReading.gpuAverageKey, label: "GPU 平均", order: 6)
        #expect(noGPU.count == 1)   // no GPU sensors -> no average row
    }

    @Test func liveHardwareReadOnly() {
        let summary = SMCService.shared.readQuickSummary()
        #expect(summary.fans.count == 2)
        #expect(summary.fans[0].minRPM > 1000)
        #expect(summary.fans[0].maxRPM > 5000)
        #expect(summary.cpuTemp != nil)

        let temps = SMCService.shared.readAllTemperatures()
        #expect(temps.count > 5)
        #expect(temps.contains { $0.label.contains("电池") })
        #expect(temps.contains { $0.label.contains("固态硬盘") })
        #expect(temps.contains { $0.key == TempSensorReading.cpuAverageKey })
        #expect(temps.contains { $0.key == TempSensorReading.gpuAverageKey })
        // The headline CPU temperature (menu bar, alerts, fan curve) is the all-core average.
        if let listAvg = temps.first(where: { $0.key == TempSensorReading.cpuAverageKey })?.celsius,
           let headline = SMCService.shared.readQuickSummary().cpuTemp {
            #expect(abs(listAvg - headline) < 3)   // two reads a moment apart; same sensors
        }

        let snap = MetricsCollector.shared.sample()
        #expect(snap.gpu.coreCount > 0)
        #expect(snap.ram.totalBytes > 1_000_000_000)
        #expect(snap.disk.totalBytes > 1_000_000_000)
        print("LIVE CHECK -> CPU: \(snap.cpu.chipName) \(MacStatFormat.temp(snap.cpu.temperature)), GPU: \(snap.gpu.name) \(snap.gpu.coreCount) cores, Fans: \(summary.fans.map { "\($0.actualRPM) [\($0.minRPM)-\($0.maxRPM)]" }), Temps: \(temps.count) sensors")
    }
}
