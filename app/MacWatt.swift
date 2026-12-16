import SwiftUI
import AppKit
import Combine

private func number(_ x: Double, _ unit: String, _ digits: Int = 1) -> String {
    guard x.isFinite else { return "—" }
    return String(format: "%.*f", digits, x) + unit
}

extension Power {
    var plugged: Bool { external == 1 }
    var age: Double { Date().timeIntervalSince1970 - updated }
    var live: Bool { smc == 1 }
    var fresh: Bool { (live || (0...90).contains(age)) && (external == 1 || external == 0) }
    var watts: Double { fresh ? (plugged ? input : load) : .nan }
    var status: String {
        guard fresh else { return "Waiting for data" }
        if !plugged { return "On battery" }
        if live && battery < -0.1 { return "Discharging" }
        return (live ? battery > 0.1 : charging == 1) ? "Charging" : "Adapter connected"
    }
}

private struct Point {
    let time: Date
    let watts: Double
}

private struct Trend: View {
    let points: [Point]
    let tint: Color
    var body: some View {
        Canvas { ctx, size in
            guard let end = points.last?.time else { return }
            let ceiling = max(1, points.map(\.watts).max() ?? 1)
            var path = Path()
            for (i, sample) in points.enumerated() {
                let x = size.width * (1 - end.timeIntervalSince(sample.time) / 60)
                let y = size.height * (1 - sample.watts / ceiling)
                let point = CGPoint(x:x, y:y)
                if i == 0 { path.move(to:point) } else { path.addLine(to:point) }
                if i == points.count - 1 {
                    ctx.fill(Path(ellipseIn:CGRect(x:x-3,y:y-3,width:6,height:6)),with:.color(tint))
                }
            }
            ctx.stroke(path, with:.color(tint), lineWidth:2)
        }.frame(height:34).padding(.vertical,4)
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
    private let diagnostic = DispatchQueue(label: "MacWatt.diagnostics", qos: .utility)
    fileprivate var history: [Point] = []
    private var reading = false
    private let timer = DispatchSource.makeTimerSource(queue: .main)

    init() {
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.refresh(force: false) }
        timer.resume()
    }

    private func accept(_ result: Power?) {
        let now = Date()
        if power?.external != result?.external || result?.live != true ||
            !(0...2.5).contains(now.timeIntervalSince(history.last?.time ?? now)) {
            history.removeAll()
        }
        if let sample = result, sample.live, sample.watts.isFinite {
            history.removeAll { now.timeIntervalSince($0.time) > 60 }
            if let last = history.last, now.timeIntervalSince(last.time) < 0.5 { history.removeLast() }
            history.append(Point(time:now, watts:sample.watts))
        }
        power = result
    }

    private var lastSnapshot = Date.distantPast

    func refresh(force: Bool = true) {
        guard !reading else { return }
        reading = true
        let cached = !force && (0..<10).contains(Date().timeIntervalSince(lastSnapshot)) ? power : nil
        worker.async {
            var raw = cached ?? Power()
            let reused = cached != nil && mw_live_update(&raw) == 1
            let result: Power? = reused || mw_power(&raw) == 1 ? raw : nil
            DispatchQueue.main.async {
                if !reused { self.lastSnapshot = Date() }
                self.accept(result)
                self.reading = false
            }
        }
    }

    func scan() {
        guard !busy else { return }
        busy = true
        diagnostic.async {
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
    let resize: (CGFloat) -> Void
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
                Text(p.plugged ? "DC input" : "System load")
                Spacer()
                if p.plugged && p.limit.isFinite {
                    Text("Limit " + number(p.limit," W")).foregroundStyle(sky)
                }
            }.font(.callout)
            HStack(alignment:.firstTextBaseline) {
                Text(number(p.watts, " W")).font(.system(size:36,weight:.semibold,design:.rounded)).monospacedDigit()
                Spacer()
                Label(p.live ? "AppleSMC · 1 s" : "IORegistry",systemImage:p.live ? "waveform" : "clock")
                    .font(.caption).foregroundStyle(p.live ? mint : .orange)
                    .help("MacWatt polls once per second. Individual sensors may update less often.")
            }
            if p.fresh {
                HStack {
                    Text(number(p.plugged ? p.voltage : p.packVoltage, " V", 2) + "   ·   " +
                         number(p.plugged ? p.current : p.packCurrent, " A", 3)).monospacedDigit()
                    Spacer()
                    if p.live { Text("60 s").font(.caption) }
                }.foregroundStyle(.white.opacity(0.78))
                if p.live { Trend(points:model.history,tint:p.plugged ? mint : sky) }
                HStack {
                    Text("Battery " + (p.battery > 0 ? "+" : "") + number(p.battery," W")).foregroundStyle(mint)
                    Spacer()
                    Text("System " + number(p.load," W")).foregroundStyle(sky)
                }.monospacedDigit()
            }
        }
        card {
            line("Battery", p.status + " · " + number(p.percent, "%", 0))
            line("Battery temperature", number(p.temperature," °C"))
            line("Cycle count", number(p.cycles,"",0))
            line("IORegistry data age", p.age >= 0 ? number(p.age, " s",0) : "—")
        }
    }

    private var diagnostics: some View {
        card {
            HStack {
                Text("Diagnostics").bold()
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Rescan") { model.scan() }.disabled(model.busy)
            }
            if let d = model.detail, let time = model.scanned {
                line("Tp / Te / Tg estimates", [d.tp,d.te,d.tg].map { number($0,"",0) }.joined(separator:" / ") + " °C")
                line("GPU · IOReport", number(d.gpu," W",3))
                line("CPU · IOReport", number(d.cpu," W",3))
                if let p = model.power, p.bank1.isFinite {
                    let banks = [p.bank1,p.bank2,p.bank3]
                    line("Banks · mV",banks.map {number($0,"",0)}.joined(separator:" / "))
                    line("Bank spread",number(max(p.bank1,p.bank2,p.bank3)-min(p.bank1,p.bank2,p.bank3)," mV",0))
                } else {
                    line("Bank spread at scan", number(d.spread," mV",0))
                }
                line("SMC / HID / Energy", [d.smc,d.hid,d.energy].map { number($0,"",0) }.joined(separator:" / "))
                Text("Last scan " + time.formatted(date:.omitted,time:.standard) + " · — unavailable")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName:"bolt.fill").foregroundStyle(mint)
                    Text("MacWatt").font(.title3.bold())
                    Text(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.refresh() } label: { Image(systemName:"arrow.clockwise") }
                        .buttonStyle(.plain).help("Refresh readings")
                }
                if let p = model.power { summary(p) }
                else { Text("Waiting for battery data").padding() }
                if model.advanced { diagnostics }
                HStack {
                    Button(model.advanced ? "Compact" : "Sensor details") {
                        model.advanced.toggle()
                        if model.advanced { model.scan() }
                    }
                    Spacer()
                    Button("Quit") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
                }
            }
            .padding(16).frame(width: 360)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(LinearGradient(colors: [Color(red:0.10,green:0.19,blue:0.22),
            Color(red:0.07,green:0.09,blue:0.14)], startPoint:.topLeading, endPoint:.bottomTrailing))
        .environment(\.colorScheme,.dark)
        .onAppear { model.refresh() }
    }
}

// Keep SwiftUI out of the per-second menu bar update path.
@MainActor
final class StatusController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel = NSPopover()
    private let monitor = Monitor()
    private var observation: AnyCancellable?
    private var plugged: Bool?

    override init() {
        super.init()
        panel.behavior = .transient
        panel.delegate = self
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        item.button?.imagePosition = .imageLeading
        observation = monitor.$power.sink { [weak self] p in
            guard let self, let button = self.item.button else { return }
            let ac = p?.plugged == true
            if self.plugged != ac {
                self.plugged = ac
                button.image = NSImage(systemSymbolName: ac ? "bolt.fill" : "battery.75percent", accessibilityDescription: nil)
                button.toolTip = ac ? "MacWatt · DC input" : "MacWatt · System load"
            }
            let title = number(p?.watts ?? .nan, " W")
            if button.title != title { button.title = title }
        }
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if panel.isShown { panel.performClose(nil); return }
        let host = NSHostingController(rootView:
            Panel(model: monitor) { [weak self] height in
                self?.resize(height)
            }.environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        panel.contentViewController = host
        resize(monitor.advanced ? 680 : 420)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func resize(_ height: CGFloat) {
        guard let screen = item.button?.window?.screen, height > 0 else { return }
        let size = NSSize(width: 360, height: min(ceil(height), screen.visibleFrame.height - 44))
        if panel.contentSize != size { panel.contentSize = size }
    }

    func checkLayout() {
        toggle()
        for (index, delay) in [1.0, 4.0, 5.0].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let window = self.panel.contentViewController?.view.window,
                      let screen = window.screen else { exit(2) }
                let view = self.panel.contentViewController!.view
                let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
                print("Panel", index, rect, "visible", screen.visibleFrame)
                guard screen.visibleFrame.contains(rect) else { exit(1) }
                if index == 2 { exit(0) }
                self.monitor.advanced.toggle()
                if self.monitor.advanced { self.monitor.scan() }
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        panel.contentViewController = nil
    }
}

@main
@MainActor
struct MacWattApp {
    static func main() {
        if CommandLine.arguments.contains("--check-live") {
            let start = DispatchTime.now()
            var n = 0, changes = 0, previous = Double.nan
            var times = [Double]()
            let probe = Monitor()
            let observer = probe.$power.dropFirst().sink { result in
                let t = Double(DispatchTime.now().uptimeNanoseconds-start.uptimeNanoseconds)/1e9
                times.append(t)
                if let p = result, p.live {
                    n += 1
                    if previous.isFinite && previous != p.watts { changes += 1 }
                    previous = p.watts
                } else { previous = .nan }
                if times.count == 16 {
                    let gaps = zip(times.dropFirst(),times).map { $0.0 - $0.1 }
                    print("SMC samples",n,"changes",changes,"mean interval",gaps.reduce(0,+)/15,"max interval",gaps.max() ?? 0)
                    exit(n == 16 ? 0 : 1)
                }
            }
            withExtendedLifetime((probe, observer)) {
                RunLoop.main.run(until: Date().addingTimeInterval(25))
            }
            exit(2)
        }
        if CommandLine.arguments.contains("--check") {
            var p = Power()
            let ok = mw_power(&p) == 1
            var d = Detail()
            mw_detail(&d)
            print("Battery \(ok), SMC \(d.smc), HID \(d.hid), Energy \(d.energy), GPU valid \(d.gpu.isFinite)")
            exit(ok ? 0 : 1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let status = StatusController()
        if CommandLine.arguments.contains("--check-layout") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { status.checkLayout() }
        }
        withExtendedLifetime(status) { app.run() }
    }
}
