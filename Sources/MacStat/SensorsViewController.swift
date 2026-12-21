import AppKit
import MacStatCore

final class SensorsViewController: NSViewController {
    private var values = [String:NSTextField]()
    private var last: (time: Double, watts: Double)?
    private var wattSeconds = 0.0
    private var duration = 0.0
    let keys = ["VD0R","VP0R","ID0R","IDBR","PPBR","PDTR","PSTR","PDBR"]

    func continueSession(from previous:SensorsViewController) {
        last = previous.last
        duration = previous.duration
        wattSeconds = previous.wattSeconds
    }

    override func loadView() {
        let stack = NSStackView()
        view = NativeUI.scrolling(stack,gap:8)
        func group(_ title:String,_ icon:String,_ tint:NSColor,_ rows:[(String,String)]) {
            let box = GroupSurface(vertical:9)
            let col = NSStackView()
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 5
            let header = NSStackView(views:[NativeUI.symbol(icon,label:title,tint:tint),NativeUI.makeSectionTitle(title)])
            col.addArrangedSubview(header)
            for (key,name) in rows {
                let label = NSTextField(labelWithString:name)
                label.font = .systemFont(ofSize:12)
                label.textColor = .secondaryLabelColor
                let v = NSTextField(labelWithString:"—")
                v.font = .monospacedDigitSystemFont(ofSize:12,weight:.semibold)
                v.setAccessibilityLabel(name)
                values[key] = v
                let row = NSStackView(views:[label,NSView(),v])
                row.toolTip = keys.contains(key) ? "SMC · "+key : name
                col.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo:col.widthAnchor).isActive = true
            }
            col.translatesAutoresizingMaskIntoConstraints = false
            box.body.addSubview(col)
            stack.addArrangedSubview(box)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalTo:stack.widthAnchor),
                col.topAnchor.constraint(equalTo:box.body.topAnchor),col.bottomAnchor.constraint(equalTo:box.body.bottomAnchor),
                col.leadingAnchor.constraint(equalTo:box.body.leadingAnchor),col.trailingAnchor.constraint(equalTo:box.body.trailingAnchor)
            ])
        }
        group("核心温度","thermometer.medium",.systemOrange,[("cpu","CPU 平均 / 最高"),("gpu","GPU 平均 / 最高")])
        group("电压","bolt.circle",.systemYellow,[("VD0R","直流输入"),("VP0R","12 V 供电轨")])
        group("电流","waveform",.systemCyan,[("ID0R","直流输入"),("IDBR","屏幕背光")])
        group("功率","bolt.fill",.systemGreen,[("PPBR","电池"),("PDTR","直流输入"),("PSTR","整机"),("PDBR","屏幕背光"),("average","整机平均功率")])
        group("能耗","chart.bar.fill",.systemIndigo,[("energy","累计整机能耗")])
        let note = NSTextField(labelWithString:"平均功率和能耗按本次运行期间的有效采样估算。横线表示暂无数据。")
        note.font = .systemFont(ofSize:11)
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)
    }
    func apply(data:[String:Double],temps:[TempSensorReading],visible:Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if let w = data["PSTR"], w >= 0 {
            if let last {
                let dt = now-last.time
                if dt > 0 && dt < 35 {
                    wattSeconds += (w + last.watts) * 0.5 * dt
                    duration += dt
                }
            }
            last = (now,w)
        } else { last = nil }
        guard visible, isViewLoaded else { return }
        for key in keys {
            let format = key.first == "V" ? "%.3f V" : key.first == "I" ? "%.2f A" : "%.2f W"
            values[key]?.stringValue = data[key].map{ String(format:format,$0) } ?? "—"
        }
        for g in [SensorGroup.cpu,.gpu] {
            let readings = temps.filter{$0.group == g && !$0.isComputed}.map(\.celsius)
            values[g == .cpu ? "cpu":"gpu"]?.stringValue = readings.max().map {
                String(format:"%.1f °C  /  %.1f °C", readings.reduce(0,+)/Double(readings.count),$0)
            } ?? "—"
        }
        values["energy"]?.stringValue = duration > 0 ? String(format:"%.3f Wh",wattSeconds/3600) : "—"
        values["average"]?.stringValue = duration > 0 ? String(format:"%.2f W",wattSeconds/duration) : "—"
    }
}
