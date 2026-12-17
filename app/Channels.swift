import SwiftUI

extension Color {
    // System mint is too faint on a light window.
    static let chart = Color(nsColor:NSColor(name:nil) {
        $0.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? .systemMint : NSColor(srgbRed:0,green:0.5,blue:0.47,alpha:1)
    })
}

struct LivePoint {
    let time: Date
    let frame: Power
    var watts: Double { frame.watts }
}

struct Channel {
    let name: String
    let unit: String
    let value: (Power) -> Double

    init(_ name: String, _ unit: String, _ value: @escaping (Power) -> Double) {
        self.name = name
        self.unit = unit
        self.value = value
    }

    static let battery = Channel("B0AP · Battery", "W", { $0.battery })
    static let all = [
        battery,
        Channel("PSTR · System load", "W", { $0.load }),
        Channel("PDTR · DC input", "W", { $0.plugged ? $0.input : .nan }),
        Channel("VD0R · Input voltage", "V", { $0.plugged ? $0.voltage : .nan }),
        Channel("ID0R · Input current", "A", { $0.plugged ? $0.current : .nan }),
        Channel("B0AV · Pack voltage", "V", { $0.packVoltage }),
        Channel("B0AC · Pack current", "A", { $0.packCurrent }),
        Channel("TB0T · Battery temperature", "°C", { $0.temperature }),
        Channel("BC1V · Bank 1", "mV", { $0.bank1 }),
        Channel("BC2V · Bank 2", "mV", { $0.bank2 }),
        Channel("BC3V · Bank 3", "mV", { $0.bank3 }),
        Channel("Calculated · Bank spread", "mV", { $0.bankSpread })
    ]
}

// Time between observed changes. A missing value starts a new sequence.
struct ChangeStats {
    var low = Double.infinity, high = -Double.infinity
    var changes = 0, intervals = 0, total = 0.0
    var mean: Double { intervals > 0 ? total / Double(intervals) : .nan }
    init(_ points: [LivePoint], _ channel: Channel) {
        var previous: Double?
        var lastChange: Date?
        for point in points {
            let v = channel.value(point.frame)
            guard v.isFinite else { previous = nil; lastChange = nil; continue }
            low = min(low,v)
            high = max(high,v)
            if let old = previous, old != v {
                changes += 1
                if let t = lastChange {
                    total += point.time.timeIntervalSince(t)
                    intervals += 1
                }
                lastChange = point.time
            }
            previous = v
        }
    }
}

struct ChannelChart: View {
    let points: [LivePoint]
    let channel: Channel
    var compact = false

    var body: some View {
        let stats = ChangeStats(points,channel)
        let current = points.last.map { channel.value($0.frame) } ?? .nan
        let unit = " " + channel.unit
        VStack(spacing:6) {
            HStack {
                Text(compact ? "Battery power · 60 s" : "AppleSMC · last 60 s")
                Spacer()
                Text(number(current, unit, 3)).bold()
            }
            Canvas { ctx, size in
                guard let end = points.last?.time, stats.low.isFinite else { return }
                let lo = compact ? min(0,stats.low) : stats.low
                let hi = compact ? max(0,stats.high) : stats.high
                func y(_ v: Double) -> CGFloat {
                    hi > lo ? 2 + (size.height-4)*(hi-v)/(hi-lo) : size.height/2
                }
                if lo < 0 && hi > 0 {
                    var zero = Path()
                    zero.move(to: CGPoint(x:0,y:y(0)))
                    zero.addLine(to: CGPoint(x:size.width,y:y(0)))
                    ctx.stroke(zero,with:.color(.secondary),style:StrokeStyle(lineWidth:1,dash:[4,4]))
                }
                var path = Path(), connected = false
                for point in points {
                    let v = channel.value(point.frame)
                    guard v.isFinite else { connected = false; continue }
                    let x = (size.width-4)*(1-end.timeIntervalSince(point.time)/60)+2
                    let p = CGPoint(x:x,y:y(v))
                    if connected { path.addLine(to:p) } else { path.move(to:p) }
                    connected = true
                    ctx.fill(Path(ellipseIn:CGRect(x:x-1.5,y:y(v)-1.5,width:3,height:3)),with:.color(.chart))
                }
                ctx.stroke(path,with:.color(.chart),lineWidth:1.6)
            }.frame(height:compact ? 30 : 58)
                .accessibilityElement()
                .accessibilityLabel(channel.name + ", last 60 seconds")
                .accessibilityValue(number(current,unit,3))
            if !compact {
                HStack {
                    Text("Min " + number(stats.low,unit,3))
                    Text("Max " + number(stats.high,unit,3))
                    Spacer()
                    Text("Changes " + String(stats.changes))
                    Text("Mean gap " + number(stats.mean," s",2))
                }
                Text("Observed changes depend on polling and load. A dash means insufficient data.")
                    .foregroundStyle(.secondary)
            }
        }.font(.caption).monospacedDigit()
    }
}
