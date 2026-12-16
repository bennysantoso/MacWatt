import SwiftUI
import AppKit
import Combine
import ServiceManagement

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
    var stats = SessionStats()
    @Published var eco = true { didSet { schedule() } }
    var panelOpen = false { didSet { schedule() } }
    var dashboardOpen = false { didSet { schedule() } }
    fileprivate var slow: Bool { eco && !panelOpen && !dashboardOpen }
    private var displayAsleep = false
    func screenSleep(_ asleep: Bool) {
        displayAsleep = asleep
        if asleep {
            timer.schedule(deadline: .distantFuture)
            stats.breakContinuity()
            history.removeAll()
        } else {
            lastSnapshot = .distantPast
            schedule()
        }
    }
    private func schedule() {
        guard !displayAsleep else { return }
        timer.schedule(deadline: .now(), repeating: .seconds(slow ? 5 : 1),
                       leeway: .milliseconds(slow ? 400 : 40))
    }
    private var reading = false
    private let timer = DispatchSource.makeTimerSource(queue: .main)

    init() {
        schedule()
        timer.setEventHandler { [weak self] in self?.refresh(force: false) }
        timer.resume()
    }

    private func accept(_ result: Power?) {
        let now = Date()
        stats.add(result, maxGap: slow ? 6 : 2.5)
        if power?.external != result?.external || result?.live != true ||
            !(0...(slow ? 6.0 : 2.5)).contains(now.timeIntervalSince(history.last?.time ?? now)) {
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
        guard !reading, !displayAsleep else { return }
        reading = true
        let cached = !force && (0..<10).contains(Date().timeIntervalSince(lastSnapshot)) ? power : nil
        worker.async {
            var raw = cached ?? Power()
            let reused = cached != nil && mw_live_update(&raw) == 1
            let result: Power? = reused || mw_power(&raw) == 1 ? raw : nil
            DispatchQueue.main.async {
                defer { self.reading = false }
                guard !self.displayAsleep else { return }
                if !reused { self.lastSnapshot = Date() }
                self.accept(result)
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
                    Button("Dashboard") { NotificationCenter.default.post(name: .init("ShowDashboard"), object: nil) }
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
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displayChanged), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displayChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showDashboard), name: .init("ShowDashboard"), object: nil)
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

    @objc private func displayChanged(_ note: Notification) {
        monitor.screenSleep(note.name == NSWorkspace.screensDidSleepNotification)
    }

    @objc private func visibilityChanged(_ note: Notification) {
        monitor.dashboardOpen = window?.occlusionState.contains(.visible) == true
    }

    private var window: NSWindow?
    @objc private func showDashboard(_ note: Notification) {
        panel.performClose(nil)
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: Dashboard(model: monitor)))
            w.title = "MacWatt"
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: w)
            NotificationCenter.default.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: w)
        }
        window?.deminiaturize(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        visibilityChanged(note)
    }
    @objc private func closed(_ note: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        monitor.dashboardOpen = false
        window = nil
    }
    @objc private func toggle() {
        guard let button = item.button else { return }
        if panel.isShown { panel.performClose(nil); return }
        monitor.panelOpen = true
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
                if index == 2 {
                    self.showDashboard(Notification(name: .init("ShowDashboard")))
                    DispatchQueue.main.asyncAfter(deadline: .now()+1) {
                        guard let w = self.window, w.isVisible, w.screen?.visibleFrame.contains(w.frame) == true else { exit(3) }
                        print("Dashboard visible", w.frame)
                        w.close()
                        exit(self.monitor.dashboardOpen ? 4 : 0)
                    }
                    return
                }
                self.monitor.advanced.toggle()
                if self.monitor.advanced { self.monitor.scan() }
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.panelOpen = false
        panel.contentViewController = nil
    }
}

@main
@MainActor
struct MacWattApp {
    static func main() {
        if CommandLine.arguments.contains("--check-session") {
            var s = SessionStats(), p = Power()
            p.smc = 1; p.external = 1; p.load = 9; p.input = 12; p.battery = 3; p.voltage = 20
            let start = Date()
            for t in [0.0,1,10] {
                if t == 1 { p.voltage = 19.8; p.current = 0.2 }
                s.add(p,maxGap:2.5,time:t,date:start.addingTimeInterval(t))
            }
            guard s.seconds == 1, abs(s.systemWh*3600-9)<0.0001, abs(s.drop-0.2)<0.001,
                  abs(s.charged*3600-3)<0.001, s.samples == 3 else { exit(1) }
            p.external = 0
            s.add(p,maxGap:2.5,time:11,date:start.addingTimeInterval(11))
            guard s.disconnects == 1, s.seconds == 1 else { exit(1) }
            s.breakContinuity()
            s.add(p,maxGap:6,time:12,date:start.addingTimeInterval(12))
            guard s.seconds == 1 else { exit(1) }
            let monitor = Monitor()
            guard monitor.slow else { exit(1) }
            monitor.dashboardOpen = true
            guard !monitor.slow else { exit(1) }
            monitor.dashboardOpen = false
            monitor.screenSleep(true)
            monitor.screenSleep(false)
            guard monitor.slow else { exit(1) }
            print("Session and scheduling checks passed")
            exit(0)
        }
        if CommandLine.arguments.contains("--check-live") {
            let start = DispatchTime.now()
            var n = 0, changes = 0, previous = Double.nan
            var times = [Double]()
            let probe = Monitor()
            probe.eco = false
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
                    if probe.stats.samples > 0 {
                        print("Voltage samples", probe.stats.samples, "min", probe.stats.low, "max", probe.stats.high, "SD", number(probe.stats.deviation, " V", 5))
                    } else {
                        print("No valid adapter voltage samples")
                    }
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

struct SessionStats {
    private var last: (Power, Double, Date)?
    var seconds = 0.0, systemWh = 0.0, inputWh = 0.0, charged = 0.0, discharged = 0.0
    var peak = 0.0, maxSpread = Double.nan, disconnects = 0
    var samples = 0, mean = 0.0, sumSquares = 0.0
    var low = Double.infinity, high = -Double.infinity, drop = Double.nan
    var deviation: Double { samples > 1 ? sqrt(max(0,sumSquares / Double(samples))) : .nan }
    mutating func breakContinuity() { last = nil }
    mutating func add(_ reading: Power?, maxGap: Double, time: Double = ProcessInfo.processInfo.systemUptime, date: Date = Date()) {
        guard let p = reading, p.live else { last = nil; return }
        defer { last = (p,time,date) }
        peak = max(peak,p.load)
        if p.bank1.isFinite {
            maxSpread = max(maxSpread.isFinite ? maxSpread : 0,max(p.bank1,p.bank2,p.bank3)-min(p.bank1,p.bank2,p.bank3))
        }
        if p.plugged {
            if let a = last?.0, !a.plugged || abs(a.voltage-p.voltage)>1 {
                samples = 0; mean = 0; sumSquares = 0; low = .infinity; high = -.infinity; drop = .nan
            }
            samples += 1
            let delta = p.voltage - mean
            mean += delta / Double(samples)
            sumSquares += delta * (p.voltage - mean)
            low = min(low,p.voltage)
            high = max(high,p.voltage)
        }
        guard let (a,t,d) = last else { return }
        let dt = time - t
        guard dt > 0, dt <= maxGap, abs(date.timeIntervalSince(d)-dt) < 0.5 else { return }
        if a.plugged != p.plugged {
            if a.plugged { disconnects += 1 }
            return
        }
        seconds += dt
        let k = dt / 7200
        systemWh += (a.load+p.load)*k
        inputWh += (a.input+p.input)*k
        charged += (max(0,a.battery)+max(0,p.battery))*k
        discharged += (max(0,-a.battery)+max(0,-p.battery))*k
        if p.plugged && p.current-a.current >= 0.1 && abs(p.voltage-a.voltage)<1 {
            drop = max(drop.isFinite ? drop : 0,a.voltage-p.voltage)
        }
    }
}

final class Explorer: ObservableObject {
    @Published var output = ""
    @Published var busy = false
    @Published var query = ""
    @Published var tab = 0
    @Published var login = SMAppService.mainApp.status
    @Published var loginError = ""

    @MainActor func setLogin(_ enabled: Bool) {
        loginError = ""
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = error.localizedDescription
        }
        login = SMAppService.mainApp.status
    }

    func probe(_ full: Bool) {
        busy = true
        output = ""
        DispatchQueue.global(qos: .utility).async {
            let task = Process(), pipe = Pipe()
            task.executableURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("Probe")
            task.arguments = full ? ["--discover","3","1000"] : []
            task.standardOutput = pipe
            task.standardError = pipe
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                let text = String(decoding:data,as:UTF8.self)
                DispatchQueue.main.async {
                    self.output = text.isEmpty ? "No data available" : text
                    self.busy = false
                }
            } catch {
                DispatchQueue.main.async { self.output = "Probe unavailable"; self.busy = false }
            }
        }
    }

}

struct Dashboard: View {
    @ObservedObject var model: Monitor
    @StateObject private var explorer = Explorer()
    var body: some View {
        let s = model.stats
        VStack(spacing:16) {
            HStack {
                Text("MacWatt").font(.title.bold())
                Spacer()
                Toggle("Eco · 5 s when closed", isOn:$model.eco).toggleStyle(.switch)
            }
            Picker("View",selection:$explorer.tab) {
                Text("Energy").tag(0)
                Text("Charger & battery").tag(1)
                Text("Sensor explorer").tag(2)
                Text("Settings").tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            if explorer.tab == 3 {
                GroupBox {
                    VStack(alignment: .leading, spacing: 16) {
                        Toggle("Launch at login", isOn: Binding(
                            get: { explorer.login == .enabled || explorer.login == .requiresApproval },
                            set: { explorer.setLogin($0) }))
                        if explorer.login == .requiresApproval {
                            Button("Review in Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        }
                        if !explorer.loginError.isEmpty { Text(explorer.loginError).foregroundStyle(.orange) }
                        Text("Keep MacWatt in a fixed location before enabling launch at login.")
                        Divider()
                        Text("Eco uses a 5-second interval in the background. Opening the panel or viewing this dashboard switches to 1 second. Automatic sampling pauses during display sleep.")
                        Text("Readings stay in memory. Session totals exclude gaps and reset when you quit.")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    explorer.login = SMAppService.mainApp.status
                }
                Spacer()
            } else if explorer.tab == 2 {
                HStack {
                    Button("USB-PD snapshot") { explorer.probe(false) }.disabled(explorer.busy)
                    Button("Full scan") { explorer.probe(true) }.disabled(explorer.busy)
                    if explorer.busy { ProgressView().controlSize(.small) }
                    TextField("Filter snapshot",text:$explorer.query)
                }
                Text("On-demand snapshot only. Raw channels may overlap or have unknown units.").foregroundStyle(.secondary)
                ScrollView([.horizontal,.vertical]) {
                    Text(explorer.output.components(separatedBy:"\n").filter { explorer.query.isEmpty || $0.localizedCaseInsensitiveContains(explorer.query) }.joined(separator:"\n"))
                        .font(.system(.caption, design:.monospaced)).textSelection(.enabled)
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            } else {
                if let p = model.power, p.live {
                    HStack {
                        Text(p.plugged ? "DC input" : "System load")
                        Text(number(p.watts," W")).font(.largeTitle.bold())
                        Spacer()
                        Text(p.status)
                    }
                    Trend(points:model.history,tint:.mint)
                    if explorer.tab == 0 {
                        LabeledContent("System · average / peak",value:number(s.seconds>0 ? s.systemWh*3600/s.seconds : .nan," W")+" / "+number(s.peak," W"))
                        LabeledContent("System energy",value:number(s.systemWh," Wh",3))
                        LabeledContent("DC input energy",value:number(s.inputWh," Wh",3))
                        LabeledContent("Battery · in / out",value:number(s.charged," Wh",3)+" / "+number(s.discharged," Wh",3))
                        LabeledContent("Observed disconnects",value:String(s.disconnects))
                        LabeledContent("Thermal pressure",value:["Nominal","Fair","Serious","Critical"][min(3,max(0,ProcessInfo.processInfo.thermalState.rawValue))])
                    } else {
                        if p.plugged {
                            LabeledContent("Profile limit / utilization",value:number(p.limit," W")+" / "+number(p.input/p.limit*100," %"))
                            LabeledContent("Min / mean / max",value:[s.low,s.mean,s.high].map { number($0," V",3) }.joined(separator:" / "))
                            LabeledContent("Voltage SD · " + String(s.samples) + " samples",value:number(s.deviation*1000," mV"))
                            LabeledContent("Largest drop at ≥0.1 A rise",value:number(s.drop*1000," mV"))
                            LabeledContent("Input − system − battery",value:number(p.input-p.load-p.battery," W",2))
                        }
                        LabeledContent("Pack",value:number(p.packVoltage," V",3)+" · "+number(p.packCurrent," A",3)+" · "+number(p.battery," W"))
                        LabeledContent("Max bank spread",value:number(s.maxSpread," mV",0))
                        Text("Sampled variation cannot measure ripple. Power residual includes timing differences.").font(.caption)
                    }
                } else { Text("Waiting for valid AppleSMC readings") }
                Spacer()
                HStack {
                    Text(number(s.seconds," s",0)+" covered · estimates in memory").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset session") { model.stats = SessionStats(); model.refresh() }
                }
            }
        }.monospacedDigit().padding(24).frame(width:580,height:550)
    }
}
