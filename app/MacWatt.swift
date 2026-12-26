import SwiftUI
import AppKit
import Combine
import ServiceManagement

func number(_ x: Double, _ unit: String, _ digits: Int = 1) -> String {
    guard x.isFinite else { return "—" }
    return String(format: "%.*f", digits, x) + unit
}

private var versionLabel: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? ""
    let channel = info?["MacWattChannel"] as? String
    return version + (channel.map { "-" + $0 } ?? "")
}

extension Power {
    var capacityRatio: Double {
        guard designMAh > 0, rawMaxMAh > 0 else { return .nan }
        return rawMaxMAh / designMAh * 100
    }
    var bankSpread: Double {
        guard live, bank1.isFinite, bank2.isFinite, bank3.isFinite else { return .nan }
        return max(bank1,bank2,bank3)-min(bank1,bank2,bank3)
    }
    // Consistency heuristic only. Never use this to judge charger compliance.
    var matchedProfile: Bool {
        plugged && live && limit.isFinite && limit > 0 && nominalVoltage >= 4 &&
            abs(voltage - nominalVoltage) <= max(0.5, nominalVoltage * 0.05)
    }
    func changedProfile(from old: Power) -> Bool {
        matchedProfile && old.matchedProfile &&
            (abs(limit-old.limit) > 0.01 || abs(nominalVoltage-old.nominalVoltage) > 0.01)
    }
    var plugged: Bool { external == 1 }
    var age: Double { Date().timeIntervalSince1970 - updated }
    var live: Bool { smc == 1 }
    var fresh: Bool { (live || (0...90).contains(age)) && (external == 1 || external == 0) }
    var watts: Double { fresh ? (plugged ? input : load) : .nan }
    var timeLeft: String {
        guard remainingSeconds.isFinite else { return "—" }
        let minutes = Int((remainingSeconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
    var status: String {
        guard fresh else { return "Waiting for data" }
        if !plugged { return "On battery" }
        if live && battery < -0.1 { return "Discharging" }
        return (live ? battery > 0.1 : charging == 1) ? "Charging" : "Adapter connected"
    }
}

private struct Trend: View {
    let points: [LivePoint]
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
            .accessibilityElement()
            .accessibilityLabel("Power, last 60 seconds")
            .accessibilityValue(number(points.last?.watts ?? .nan," W"))
    }
}

@MainActor
final class Monitor: ObservableObject {
    @Published var power: Power?
    @Published var detail: Detail?
    @Published var scanned: Date?
    @Published var busy = false
    @Published var advanced = false
    private let worker = DispatchQueue(label: "MacWatt.sensor", qos: .utility, autoreleaseFrequency: .workItem)
    private let diagnostic = DispatchQueue(label: "MacWatt.diagnostics", qos: .utility, autoreleaseFrequency: .workItem)
    fileprivate var history: [LivePoint] = []
    var stats = SessionStats()
    @Published var test = VoltageTest()
    private var generation = 0
    private var gapLimit: Double { slow ? 6 : 2.5 }
    private var previousGapLimit = 0.0
    @Published var eco = true { didSet { if oldValue != eco { schedule() } } }
    var panelOpen = false { didSet { if oldValue != panelOpen { schedule() } } }
    var dashboardOpen = false { didSet { if oldValue != dashboardOpen { schedule(); updateApps() } } }
    let apps = AppMonitor()
    var appsTabOpen = false { didSet { updateApps() } }
    private func updateApps() { apps.active = dashboardOpen && appsTabOpen && !displayAsleep }
    fileprivate var slow: Bool { eco && !panelOpen && !dashboardOpen }
    private var displayAsleep = false
    func screenSleep(_ asleep: Bool) {
        generation += 1
        displayAsleep = asleep
        updateApps()
        if asleep {
            timer.schedule(deadline: .distantFuture)
            stats.breakContinuity()
            if test.active { test.stop("Interrupted by display sleep") }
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
    private var lastPoll = -Double.infinity
    private var reading = false
    private let timer = DispatchSource.makeTimerSource(queue: .main)

    init() {
        schedule()
        timer.setEventHandler { [weak self] in self?.refresh(force: false) }
        timer.resume()
    }

    private func accept(_ result: Power?) {
        let now = Date()
        let gap = max(gapLimit,previousGapLimit)
        previousGapLimit = gapLimit
        stats.add(result, maxGap: gap)
        if test.active { test.add(result) }
        if power?.external != result?.external || result?.live != true ||
            !(0...gap).contains(now.timeIntervalSince(history.last?.time ?? now)) {
            history.removeAll()
        }
        if let sample = result, sample.live, sample.watts.isFinite {
            history.removeAll { now.timeIntervalSince($0.time) > 60 }
            if let last = history.last, now.timeIntervalSince(last.time) < 0.5 { history.removeLast() }
            history.append(LivePoint(time:now, frame:sample))
        }
        power = result
    }

    private var lastSnapshot = Date.distantPast

    func refresh(force: Bool = true) {
        guard !reading, !displayAsleep else { return }
        // Coalesce re-arming the timer when switching from the panel to Dashboard.
        if !force, ProcessInfo.processInfo.systemUptime - lastPoll < 0.35 { return }
        lastPoll = ProcessInfo.processInfo.systemUptime
        reading = true
        let epoch = generation
        let cached = !force && (0..<10).contains(Date().timeIntervalSince(lastSnapshot)) ? power : nil
        worker.async {
            var raw = cached ?? Power()
            let reused = cached != nil && mw_live_update(&raw) == 1
            let result: Power? = reused || mw_power(&raw) == 1 ? raw : nil
            DispatchQueue.main.async {
                defer { self.reading = false }
                guard !self.displayAsleep, epoch == self.generation else { return }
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
                if p.matchedProfile {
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
            if p.fresh && !p.plugged {
                line("Time left · macOS estimate", p.timeLeft)
            }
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
                    Text(versionLabel).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.refresh() } label: { Image(systemName:"arrow.clockwise") }
                        .buttonStyle(.plain).help("Refresh readings").accessibilityLabel("Refresh readings")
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

    }
}

// Keep SwiftUI out of the per-second menu bar update path.
@MainActor
final class StatusController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: NSPopover?
    private var cleanup: DispatchWorkItem?
    private weak var lastPanelHost: NSViewController?
    private weak var lastDashboardHost: NSViewController?
    private let monitor = Monitor()
    private var observation: AnyCancellable?
    private var plugged: Bool?

    override init() {
        super.init()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displayChanged), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displayChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showDashboard), name: .init("ShowDashboard"), object: nil)
        item.button?.target = self
        if !CommandLine.arguments.contains("--benchmark-ui") && !CommandLine.arguments.contains("--check-layout") {
            item.button?.action = #selector(toggle)
        }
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
        if !monitor.dashboardOpen && monitor.test.active { monitor.test.stop("Window hidden") }
    }

    private var window: NSWindow?
    private weak var activeExplorer: Explorer?
    @objc private func showDashboard(_ note: Notification) {
        panel?.performClose(nil)
        cleanup?.cancel()
        if window == nil {
            let explorer = Explorer()
            activeExplorer = explorer
            let w = NSWindow(contentViewController: NSHostingController(rootView: Dashboard(model: monitor, explorer: explorer)))
            w.title = "MacWatt " + versionLabel
            w.isReleasedWhenClosed = false
            w.center()
            lastDashboardHost = w.contentViewController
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
        monitor.appsTabOpen = false
        if monitor.test.active { monitor.test.stop("Dashboard closed") }
        let closing = window
        window = nil
        DispatchQueue.main.async { closing?.contentViewController = nil }
        releaseUnusedMemory()
    }

    // A single delayed pass after the last view closes, never on the sampling timer.
    private func releaseUnusedMemory() {
        cleanup?.cancel()
        guard window == nil, panel == nil else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.window == nil, self.panel == nil else { return }
            self.cleanup = nil
            _ = malloc_zone_pressure_relief(nil, 0)
        }
        cleanup = task
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5,execute:task)
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if let panel { panel.performClose(nil); return }
        cleanup?.cancel()
        let panel = NSPopover()
        panel.behavior = CommandLine.arguments.contains("--benchmark-ui") || CommandLine.arguments.contains("--check-layout") ? .applicationDefined : .transient
        panel.delegate = self
        self.panel = panel
        monitor.panelOpen = true
        let host = NSHostingController(rootView:
            Panel(model: monitor) { [weak self] height in
                self?.resize(height)
            }.environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        lastPanelHost = host
        panel.contentViewController = host
        resize(monitor.advanced ? 680 : 420)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func resize(_ height: CGFloat) {
        guard let panel, let screen = item.button?.window?.screen, height > 0 else { return }
        let size = NSSize(width: 360, height: min(ceil(height), screen.visibleFrame.height - 44))
        if panel.contentSize != size { panel.contentSize = size }
    }

    // Exercise real windows without reading the contents of any other app.
    func benchmark(_ stage: Int = 0, priorValid: Bool = true) {
        if stage == 1 && panel == nil { toggle() }
        if stage == 2 { showDashboard(Notification(name: .init("ShowDashboard"))) }
        if stage == 3 { window?.close() }
        let names = ["eco", "panel", "dashboard", "eco-after"]
        DispatchQueue.main.asyncAfter(deadline: .now()+2) {
            let start = ProcessInfo.processInfo.systemUptime
            var initial = [Double](repeating:0,count:5)
            guard mw_usage(&initial) == 1 else { exit(2) }
            var updates = 0, valid = true
            let observer = self.monitor.$power.dropFirst().sink { p in
                updates += 1
                valid = valid && p?.live == true && (self.panel?.isShown ?? false) == (stage == 1)
                    && self.monitor.dashboardOpen == (stage == 2)
                    && self.monitor.slow == (stage == 0 || stage == 3)
            }
            DispatchQueue.main.asyncAfter(deadline: .now()+25) {
                observer.cancel()
                var end = [Double](repeating:0,count:5)
                guard mw_usage(&end) == 1 else { exit(2) }
                let duration = ProcessInfo.processInfo.systemUptime-start
                let expected = stage == 0 || stage == 3 ? 5 : 25
                valid = valid && abs(updates-expected) <= 1
                print(names[stage], valid ? "OK" : "invalid", updates, "updates",
                      number((end[0]-initial[0])*100/duration,"% CPU",3),
                      number(end[1]," MiB RSS"), number(end[2]," MiB footprint"),
                      "idle/interrupt wakes",end[3]-initial[3],end[4]-initial[4])
                fflush(stdout)
                if stage == 3 {
                    let released = self.lastPanelHost == nil && self.lastDashboardHost == nil
                    print("View controllers released",released)
                    exit(released && valid && priorValid ? 0 : 1)
                }
                self.benchmark(stage+1, priorValid:priorValid && valid)
            }
        }
    }

    private func checkSettledIdle() {
        let start = ProcessInfo.processInfo.systemUptime
        var before = [Double](repeating:0,count:5)
        guard mw_usage(&before) == 1 else { exit(6) }
        var samples = 0, valid = true
        let observation = monitor.$power.dropFirst().sink { p in
            samples += 1
            valid = valid && self.monitor.slow && p?.live == true
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+60) {
            observation.cancel()
            var end = [Double](repeating:0,count:5)
            guard mw_usage(&end) == 1 else { exit(6) }
            let duration = ProcessInfo.processInfo.systemUptime-start
            guard valid && abs(samples-12) <= 1 else { exit(9) }
            print("Idle after repeated closes",samples,"samples",number((end[0]-before[0])*100/duration,"% CPU",3),
                  number(end[1]," MiB RSS"), number(end[2]," MiB footprint"))
            exit(0)
        }
    }

    func checkLayout(round: Int = 1) {
        toggle()
        for (index, delay) in [1.0, 4.0, 5.0].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let window = self.panel?.contentViewController?.view.window,
                      let screen = window.screen else { exit(2) }
                guard let view = self.panel?.contentViewController?.view else { exit(2) }
                let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
                print("Panel", index, rect, "visible", screen.visibleFrame)
                guard screen.visibleFrame.contains(rect) else { exit(1) }
                if index == 2 {
                    self.showDashboard(Notification(name: .init("ShowDashboard")))
                    self.activeExplorer?.tab = 5
                    self.activeExplorer?.batteryTab = round-1
                    DispatchQueue.main.asyncAfter(deadline: .now()+1) {
                        guard self.activeExplorer?.batteryTab == round-1 else { exit(8) }
                        guard let w = self.window, w.isVisible, w.screen?.visibleFrame.contains(w.frame) == true else { exit(3) }
                        print("Dashboard visible", w.frame)
                        w.close()
                        guard !self.monitor.dashboardOpen else { exit(4) }
                        DispatchQueue.main.asyncAfter(deadline: .now()+2) {
                            guard self.lastDashboardHost == nil, self.lastPanelHost == nil, self.activeExplorer == nil else { exit(5) }
                            var usage = [Double](repeating:0,count:5)
                            guard mw_usage(&usage) == 1 else { exit(6) }
                            print("Closed cycle",round,number(usage[1]," MiB RSS"),number(usage[2]," MiB footprint"))
                            if round < 3 && CommandLine.arguments.contains("--repeat-layout") {
                                self.checkLayout(round:round+1)
                            } else if CommandLine.arguments.contains("--check-idle") {
                                self.checkSettledIdle()
                            } else { exit(0) }
                        }
                    }
                    return
                }
                self.monitor.advanced.toggle()
                if self.monitor.advanced { self.monitor.scan() }
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPopover, closing === panel else { return }
        monitor.panelOpen = false
        closing.contentViewController = nil
        panel = nil
        releaseUnusedMemory()
    }
}

@main
@MainActor
struct MacWattApp {
    static func main() {
        if CommandLine.arguments.contains("--check-profile-stress") {
            // Accelerated synthetic replay, separate from monitoring and sensor discovery.
            var session = SessionStats(), p = Power()
            let origin = Date()
            p.smc = 1; p.external = 1; p.input = 15; p.voltage = 20; p.load = 5
            p.packCurrent = 0.8; p.battery = 10; p.updated = origin.timeIntervalSince1970
            p.bank1 = 4100; p.bank2 = 4101; p.bank3 = 4102; p.temperature = 30
            let count = 72 * 3600
            for second in 0...count {
                p.percent = Double(min(100,second / 2400))
                session.add(p,maxGap:2.5,time:Double(second),date:origin.addingTimeInterval(Double(second)))
            }
            let visited = session.profile.charge.filter { $0.seconds > 0 }
            guard visited.count == 21, session.profile.discharge.count == 21,
                  session.profile.discharge.allSatisfy({ $0.seconds == 0 }),
                  abs(session.charged-720) < 0.001,
                  visited.allSatisfy({ abs($0.watts-10)<0.001 && $0.widestSpread == 2 }),
                  abs(session.chargingTrend.latest-10) < 0.001 else { exit(1) }
            print("Synthetic profile replay passed",count+1,"samples · 42 fixed bands")
            exit(0)
        }
        if CommandLine.arguments.contains("--check-session") {
            var s = SessionStats(), p = Power()
            p.smc = 1; p.external = 1; p.load = 9; p.input = 12; p.battery = 3; p.voltage = 20
            let start = Date()
            for t in [0.0,1] {
                if t == 1 { p.voltage = 19.8; p.current = 0.2 }
                s.add(p,maxGap:2.5,time:t,date:start.addingTimeInterval(t))
            }
            guard s.seconds == 1, abs(s.systemWh*3600-9)<0.0001, abs(s.drop-0.2)<0.001,
                  abs(s.charged*3600-3)<0.001, s.samples == 2 else { exit(1) }
            s.add(p,maxGap:2.5,time:10,date:start.addingTimeInterval(10))
            guard s.samples == 1, s.drop.isNaN, s.seconds == 1 else { exit(1) }
            guard p.capacityRatio.isNaN else { exit(1) }
            p.designMAh = 4500; p.rawMaxMAh = 4590
            guard abs(p.capacityRatio-102)<0.001 else { exit(1) }
            p.bank1 = 4298; p.bank2 = 4300; p.bank3 = 4301
            guard p.bankSpread == 3 else { exit(1) }
            p.bank2 = .nan
            guard p.bankSpread.isNaN else { exit(1) }
            for (seconds,text) in [(Double.nan,"—"),(0,"0 min"),(3569,"59 min"),(3599,"1 h 0 min"),(53040,"14 h 44 min")] {
                p.remainingSeconds = seconds
                guard p.timeLeft == text else { exit(11) }
            }
            let points = [1.0,1,2,3,Double.nan,5,6].enumerated().map { index, watts in
                var f = p
                f.battery = watts
                return LivePoint(time:start.addingTimeInterval(Double(index)),frame:f)
            }
            let observed = ChangeStats(points,.battery)
            guard observed.changes == 3, observed.intervals == 1, observed.mean == 1,
                  observed.low == 1, observed.high == 6,
                  ChangeStats(Array(points.prefix(3)),.battery).mean.isNaN else { exit(1) }
            var crossing = SessionStats()
            crossing.add(p,maxGap:2.5,time:0,date:start)
            p.battery = -3
            crossing.add(p,maxGap:2.5,time:1,date:start.addingTimeInterval(1))
            guard abs(crossing.charged*3600-0.75)<0.001,
                  abs(crossing.discharged*3600-0.75)<0.001 else { exit(1) }
            // Energy must skip a lost reading at 2 s and a 300 s sleep, when uptime pauses but the clock jumps.
            var faults = SessionStats(), steady = Power()
            steady.smc = 1; steady.external = 1; steady.load = 10; steady.voltage = 20
            for (t,asleep) in [(0.0,0.0),(1,0),(2,0),(3,0),(4,0),(5,300),(6,300)] {
                faults.add(t == 2 ? nil : steady,maxGap:2.5,time:t,date:start.addingTimeInterval(t+asleep))
            }
            guard faults.seconds == 3, abs(faults.systemWh*3600-30)<0.0001, faults.disconnects == 0 else { exit(10) }
            // Just after unplugging, SMC can still report input, so that reading is not live.
            var unplug = SessionStats(), source = steady
            for (t,external,smc) in [(0.0,1.0,1.0),(1,0,0),(2,0,1)] {
                source.external = external; source.smc = smc
                unplug.add(source,maxGap:2.5,time:t,date:start.addingTimeInterval(t))
            }
            guard unplug.disconnects == 1, unplug.seconds == 0 else { exit(12) }
            var trial = VoltageTest()
            trial.start()
            for i in 0...30 { trial.add(p, at: Double(i)) }
            guard trial.complete, trial.count == 31 else { exit(1) }
            trial.start()
            trial.add(p, at: 0)
            trial.add(nil, at: 1)
            guard !trial.active, !trial.complete else { exit(1) }
            p.external = 0
            s.add(p,maxGap:2.5,time:11,date:start.addingTimeInterval(11))
            guard s.disconnects == 1, s.seconds == 1 else { exit(1) }
            s.breakContinuity()
            s.add(p,maxGap:6,time:12,date:start.addingTimeInterval(12))
            guard s.seconds == 1 else { exit(1) }
            guard MemoryLayout<Power>.size == 22 * MemoryLayout<Double>.size else { exit(1) }
            let monitor = Monitor()
            guard monitor.slow else { exit(1) }
            monitor.dashboardOpen = true
            guard !monitor.slow else { exit(1) }
            monitor.dashboardOpen = false
            monitor.screenSleep(true)
            monitor.screenSleep(false)
            guard monitor.slow else { exit(1) }
            var adapter = Power()
            adapter.external = 1; adapter.smc = 1; adapter.nominalVoltage = 20
            adapter.voltage = 19.8; adapter.limit = 30
            var check = SessionStats()
            check.add(adapter,maxGap:2,time:0,date:start)
            trial.start(); trial.add(adapter,at:0)
            adapter.limit = 60
            check.add(adapter,maxGap:2,time:1,date:start.addingTimeInterval(1))
            trial.add(adapter,at:1)
            guard check.profileChanges == 1, check.samples == 1, !trial.active else { exit(8) }
            adapter.voltage = 9
            guard !adapter.matchedProfile else { exit(9) }
            // 20 V to 9 V: the menu can lag the voltage, and a transition can fail SMC validation.
            var late = adapter, invalid = adapter, settled = adapter, unplugged = adapter
            late.limit = 60; invalid.smc = 0
            settled.nominalVoltage = 9; settled.limit = 27
            unplugged.external = 0; unplugged.voltage = 0
            adapter.voltage = 19.8
            for (frames, changes) in [([adapter,late,settled],1), ([adapter,invalid,settled],1),
                                      ([adapter,late,adapter],0), ([adapter,unplugged,settled],0)] {
                var counter = SessionStats()
                for (i,frame) in frames.enumerated() {
                    counter.add(frame,maxGap:2,time:Double(i),date:start.addingTimeInterval(Double(i)))
                }
                guard counter.profileChanges == changes else { exit(15) }
            }
            guard BatteryProfile.check(), ChargingTrend.check() else { exit(7) }
            guard AppLedger.check() else { exit(13) }
            // Apps are scanned only while their tab is visible and the display is awake.
            monitor.dashboardOpen = true
            guard !monitor.apps.active else { exit(14) }
            monitor.appsTabOpen = true
            guard monitor.apps.active else { exit(14) }
            monitor.screenSleep(true)
            guard !monitor.apps.active else { exit(14) }
            monitor.screenSleep(false)
            guard monitor.apps.active else { exit(14) }
            monitor.dashboardOpen = false
            guard !monitor.apps.active else { exit(14) }
            print("Battery, session and scheduling checks passed")
            exit(0)
        }
        let extended = CommandLine.arguments.contains("--check-battery")
        let adapterTest = CommandLine.arguments.contains("--check-adapter")
        if extended || adapterTest || CommandLine.arguments.contains("--check-live") {
            var trial = VoltageTest()
            if adapterTest { trial.start() }
            let count = extended ? 123 : (adapterTest ? 32 : 16)
            let start = DispatchTime.now()
            var n = 0, changes = 0, previous = Double.nan
            var times = [Double]()
            let probe = Monitor()
            probe.eco = false
            let observer = probe.$power.dropFirst().sink { result in
                let t = Double(DispatchTime.now().uptimeNanoseconds-start.uptimeNanoseconds)/1e9
                times.append(t)
                if adapterTest { trial.add(result,at:t) }
                if let p = result, p.live {
                    n += 1
                    if previous.isFinite && previous != p.watts { changes += 1 }
                    previous = p.watts
                } else { previous = .nan }
                if times.count == count {
                    let gaps = zip(times.dropFirst(),times).map { $0.0 - $0.1 }
                    if probe.stats.samples > 0 {
                        print("Voltage samples", probe.stats.samples, "min", probe.stats.low, "max", probe.stats.high, "SD", number(probe.stats.deviation, " V", 5))
                    } else {
                        print("No valid adapter voltage samples")
                    }
                    let session = probe.stats.profile
                    print("Profile coverage · charge",session.charge.reduce(0) { $0 + $1.seconds },"s · discharge",session.discharge.reduce(0) { $0 + $1.seconds },"s")
                    print("SMC samples",n,"changes",changes,"mean interval",gaps.reduce(0,+)/Double(count-1),"max interval",gaps.max() ?? 0)
                    if extended {
                        let trend = probe.stats.chargingTrend
                        print("Full charging minutes", number(trend.previous," W",2),number(trend.latest," W",2))
                        for (mode,bands) in [("charge",session.charge),("discharge",session.discharge)] {
                            for (index,b) in bands.enumerated() where b.seconds > 0 {
                                print(mode,"lower bound",index*5,number(b.seconds," s"),number(b.watts," W",2),number(b.amps," A",3),number(b.peakTemperature," C"),number(b.widestSpread," mV"))
                            }
                        }
                    }
                    if adapterTest {
                        print("Voltage test",trial.message,number(trial.span," s",2),"profile changes",probe.stats.profileChanges)
                        if !trial.complete { exit(3) }
                    }
                    exit(n == count ? 0 : 1)
                }
            }
            withExtendedLifetime((probe, observer)) {
                RunLoop.main.run(until: Date().addingTimeInterval(Double(count+10)))
            }
            exit(2)
        }
        if CommandLine.arguments.contains("--check-apps") {
            var ledger = AppLedger(), usage = [Double](repeating:0,count:5), cost = 0.0
            for round in 0..<2 {
                if round > 0 { Thread.sleep(forTimeInterval:5) }
                guard mw_usage(&usage) == 1 else { exit(2) }
                let before = usage[0]
                let scan = AppScan.read()
                guard mw_usage(&usage) == 1 else { exit(2) }
                cost = usage[0]-before
                print("Scan",round,scan.cpu.count,"readable",scan.unreadable,"unreadable",scan.gpu?.count ?? 0,"GPU clients",number(cost*1000," ms CPU"))
                ledger.add(scan)
            }
            var p = Power()
            print("Source",mw_power(&p) == 1 ? (p.plugged ? "adapter" : "battery") : "unknown",
                  "· Low Power Mode",ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")
            print("CPU total",number(ledger.watts," W",3),"over",number(ledger.window," s",2))
            for sort in [AppSort.cpu,.gpu] {
                print("By",sort.rawValue)
                for row in ledger.top(sort,5) { print(" ",row.app.name,number(row.watts," W",3),number(row.gpu," % GPU")) }
            }
            exit(ledger.watts.isFinite && ledger.watts > 0 ? 0 : 1)
        }
        if CommandLine.arguments.contains("--check") {
            var p = Power()
            let ok = mw_power(&p) == 1
            var d = Detail()
            mw_detail(&d)
            print("Selected profile",p.matchedProfile,number(p.nominalVoltage," V"),number(p.limit," W"),"live",number(p.voltage," V",3))
            print("Build",versionLabel,"raw maximum",number(p.rawMaxMAh," mAh",0),"design",number(p.designMAh," mAh",0),"ratio",number(p.capacityRatio," %"),"spread",number(p.bankSpread," mV",0))
            print("Battery \(ok), SMC \(d.smc), HID \(d.hid), Energy \(d.energy), GPU valid \(d.gpu.isFinite)")
            exit(ok ? 0 : 1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let status = StatusController()
        if CommandLine.arguments.contains("--benchmark-ui") { status.benchmark() }
        if CommandLine.arguments.contains("--check-layout") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { status.checkLayout() }
        }
        withExtendedLifetime(status) { app.run() }
    }
}

struct SessionStats {
    var profile = BatteryProfile()
    var profileChanges = 0
    var chargingTrend = ChargingTrend()
    private var last: (Power, Double, Date)?
    var seconds = 0.0, systemWh = 0.0, inputWh = 0.0, charged = 0.0, discharged = 0.0
    var peak = 0.0, maxSpread = Double.nan, disconnects = 0
    var samples = 0, mean = 0.0, sumSquares = 0.0
    var low = Double.infinity, high = -Double.infinity, drop = Double.nan
    var deviation: Double { samples > 1 ? sqrt(max(0,sumSquares / Double(samples))) : .nan }
    private var wasPlugged: Bool?
    private var lastMatched: Power? // Kept through mismatched readings while the adapter stays connected.
    mutating func breakContinuity() { last = nil; wasPlugged = nil; lastMatched = nil; chargingTrend = ChargingTrend() }
    private mutating func trackSource(_ p: Power) {
        guard p.external == 0 || p.external == 1 else { return }
        if wasPlugged == true && !p.plugged { disconnects += 1 }
        if !p.plugged { lastMatched = nil }
        wasPlugged = p.plugged
    }
    mutating func add(_ reading: Power?, maxGap: Double, time: Double = ProcessInfo.processInfo.systemUptime, date: Date = Date()) {
        guard let p = reading, p.live else {
            // The power source stays known when only the SMC values are rejected.
            if let reading { trackSource(reading) }
            last = nil; chargingTrend = ChargingTrend()
            return
        }
        defer { last = (p,time,date) }
        peak = max(peak,p.load)
        if p.bank1.isFinite {
            maxSpread = max(maxSpread.isFinite ? maxSpread : 0,max(p.bank1,p.bank2,p.bank3)-min(p.bank1,p.bank2,p.bank3))
        }
        if let (_,t,d) = last {
            let dt = time - t
            if dt <= 0 || dt > maxGap || abs(date.timeIntervalSince(d)-dt) >= 0.5 { breakContinuity() }
        }
        trackSource(p)
        if p.plugged {
            let changed = lastMatched.map { p.changedProfile(from:$0) } ?? false
            if p.matchedProfile { lastMatched = p }
            if changed { profileChanges += 1 }
            if changed || (last.map({ !$0.0.plugged || abs($0.0.voltage-p.voltage)>1 }) ?? true) {
                samples = 0; mean = 0; sumSquares = 0; low = .infinity; high = -.infinity; drop = .nan
            }
            samples += 1
            let delta = p.voltage - mean
            mean += delta / Double(samples)
            sumSquares += delta * (p.voltage - mean)
            low = min(low,p.voltage)
            high = max(high,p.voltage)
        }
        guard let (a,t,_) = last else { return }
        let dt = time - t
        chargingTrend.add(a,p,dt)
        guard a.plugged == p.plugged else { return }
        profile.add(a,p,dt)
        seconds += dt
        let k = dt / 7200
        systemWh += (a.load+p.load)*k
        inputWh += (a.input+p.input)*k
        // Integrate the two triangles separately when linear interpolation crosses zero.
        if a.battery * p.battery < 0 {
            let scale = k / abs(a.battery - p.battery)
            let positive = max(a.battery,p.battery), negative = min(a.battery,p.battery)
            charged += positive * positive * scale
            discharged += negative * negative * scale
        } else {
            charged += max(0,a.battery+p.battery)*k
            discharged += max(0,-a.battery-p.battery)*k
        }
        if p.plugged && p.current-a.current >= 0.1 && abs(p.voltage-a.voltage)<1 {
            drop = max(drop.isFinite ? drop : 0,a.voltage-p.voltage)
        }
    }
}

// Passive, bounded test. Shares the menu sampler and never generates load.
struct VoltageTest {
    private(set) var active = false, complete = false
    private(set) var message = "Ready", count = 0
    private(set) var span = 0.0, low = Double.infinity, high = -Double.infinity
    private var first = 0.0, previous = 0.0, initial = 0.0
    private var initialProfile: Power?
    mutating func start() {
        self = VoltageTest()
        active = true
        message = "Waiting for a sample"
    }
    mutating func stop(_ reason: String) { active = false; message = reason }
    mutating func add(_ reading: Power?, at time: Double = ProcessInfo.processInfo.systemUptime) {
        guard active else { return }
        guard let p = reading, p.live, p.plugged, p.voltage.isFinite else {
            stop("Interrupted · live adapter data unavailable")
            return
        }
        if count == 0 { first = time; initial = p.voltage; initialProfile = p }
        else if let initialProfile, p.changedProfile(from:initialProfile) {
            stop("Interrupted · selected profile changed")
            return
        }
        else if time - previous > 2.5 || abs(p.voltage-initial) > 1 {
            stop("Interrupted · gap or voltage step over 1 V")
            return
        }
        previous = time
        span = time-first
        count += 1
        low = min(low,p.voltage)
        high = max(high,p.voltage)
        message = "Sampling"
        if span >= 30 { complete = true; stop("Completed") }
    }
}

final class Explorer: ObservableObject {
    @Published var output = "" { didSet { filterRows() } }
    @Published private(set) var filtered = ""
    private func filterRows() {
        filtered = query.isEmpty ? output : output.components(separatedBy:"\n").filter {
            $0.localizedCaseInsensitiveContains(query)
        }.joined(separator:"\n")
    }
    @Published var busy = false
    @Published var query = "" { didSet { filterRows() } }
    @Published var tab = 0
    @Published var confirmReset = false
    @Published var channelIndex = 0
    @Published var batteryTab = 0
    @Published var appSort = AppSort.cpu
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
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let task = Process(), pipe = Pipe()
            task.executableURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("Probe")
            task.arguments = full ? ["--discover","3","1000"] : []
            task.standardOutput = pipe
            task.standardError = pipe
            do {
                try task.run()
                // Read the pipe even when the window closes so the child cannot block.
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                guard self != nil else { return }
                let text = String(decoding:data,as:UTF8.self)
                let failed = task.terminationStatus != 0
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.output = (failed ? "Incomplete scan · probe exited early\n" : "") + (text.isEmpty ? "No data available" : text)
                    self.busy = false
                }
            } catch {
                DispatchQueue.main.async { self?.output = "Probe unavailable"; self?.busy = false }
            }
        }
    }

}

// Dashboard rows: label left, value right, matching the panel.
private struct DataRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.foregroundStyle(.secondary)
            Spacer()
            configuration.content
        }.accessibilityElement(children:.combine)
    }
}

struct Dashboard: View {
    @ObservedObject var model: Monitor
    @ObservedObject var explorer: Explorer
    var body: some View {
        let s = model.stats
        VStack(spacing:14) {
            HStack {
                Text("MacWatt").font(.title.bold())
                Spacer()
                Toggle("Eco · 5 s when closed", isOn:$model.eco).toggleStyle(.switch)
            }
            Picker("View",selection:$explorer.tab) {
                Text("Energy").tag(0)
                Text("Charger").tag(1)
                Text("Battery").tag(5)
                Text("Apps").tag(6)
                Text("Sensors").tag(2)
                Text("Test").tag(4)
                Text("Settings").tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            if explorer.tab == 6 {
                AppsView(apps:model.apps, load:model.power?.live == true ? model.power?.load ?? .nan : .nan, sort:$explorer.appSort)
                    .onAppear { model.appsTabOpen = true }
                    .onDisappear { model.appsTabOpen = false }
            } else if explorer.tab == 5 {
                Picker("Battery view", selection:$explorer.batteryTab) {
                    Text("Overview").tag(0)
                    Text("Charge curve").tag(1)
                    Text("Discharge curve").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                if explorer.batteryTab != 0 {
                    if explorer.batteryTab == 1 {
                        LabeledContent("Last two full minutes of charging",
                            value:number(s.chargingTrend.previous," W",2)+" → "+number(s.chargingTrend.latest," W",2)).labeledContentStyle(DataRow())
                    }
                    if let p = model.power, !(0...90).contains(p.age) {
                        Text("Waiting for a fresh macOS charge level. Band averages are paused.").font(.caption).foregroundStyle(.orange)
                    }
                    BatteryCurve(profile:s.profile, charging:explorer.batteryTab == 1)
                } else if let p = model.power {
                    VStack(alignment:.leading, spacing:7) {
                        HStack {
                            Text(number(p.percent,"%",0)).font(.largeTitle.bold())
                            Spacer()
                            Text(p.status)
                        }
                        ChannelChart(points:model.history,channel:.battery,compact:true)
                        LabeledContent("Charge rate · relative to design",value:p.live && p.plugged && p.battery > 0.1 && p.packCurrent > 0 && p.designMAh > 0 ? number(1000*p.packCurrent/p.designMAh," C",3) : "—")
                        LabeledContent("Temperature / cycles", value:number(p.temperature," °C")+" / "+number(p.cycles,"",0))
                        if p.fresh {
                            LabeledContent("Pack",value:number(p.packVoltage," V",3)+" · "+number(p.packCurrent," A",3)+" · "+number(p.battery," W"))
                            if !p.plugged { LabeledContent("Time left · macOS estimate",value:p.timeLeft) }
                            else {
                                Button("Inspect raw charging flags") {
                                    explorer.tab = 2
                                    explorer.query = "Reason raw"
                                    explorer.probe(false)
                                }.disabled(explorer.busy)
                            }
                        }
                        Divider()
                        LabeledContent("Raw maximum / design",value:number(p.rawMaxMAh," mAh",0)+" / "+number(p.designMAh," mAh",0))
                        LabeledContent("Raw capacity ratio",value:number(p.capacityRatio," %"))
                        Text("The ratio can exceed 100%. macOS reports battery health separately.").font(.caption).foregroundStyle(.secondary)
                        Divider()
                        LabeledContent("Banks · mV",value:[p.bank1,p.bank2,p.bank3].map { number($0,"",0) }.joined(separator:" / "))
                        LabeledContent("Spread · current / session peak",value:number(p.bankSpread," mV",0)+" / "+number(s.maxSpread," mV",0))
                        Text("Bank readings require a validated pack sum. A single spread reading cannot establish battery health.").font(.caption).foregroundStyle(.secondary)
                    }.labeledContentStyle(DataRow())
                } else { Text("Waiting for battery data") }
                Spacer(minLength:0)
            } else if explorer.tab == 4 {
                let test = model.test
                VStack(alignment:.leading, spacing:18) {
                    Text("30-second voltage test").font(.title2.bold())
                    Text("Connect a charger and keep this window visible. The test observes the existing 1-second stream without adding a workload.")
                    ProgressView(value:min(30,test.span),total:30)
                    LabeledContent(test.message, value:String(test.count)+" samples")
                    LabeledContent("Minimum / maximum", value:number(test.low," V",3)+" / "+number(test.high," V",3))
                    LabeledContent("Observed range", value:number((test.high-test.low)*1000," mV"))
                    Text("A short snapshot cannot rule out interruptions, measure electrical ripple or certify a charger.").foregroundStyle(.secondary)
                    if test.active {
                        Button("Cancel test") { model.test.stop("Cancelled") }
                    } else {
                        Button("Start test") { model.test.start() }
                            .disabled(model.power?.live != true || model.power?.plugged != true)
                    }
                }.labeledContentStyle(DataRow())
                Spacer()
            } else if explorer.tab == 3 {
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
                Picker("Live channel", selection:$explorer.channelIndex) {
                    ForEach(Channel.all.indices,id: \.self) { index in
                        Text(Channel.all[index].name).tag(index)
                    }
                }
                ChannelChart(points:model.history,channel:Channel.all[explorer.channelIndex])
                Divider()
                HStack {
                    Button("USB-PD snapshot") { explorer.probe(false) }.disabled(explorer.busy)
                    Button("Full scan") { explorer.probe(true) }.disabled(explorer.busy)
                    if explorer.busy { ProgressView().controlSize(.small) }
                    TextField("Filter snapshot",text:$explorer.query)
                }
                Text(explorer.query == "Reason raw" ? "Raw macOS flags may be stale. They cannot identify a charging restriction on their own." : "On-demand snapshot only. Raw channels may overlap or have unknown units.").foregroundStyle(.secondary)
                ScrollView([.horizontal,.vertical]) {
                    Text(explorer.busy ? "Reading…" : explorer.filtered.isEmpty && !explorer.output.isEmpty ? "No matching fields reported." : explorer.filtered)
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
                    Trend(points:model.history,tint:.chart)
                    Group {
                        if explorer.tab == 0 {
                            LabeledContent("System · average / peak",value:number(s.seconds>0 ? s.systemWh*3600/s.seconds : .nan," W")+" / "+number(s.peak," W"))
                            LabeledContent("System energy",value:number(s.systemWh," Wh",3))
                            LabeledContent("DC input energy",value:number(s.inputWh," Wh",3))
                            LabeledContent("Battery · in / out",value:number(s.charged," Wh",3)+" / "+number(s.discharged," Wh",3))
                            LabeledContent("Observed disconnects",value:String(s.disconnects))
                            LabeledContent("Thermal pressure",value:["Nominal","Fair","Serious","Critical"][min(3,max(0,ProcessInfo.processInfo.thermalState.rawValue))])
                        } else {
                            if p.plugged {
                                if p.matchedProfile {
                                    LabeledContent("Selected profile",value:number(p.nominalVoltage," V",2)+" × "+number(p.limit/p.nominalVoltage," A",2))
                                    LabeledContent("Limit / utilization",value:number(p.limit," W")+" / "+number(p.input/p.limit*100," %"))
                                } else {
                                    Text("Profile unavailable or inconsistent with live voltage").foregroundStyle(.secondary)
                                }
                                LabeledContent("Observed profile changes",value:String(s.profileChanges))
                                LabeledContent("Min / mean / max",value:[s.low,s.mean,s.high].map { number($0," V",3) }.joined(separator:" / "))
                                LabeledContent("Voltage SD · " + String(s.samples) + " samples",value:number(s.deviation*1000," mV"))
                                LabeledContent("Largest drop at ≥0.1 A rise",value:number(s.drop*1000," mV"))
                                LabeledContent("Input − system − battery",value:number(p.input-p.load-p.battery," W",2))
                            }
                            else { Text("Connect an adapter to view live input and profile data.").foregroundStyle(.secondary) }
                            LabeledContent("Observed disconnects",value:String(s.disconnects))
                            Text("Sampled variation cannot measure ripple. Power residual includes timing differences.").font(.caption)
                        }
                    }.labeledContentStyle(DataRow())
                } else { Text("Waiting for valid AppleSMC readings") }
                Spacer()
                HStack {
                    Text(number(s.seconds," s",0)+" covered · estimates in memory").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset session") { explorer.confirmReset = true }
                        .confirmationDialog("Reset session?",isPresented:$explorer.confirmReset) {
                            Button("Reset",role:.destructive) { model.stats = SessionStats(); model.apps.reset(); model.refresh() }
                        } message: {
                            Text("Energy totals, app energy, voltage statistics and battery curves will be cleared. This cannot be undone.")
                        }
                }
            }
        }.monospacedDigit().padding(24).frame(width:580,height:550)
    }
}
