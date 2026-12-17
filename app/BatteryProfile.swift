import SwiftUI

// Fixed-size session aggregates. All inputs come from the existing live frames.
struct BatteryBand {
    var seconds = 0.0, wattSeconds = 0.0, ampSeconds = 0.0
    var peakTemperature = Double.nan, widestSpread = Double.nan
    var watts: Double { seconds > 0 ? wattSeconds / seconds : .nan }
    var amps: Double { seconds > 0 ? ampSeconds / seconds : .nan }

    mutating func add(_ a: Power, _ b: Power, _ dt: Double) {
        seconds += dt
        wattSeconds += (a.battery + b.battery) * 0.5 * dt
        ampSeconds += (a.packCurrent + b.packCurrent) * 0.5 * dt
        for p in [a,b] {
            if p.temperature.isFinite && (!peakTemperature.isFinite || p.temperature > peakTemperature) {
                peakTemperature = p.temperature
            }
            let spread = p.bankSpread
            if spread.isFinite && (!widestSpread.isFinite || spread > widestSpread) { widestSpread = spread }
        }
    }
}

struct BatteryProfile {
    // 0–4%, 5–9%, ... 95–99%, 100%. A separate full band avoids diluting the last charging band.
    private(set) var charge = Array(repeating: BatteryBand(), count: 21)
    private(set) var discharge = Array(repeating: BatteryBand(), count: 21)

    mutating func add(_ a: Power, _ b: Power, _ dt: Double) {
        guard a.live, b.live, a.external == b.external, dt > 0, dt <= 6,
              (0...90).contains(a.age), (0...90).contains(b.age),
              (0...100).contains(a.percent), (0...100).contains(b.percent),
              abs(a.percent-b.percent) <= 1, a.packCurrent.isFinite, b.packCurrent.isFinite else { return }
        let k = Int(a.percent)/5
        guard k == Int(b.percent)/5 else { return }
        if a.plugged && a.battery > 0.1 && b.battery > 0.1 && a.packCurrent > 0 && b.packCurrent > 0 {
            charge[k].add(a,b,dt)
        } else if !a.plugged && a.battery < -0.1 && b.battery < -0.1 && a.packCurrent < 0 && b.packCurrent < 0 {
            discharge[k].add(a,b,dt)
        }
    }

    static func check() -> Bool {
        var profile = BatteryProfile(), a = Power()
        a.updated = Date().timeIntervalSince1970
        a.external = 1; a.smc = 1; a.percent = 91; a.battery = 10; a.packCurrent = 0.8
        a.temperature = 29; a.bank1 = 4110; a.bank2 = 4111; a.bank3 = 4114
        var b = a
        b.percent = 92; b.battery = 6; b.temperature = 31
        profile.add(a,b,5)
        profile.add(b,b,1)
        profile.add(a,b,90)
        var stale = a
        stale.updated -= 120
        profile.add(stale,b,5)
        var unsupported = a
        unsupported.smc = 0
        profile.add(a,unsupported,1)
        b.percent = 95
        profile.add(a,b,5)
        b.percent = .nan
        profile.add(a,b,1)
        b.percent = 100; b.external = 0; b.battery = -5; b.packCurrent = -0.4
        profile.add(a,b,1)
        profile.add(b,b,5)
        let band = profile.charge[18]
        return band.seconds == 6 && band.wattSeconds == 46 && band.peakTemperature == 31
            && band.widestSpread == 4 && profile.discharge[20].watts == -5
            && profile.charge[20].seconds == 0 && profile.charge[0].watts.isNaN
    }
}

struct BatteryCurve: View {
    let profile: BatteryProfile
    let charging: Bool
    var body: some View {
        let bands = charging ? profile.charge : profile.discharge
        let maximum = bands.reduce(1.0) { $1.seconds > 0 ? max($0,abs($1.watts)) : $0 }
        VStack(alignment:.leading,spacing:12) {
            Text(charging ? "Charging · adapter connected" : "Discharging · battery only").font(.headline)
            Text("Session averages weighted by time. Rows appear after two valid readings in the same charge band.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Level").frame(width:64,alignment:.leading)
                Text("Mean power")
                Spacer()
                ForEach(["Mean A","Peak °C","Max mV","Time"], id: \.self) { Text($0).frame(width:62,alignment:.trailing) }
            }.font(.caption.bold())
            if !bands.contains(where: { $0.seconds > 0 }) {
                Text("No matching intervals in this session.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing:10) {
                    ForEach(bands.indices, id: \.self) { i in
                        let band = bands[i]
                        if band.seconds > 0 {
                            HStack {
                                Text(i == 20 ? "100%" : "\(i*5)–\(i*5+4)%").frame(width:64,alignment:.leading)
                                GeometryReader { g in
                                    Capsule().fill(charging ? Color.chart : Color.blue)
                                        .frame(width:g.size.width*abs(band.watts)/maximum,height:6)
                                        .frame(maxHeight:.infinity)
                                }
                                Text(number(band.watts," W",2)).frame(width:70,alignment:.trailing)
                                Text(number(band.amps,"",3)).frame(width:62,alignment:.trailing)
                                Text(number(band.peakTemperature," °C")).frame(width:62,alignment:.trailing)
                                Text(number(band.widestSpread," mV",0)).frame(width:62,alignment:.trailing)
                                Text(band.seconds < 60 ? number(band.seconds," s",0) : number(band.seconds/60," m")).frame(width:62,alignment:.trailing)
                            }.font(.caption).frame(height:21)
                        }
                    }
                }
            }
            Text("Power depends on load and adapter limits. A decrease alone cannot identify a charging restriction.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// Compare consecutive, complete minutes of uninterrupted positive pack power.
// Split an interval at the minute boundary using linear interpolation.
struct ChargingTrend {
    private var elapsed = 0.0, joules = 0.0
    private(set) var previous = Double.nan, latest = Double.nan
    mutating func add(_ a: Power, _ b: Power, _ dt: Double) {
        guard a.plugged, b.plugged, a.battery > 0.1, b.battery > 0.1,
              a.packCurrent > 0, b.packCurrent > 0, dt > 0, dt <= 6,
              abs(a.voltage-b.voltage) <= 1,
              a.matchedProfile == b.matchedProfile,
              a.limit.isFinite == b.limit.isFinite,
              !b.changedProfile(from:a),
              !(a.limit.isFinite && b.limit.isFinite && abs(a.limit-b.limit) > 0.01)
        else { self = ChargingTrend(); return }
        let step = min(dt,60-elapsed)
        let split = a.battery + (b.battery-a.battery)*step/dt
        joules += (a.battery+split)*step/2
        elapsed += step
        if elapsed >= 60 {
            previous = latest
            latest = joules/60
            elapsed = dt-step
            joules = (split+b.battery)*elapsed/2
        }
    }
    static func check() -> Bool {
        var t = ChargingTrend(), p = Power()
        p.external = 1; p.packCurrent = 1; p.battery = 12
        for _ in 0..<12 { t.add(p,p,5) }
        p.battery = 8
        for _ in 0..<14 { t.add(p,p,4) }
        t.add(p,p,5)
        guard t.previous == 12, t.latest == 8, t.elapsed == 1 else { return false }
        var changed = p
        changed.limit = 60
        t.add(p,changed,1)
        guard t.previous.isNaN, t.latest.isNaN else { return false }
        for _ in 0..<12 { t.add(p,p,5) }
        p.battery = 0
        t.add(p,p,1)
        return t.latest.isNaN && t.previous.isNaN
    }
}
