import SwiftUI
import IOKit

// Per-app CPU energy and GPU time, read as a normal user.
// Both sources are cumulative counters, so usage is the difference between two scans.
struct AppID: Hashable {
    let key: String, name: String

    // Group by the outermost bundle so helpers stay with their app.
    init(path: String, fallback: String) {
        let parts = path.split(separator: "/")
        if let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) {
            key = "/" + parts[...i].joined(separator: "/")
            name = String(parts[i].dropLast(4))
        } else {
            name = fallback.isEmpty ? parts.last.map(String.init) ?? "Unknown" : fallback
            key = path.isEmpty ? name : path
        }
    }
}

struct AppScan {
    struct ProcessKey: Hashable { let pid: pid_t, born: UInt64 }
    struct Counter { let app: AppID, value: UInt64 }
    var time = 0.0                          // Seconds, excluding sleep
    var mark: UInt64 = 0                    // Same clock as ProcessKey.born
    var cpu = [ProcessKey: Counter]()       // Nanojoules
    var gpu: [UInt64: Counter]?             // Nanoseconds by registry entry. Nil when unavailable
    var unreadable = 0

    // Undocumented, so optional. Maps a helper to the app that macOS holds responsible.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func app(_ pid: pid_t) -> AppID {
        var owner = responsible?(pid) ?? pid
        if owner <= 0 { owner = pid }
        var text = [CChar](repeating: 0, count: 4096)
        let path = proc_pidpath(owner, &text, UInt32(text.count)) > 0 ? String(cString: text) : ""
        let name = proc_name(owner, &text, UInt32(text.count)) > 0 ? String(cString: text) : ""
        return AppID(path: path, fallback: name)
    }

    static func read() -> AppScan {
        var scan = AppScan()
        scan.time = ProcessInfo.processInfo.systemUptime
        scan.mark = mach_absolute_time()
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            var info = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard result == 0 else {
                if errno == EPERM { scan.unreadable += 1 }
                continue
            }
            scan.cpu[ProcessKey(pid: pid, born: info.ri_proc_start_abstime)] = Counter(app: app(pid), value: info.ri_energy_nj)
        }
        scan.gpu = readGPU()
        return scan
    }

    private static func readGPU() -> [UInt64: Counter]? {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &services) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(services) }
        var counters = [UInt64: Counter]()
        while case let service = IOIteratorNext(services), service != 0 {
            defer { IOObjectRelease(service) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(client, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                var id: UInt64 = 0
                // The creator reads "pid 123, name".
                guard let usage = property("AppUsage") as? [[String: Any]],
                      let creator = property("IOUserClientCreator") as? String,
                      let pid = pid_t(creator.dropFirst(4).prefix { $0.isNumber }),
                      IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS else { continue }
                let total = usage.reduce(UInt64(0)) { $0 &+ (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
                counters[id] = Counter(app: app(pid), value: total)
            }
        }
        return counters.isEmpty ? nil : counters
    }
}

struct AppRow: Identifiable {
    let app: AppID
    var watts = Double.nan, gpu = Double.nan, joules = Double.nan
    var id: String { app.key }
}

enum AppSort: String, CaseIterable {
    case cpu = "CPU", gpu = "GPU", session = "Session"
    func value(_ row: AppRow) -> Double {
        let x = self == .cpu ? row.watts : self == .gpu ? row.gpu : row.joules
        return x.isFinite ? x : -1
    }
}

// Pure arithmetic on scans, so it can be checked without real processes.
struct AppLedger {
    private(set) var rows = [AppRow]()
    private(set) var watts = Double.nan, window = Double.nan, seconds = 0.0
    private(set) var unreadable = 0
    private var joules = [AppID: Double]()
    private var last: AppScan?

    // The next scan becomes a new baseline. Session energy is kept.
    mutating func breakContinuity() { last = nil; rows = []; watts = .nan; window = .nan }

    mutating func add(_ scan: AppScan) {
        defer { last = scan }
        unreadable = scan.unreadable
        guard let last, scan.time > last.time else { return }
        let dt = scan.time - last.time
        var used = [AppID: Double](), busy = [AppID: Double]()
        for (key, now) in scan.cpu {
            // A process born after the last scan spent all its energy in this window.
            guard let before = last.cpu[key]?.value ?? (key.born >= last.mark ? 0 : nil) else { continue }
            used[now.app, default: 0] += now.value >= before ? Double(now.value - before) / 1e9 : 0
        }
        if let gpu = scan.gpu, let old = last.gpu {
            for (id, now) in gpu {
                let before = old[id]?.value ?? 0
                busy[now.app, default: 0] += now.value >= before ? Double(now.value - before) / 1e9 : 0
            }
        }
        for (app, value) in used { joules[app, default: 0] += value }
        seconds += dt
        window = dt
        watts = used.values.reduce(0, +) / dt
        let measuredGPU = scan.gpu != nil && last.gpu != nil
        rows = Set(used.keys).union(busy.keys).union(joules.keys).map { app in
            AppRow(app: app, watts: used[app].map { $0 / dt } ?? .nan,
                   gpu: measuredGPU ? (busy[app] ?? 0) / dt * 100 : .nan,
                   joules: joules[app] ?? .nan)
        }
    }

    func top(_ sort: AppSort, _ count: Int = 10) -> [AppRow] {
        Array(rows.sorted {
            let a = sort.value($0), b = sort.value($1)
            return a == b ? $0.id < $1.id : a > b
        }.prefix(count))
    }

    static func check() -> Bool {
        let chrome = AppID(path: "/Applications/Chrome.app/Contents/MacOS/Chrome", fallback: "Chrome")
        let helper = AppID(path: "/Applications/Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", fallback: "Helper")
        let tool = AppID(path: "/opt/tool/2.1", fallback: "tool"), server = AppID(path: "/System/WindowServer", fallback: "")
        guard chrome == helper, chrome.name == "Chrome", tool.name == "tool", server.name == "WindowServer" else { return false }
        func scan(_ time: Double, _ cpu: [(pid_t, UInt64, AppID, Double)], gpu: [UInt64: (AppID, Double)]? = nil) -> AppScan {
            var s = AppScan()
            s.time = time; s.mark = UInt64(time * 100)
            for (pid, born, app, joules) in cpu {
                s.cpu[.init(pid: pid, born: born)] = .init(app: app, value: UInt64(joules * 1e9))
            }
            s.gpu = gpu?.mapValues { .init(app: $0.0, value: UInt64($0.1 * 1e9)) }
            return s
        }
        func row(_ ledger: AppLedger, _ app: AppID) -> AppRow? { ledger.rows.first { $0.app == app } }

        var a = AppLedger()
        a.add(scan(10, [(1,1,chrome,100),(2,1,helper,50),(3,1,tool,9)], gpu: [7:(server,1)]))
        guard a.rows.isEmpty, a.seconds == 0 else { return false }
        // Helpers are summed. PID 3 is reused, 4 is new, and 5 is old but was unreadable before.
        a.add(scan(15, [(1,1,chrome,105),(2,1,helper,55),(3,1200,tool,2),(4,1300,tool,3),(5,2,tool,500)], gpu: [7:(server,2),8:(chrome,2.5)]))
        guard let c = row(a,chrome), let t = row(a,tool), let w = row(a,server),
              c.watts == 2, c.gpu == 50, c.joules == 10, t.watts == 1, t.gpu == 0,
              w.watts.isNaN, w.joules.isNaN, w.gpu == 20, a.watts == 3,
              a.top(.cpu).map(\.app) == [chrome,tool,server], a.top(.gpu,2).map(\.app) == [chrome,server] else { return false }
        // Time away is not counted, and an app that has quit keeps its session energy.
        a.breakContinuity()
        a.add(scan(500, [(1,1,chrome,900)]))
        guard a.rows.isEmpty, a.seconds == 5 else { return false }
        a.add(scan(505, [(1,1,chrome,890)]))
        guard let back = row(a,chrome), let gone = row(a,tool), back.watts == 0, back.gpu.isNaN,
              back.joules == 10, gone.watts.isNaN, gone.joules == 5, a.seconds == 10 else { return false }
        return true
    }
}

@MainActor
final class AppMonitor: ObservableObject {
    @Published private(set) var ledger = AppLedger()
    private let worker = DispatchQueue(label: "MacWatt.apps", qos: .utility, autoreleaseFrequency: .workItem)
    private var timer: DispatchSourceTimer?
    private var generation = 0
    var active = false {
        didSet {
            guard oldValue != active else { return }
            generation += 1
            ledger.breakContinuity()
            timer?.cancel()
            timer = nil
            guard active else { return }
            let next = DispatchSource.makeTimerSource(queue: .main)
            next.schedule(deadline: .now(), repeating: .seconds(5), leeway: .milliseconds(200))
            next.setEventHandler { [weak self] in self?.refresh() }
            timer = next
            next.resume()
        }
    }

    // A scan already in flight is dropped.
    func reset() {
        generation += 1
        ledger = AppLedger()
    }

    private func refresh() {
        let epoch = generation
        worker.async {
            let scan = AppScan.read()
            DispatchQueue.main.async {
                guard self.active, epoch == self.generation else { return }
                self.ledger.add(scan)
            }
        }
    }
}

struct AppsView: View {
    @ObservedObject var apps: AppMonitor
    let load: Double
    @Binding var sort: AppSort

    var body: some View {
        let ledger = apps.ledger
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Apps").font(.headline)
                Text(ledger.window.isFinite ? "last " + number(ledger.window, " s", 0) : "").foregroundStyle(.secondary)
                // The mode slows the CPU, so the same work shows far fewer watts.
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    Label("Low Power Mode", systemImage: "tortoise.fill").foregroundStyle(.orange)
                        .help("macOS is limiting speed. Compare watts only with readings taken in the same mode.")
                }
                Spacer()
                Text("System load " + number(load, " W")).foregroundStyle(.secondary)
            }
            Picker("Sort by", selection: $sort) {
                ForEach(AppSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(width: 300)
            HStack {
                Text("App")
                Spacer()
                ForEach(["CPU power", "GPU time", "Session CPU"], id: \.self) { Text($0).frame(width: 90, alignment: .trailing) }
            }.font(.caption.bold())
            if ledger.rows.isEmpty {
                Text("Measuring. The first values appear after about 5 seconds.").foregroundStyle(.secondary)
            }
            ForEach(ledger.top(sort)) { row in
                HStack {
                    Text(row.app.name).lineLimit(1).truncationMode(.middle).help(row.app.key)
                    Spacer()
                    Text(number(row.watts, " W", 2)).frame(width: 90, alignment: .trailing)
                    Text(number(row.gpu, " %")).frame(width: 90, alignment: .trailing)
                    Text(number(row.joules / 3.6, " mWh")).frame(width: 90, alignment: .trailing)
                }.accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Text("Readable apps: " + number(ledger.watts, " W", 2) + " CPU. System load also includes the display, GPU, memory and "
                 + "\(ledger.unreadable) processes that macOS does not let MacWatt read. GPU time is not power. "
                 + "An app includes its helpers and commands it started.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Session covers " + number(ledger.seconds, " s", 0) + " with this tab open. Very short processes can be missed.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
