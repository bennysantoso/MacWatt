import SwiftUI
import AppKit

private func number(_ x: Double, _ unit: String, _ digits: Int = 1) -> String {
    guard x.isFinite else { return "—" }
    return String(format: "%.*f", digits, x) + unit
}

extension Power {
    var plugged: Bool { external == 1 }
    var age: Double { Date().timeIntervalSince1970 - updated }
    var fresh: Bool { (0...90).contains(age) && (external == 1 || external == 0) }
    var watts: Double { fresh ? (plugged ? input : load) : .nan }
    var status: String {
        guard fresh else { return "Menunggu data baru" }
        if !plugged { return "Daya baterai" }
        return charging == 1 ? "Mengisi" : "Adaptor terhubung"
    }
}

@MainActor
final class Monitor: ObservableObject {
    @Published var power: Power?
    @Published var detail: Detail?
    @Published var scanned: Date?
    @Published var busy = false
    @Published var advanced = false
    private let worker = DispatchQueue(label: "MacWatt.sensor", qos: .utility)
    private var reading = false
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 1
    }

    func refresh() {
        guard !reading else { return }
        reading = true
        worker.async {
            var raw = Power()
            let result: Power? = mw_power(&raw) == 1 ? raw : nil
            DispatchQueue.main.async {
                self.power = result
                self.reading = false
            }
        }
    }

    func scan() {
        guard !busy else { return }
        busy = true
        worker.async {
            var raw = Detail()
            mw_detail(&raw)
            let result = raw
            DispatchQueue.main.async {
                self.detail = result
                self.scanned = Date()
                self.busy = false
            }
        }
    }
}

struct Panel: View {
    @ObservedObject var model: Monitor
    private let mint = Color(red: 0.39, green: 0.92, blue: 0.76)
    private let sky = Color(red: 0.53, green: 0.77, blue: 1)
    private func line(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
    }
    private func card<C: View>(@ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 15))
    }

    @ViewBuilder private func summary(_ p: Power) -> some View {
        card {
            HStack {
                Text(p.plugged ? "Masukan DC" : "Beban sistem")
                Spacer()
                if p.plugged && p.limit.isFinite {
                    Text("Batas " + number(p.limit," W")).foregroundStyle(sky)
                }
            }.font(.callout)
            Text(number(p.watts, " W")).font(.system(size: 36, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if p.fresh {
                Text(number(p.plugged ? p.voltage : p.packVoltage, " V", 2) + "   ×   " +
                     number(p.plugged ? p.current : p.packCurrent, " A", 3))
                    .foregroundStyle(.secondary)
                if p.plugged && p.input > 0 && p.battery >= 0 && p.load >= 0 &&
                    abs(p.input - p.battery - p.load) < 0.05 {
                    GeometryReader { g in
                        HStack(spacing: 2) {
                            Capsule().fill(mint).frame(width: max(0,g.size.width-2) * min(1,p.battery/p.input))
                            Capsule().fill(sky)
                        }
                    }.frame(height: 6)
                }
                HStack {
                    Text("Baterai " + number(p.battery," W")).foregroundStyle(mint)
                    Spacer()
                    Text("Sistem " + number(p.load," W")).foregroundStyle(sky)
                }.monospacedDigit()
            }
        }
        card {
            line("Baterai", p.status + " · " + number(p.percent, "%", 0))
            line("Suhu baterai", number(p.temperature," °C"))
            line("Siklus", number(p.cycles,"",0))
            line("Usia data baterai", p.age >= 0 ? number(p.age, " dtk",0) : "—")
        }
    }

    private var diagnostics: some View {
        card {
            HStack {
                Text("Diagnostik").bold()
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Pindai ulang") { model.scan() }.disabled(model.busy)
            }
            if let d = model.detail, let time = model.scanned {
                line("Estimasi Tp / Te / Tg", [d.tp,d.te,d.tg].map { number($0,"",0) }.joined(separator:" / ") + " °C")
                line("GPU · IOReport", number(d.gpu," W",3))
                line("CPU · IOReport", number(d.cpu," W",3))
                line("Selisih bank", number(d.spread," mV",0))
                line("SMC / HID / Energi", [d.smc,d.hid,d.energy].map { number($0,"",0) }.joined(separator:" / "))
                Text("Pindai " + time.formatted(date:.omitted,time:.standard) + " · — data tidak tersedia")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName:"bolt.fill").foregroundStyle(mint)
                Text("MacWatt").font(.title3.bold())
                Spacer()
                Button { model.refresh() } label: { Image(systemName:"arrow.clockwise") }
                    .buttonStyle(.plain).help("Baca ulang data baterai")
            }
            if let p = model.power { summary(p) }
            else { Text("Data baterai belum tersedia").padding() }
            if model.advanced { diagnostics }
            HStack {
                Button(model.advanced ? "Ringkas" : "Detail sensor") {
                    model.advanced.toggle()
                    if model.advanced { model.scan() }
                }
                Spacer()
                Button("Keluar") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(16).frame(width: 360)
        .background(LinearGradient(colors: [Color(red:0.10,green:0.19,blue:0.22),
            Color(red:0.07,green:0.09,blue:0.14)], startPoint:.topLeading, endPoint:.bottomTrailing))
        .environment(\.colorScheme,.dark)
        .onAppear { model.refresh() }
    }
}

@main
struct MacWattApp: App {
    @StateObject private var monitor = Monitor()
    init() {
        if CommandLine.arguments.contains("--check") {
            var p = Power()
            let ok = mw_power(&p) == 1
            var d = Detail()
            mw_detail(&d)
            print("Battery \(ok), SMC \(d.smc), HID \(d.hid), Energy \(d.energy), GPU valid \(d.gpu.isFinite)")
            exit(ok ? 0 : 1)
        }
    }
    var body: some Scene {
        MenuBarExtra {
            Panel(model: monitor)
        } label: {
            let p = monitor.power
            HStack(spacing: 3) {
                Image(systemName: p?.plugged == true ? "bolt.fill" : "battery.75percent")
                Text(number(p?.watts ?? .nan," W")).monospacedDigit()
            }.help(p?.plugged == true ? "MacWatt · Masukan DC" : "MacWatt · Beban sistem")
        }.menuBarExtraStyle(.window)
    }
}
