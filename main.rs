mod hardware;
// Single-threaded. The Objective-C bridge fills one element per entry, in this order.
use std::{env, process, thread, time::{Duration, Instant, SystemTime, UNIX_EPOCH}};

const KEYS: [&str; 19] = [
    "input mV", "input mA", "input mW", "battery mW", "load mW", "input count",
    "loss raw", "error count", "pack mV", "pack mA", "update", "external",
    "charging", "percent", "cycles", "pack centi-C", "design mAh", "raw max mAh",
    "lifetime update",
];
type Frame = [i64; KEYS.len()];
const NA: i64 = i64::MIN;
const COUNTER: usize = 5;

extern "C" {
    fn sample(out: *mut i64, len: usize) -> i32;
    fn discover();
    fn close_sensor();
    fn cpu_seconds() -> f64;
}

fn read() -> Option<Frame> {
    let mut x = [NA; KEYS.len()];
    (unsafe { sample(x.as_mut_ptr(), x.len()) } == 1).then_some(x)
}

fn show(x: Frame) {
    for (key, value) in KEYS.iter().zip(x) {
        if value == NA {
            println!("{key}: unavailable");
        } else {
            println!("{key}: {value}");
        }
    }
    if let Ok(now) = SystemTime::now().duration_since(UNIX_EPOCH) {
        if x[10] > 0 && x[10] as u64 <= now.as_secs() {
            println!("Battery update age {} s", now.as_secs() - x[10] as u64);
        }
    }
    if x[0] > 0 && x[1] >= 0 && x[2] >= 0 && x[11] == 1 {
        let watts = x[0] as f64 * x[1] as f64 / 1e6;
        println!("V×I {watts:.3} W, reported {:.3} W", x[2] as f64 / 1e3);
        if x[3] != NA && x[4] != NA {
            let residual = x[2] as i128 - x[3] as i128 - x[4] as i128;
            println!("Input minus battery and load {residual} mW");
        }
    }
}

#[derive(Default)]
struct Changes {
    last: Option<f64>,
    gaps: Vec<f64>,
    count: usize,
}

impl Changes {
    fn observe(&mut self, before: i64, after: i64, time: f64) {
        if before == NA || after == NA {
            self.last = None;
        } else if before != after {
            self.count += 1;
            if let Some(old) = self.last.replace(time) {
                self.gaps.push(time - old);
            }
        }
    }

    fn report(&mut self, key: &str) {
        let n = self.gaps.len();
        if n > 0 {
            self.gaps.sort_by(f64::total_cmp);
            let median = (self.gaps[n / 2] + self.gaps[(n - 1) / 2]) / 2.0;
            println!("{key}: {n} complete change intervals, median {median:.3} s");
        } else if self.count > 0 || key == KEYS[COUNTER] {
            println!("{key}: {} changes, insufficient intervals", self.count);
        }
    }
}

fn benchmark(ms: u64, secs: u64) {
    let period = Duration::from_millis(ms);
    let limit = Duration::from_secs(secs);
    let mut next = period;
    let mut changes: [Changes; KEYS.len()] = std::array::from_fn(|_| Changes::default());
    let (mut reads, mut failed, mut skipped, mut ticks) = (0, 0, 0, 0i128);
    let mut costs = Vec::new();
    let mut prev = read().unwrap_or([NA; KEYS.len()]);
    let start = Instant::now();
    let cpu_start = unsafe { cpu_seconds() };
    while next <= limit {
        thread::sleep(next.saturating_sub(start.elapsed()));
        let t = Instant::now();
        let current = read();
        costs.push(t.elapsed().as_micros());
        let now = start.elapsed().as_secs_f64();
        let x = current.unwrap_or([NA; KEYS.len()]);
        if current.is_some() { reads += 1; } else { failed += 1; }
        for (j, stat) in changes.iter_mut().enumerate() {
            stat.observe(prev[j], x[j], now);
        }
        if prev[COUNTER] >= 0 && x[COUNTER] > prev[COUNTER] {
            ticks += i128::from(x[COUNTER] - prev[COUNTER]);
        }
        prev = x;
        next += period;
        // Skip missed deadlines instead of issuing a burst of catch-up requests.
        while next <= start.elapsed() && next <= limit {
            next += period;
            skipped += 1;
        }
    }
    let pct = 100.0 * (unsafe { cpu_seconds() } - cpu_start) / start.elapsed().as_secs_f64();
    costs.sort_unstable();
    let p95 = costs[costs.len() * 95 / 100];
    println!("{ms} ms, reads {reads}, failed {failed}, missed {skipped}, CPU {pct:.3}% of one core, p95 read {p95} us, counter advance {ticks}");
    for (key, stat) in KEYS.iter().zip(&mut changes) {
        stat.report(key);
    }
}

fn main() {
    let args: Vec<_> = env::args().skip(1).collect();
    if matches!(args.first().map(String::as_str), Some("--hardware" | "--discover")) {
        let rounds = args.get(1).map_or(3, |v| v.parse().unwrap_or(0));
        let ms = args.get(2).map_or(1000, |v| v.parse().unwrap_or(0));
        if args.len() > 3 || !(1..=120).contains(&rounds) || !(100..=5000).contains(&ms) {
            eprintln!("usage: macwatt --hardware|--discover [rounds 1..120] [pause ms 100..5000]");
            process::exit(2);
        }
        if let Some(frame) = read() {
            unsafe { discover() };
            show(frame);
            unsafe { close_sensor() };
        }
        if !hardware::scan(args[0] == "--discover", rounds, ms) {
            eprintln!("No advanced sensor data available in this execution context");
            process::exit(1);
        }
        return;
    }
    let ms = args.first().map_or(1000, |s| s.parse::<u64>().unwrap_or(0));
    let secs = args.get(1).map_or(0, |s| s.parse::<u64>().unwrap_or(u64::MAX));
    if ![1000, 500, 100, 50, 10].contains(&ms) || secs > 600 || args.len() > 2 {
        eprintln!("usage: macwatt [1000|500|100|50|10] [seconds 0..600]");
        process::exit(2);
    }
    let Some(frame) = read() else {
        eprintln!("AppleSmartBattery.PowerTelemetryData unavailable");
        process::exit(1);
    };
    unsafe { discover() };
    show(frame);
    if secs > 0 { benchmark(ms, secs); }
    unsafe { close_sensor() };
}

#[test]
fn gaps_require_two_changes_and_never_span_missing_values() {
    let mut c = Changes::default();
    for (i, (a, b)) in [(1, 2), (2, 2), (2, 3), (3, NA), (NA, 7), (7, 8)].into_iter().enumerate() {
        c.observe(a, b, i as f64);
    }
    assert_eq!(c.gaps, [2.0]);
    assert_eq!(c.count, 3);
}
