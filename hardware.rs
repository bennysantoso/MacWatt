//! Direct, single-threaded telemetry session. No subprocesses or sample files.
use std::{collections::BTreeMap, ffi::{c_char, c_void, CStr}, time::Instant};

type Callback = extern "C" fn(*mut c_void, *const c_char, *const c_char, *const c_char, f64);
extern "C" {
    fn hardware_scan(rounds: u32, ms: u32, send: Callback, ctx: *mut c_void);
    fn geteuid() -> u32;
}

#[derive(Default)]
struct Series {
    last: Option<f64>,
    valid: usize,
    nonzero: usize,
    changes: usize,
    rejected: usize,
    total: f64,
}

impl Series {
    fn add(&mut self, reading: Option<f64>) {
        if let Some(v) = reading {
            self.valid += 1;
            self.total += v;
            self.nonzero += usize::from(v != 0.0);
            self.changes += usize::from(self.last.is_some_and(|old| old != v));
        } else {
            self.rejected += 1;
        }
        self.last = reading;
    }
}

// Preserve unknown units. Never turn a missing or stalled counter into measured watts.
fn normalize<'a>(group: &str, name: &str, unit: &'a str, raw: f64) -> (&'a str, Option<f64>) {
    let finite = raw.is_finite().then_some(raw);
    match group {
        "Energy Model" => {
            let scale = match unit {
                "J" => 1.0, "mJ" => 1e-3, "uJ" | "µJ" | "μJ" => 1e-6,
                "nJ" => 1e-9, _ => return ("unknown energy scale", None),
            };
            ("W", finite.filter(|v| *v >= 0.0).map(|v| v * scale))
        }
        "HID-T" => ("°C?", finite.filter(|v| (-40.0..=150.0).contains(v))),
        "SMC" if unit=="flt" && ["Tp","Te","Tg"].iter().any(|p|name.starts_with(p)) =>
            ("°C?", finite.filter(|v| (1.0..=130.0).contains(v))),
        "SMC" => match (name,unit) {
            ("B0AV" | "BC1V" | "BC2V" | "BC3V","ui16") => ("mV",finite.filter(|v| *v > 0.0 && *v < 30000.0)),
            ("B0AC","si16") => ("mA",finite),
            ("B0AP","si32") => ("mW",finite),
            ("B0AT","ui16") => ("°C?",finite.map(|v| v/10.0-273.15).filter(|v| (-40.0..=100.0).contains(v))),
            ("B0CT","ui16") => ("cycles",finite),
            ("B0DC" | "B0FC" | "B0RM","ui16") => ("mAh?",finite),
            ("VD0R","flt") => ("V?",finite.filter(|v| (0.0..=50.0).contains(v))),
            ("ID0R","flt") => ("A?",finite.filter(|v| v.abs() <= 10.0)),
            ("PDTR" | "PSTR","flt") => ("W?",finite.filter(|v| (0.0..=300.0).contains(v))),
            ("TB0T","flt") => ("°C?",finite.filter(|v| (-40.0..=100.0).contains(v))),
            _ => (unit,finite),
        },
        _ => (unit,finite),
    }
}

#[derive(Default)]
struct Session {
    groups: BTreeMap<String,BTreeMap<(String,String),Series>>,
    current: BTreeMap<String,f64>,
    checks: BTreeMap<&'static str,(usize,f64)>,
}

impl Session {
    fn check(&mut self, title: &'static str, keys: [&str;3], factor: f64) {
        let [Some(a),Some(b),Some(c)] = keys.map(|k| self.current.get(k)) else {return};
        let error=(a*b*factor-c).abs();
        let record=self.checks.entry(title).or_default();
        record.0+=1;
        record.1=record.1.max(error);
    }

    fn finish_round(&mut self) {
        // The two CPU groups and one GPU group are hypotheses, not core IDs.
        for (prefix, title) in [("Tp","Tp group"),("Te","Te group"),("Tg","Tg group")] {
            let mut values=self.current.iter().filter(|(key,_)| key.starts_with(prefix)).map(|(_,v)|*v);
            if let Some(first)=values.next() {
                let (sum,n)=values.fold((first,1),|(sum,n),v|(sum+v,n+1));
                self.groups.entry("Temperature estimates".into()).or_default()
                    .entry((title.into(),"°C?".into())).or_default().add(Some(sum/n as f64));
            }
        }
        self.check("B0AV × B0AC vs B0AP (mW)",["B0AV","B0AC","B0AP"],0.001);
        if self.current.get("PDTR").is_some_and(|v| *v>0.0) {
            self.check("VD0R × ID0R vs PDTR (candidate W)",["VD0R","ID0R","PDTR"],1.0);
        }
        let [Some(x),Some(y),Some(z),Some(v)] =
            ["BC1V","BC2V","BC3V","B0AV"].map(|k| self.current.get(k)) else {
                self.current.clear();
                return;
            };
        let record=self.checks.entry("BC1V + BC2V + BC3V vs B0AV (mV)").or_default();
        record.0+=1;
        record.1=record.1.max((x+y+z-v).abs());
        self.current.clear();
    }

    fn display(&self, detail: bool, rounds: usize) {
        for (group, rows) in &self.groups {
            let count=|f:fn(&Series)->bool| rows.values().filter(|x| f(x)).count();
            println!("{group}: {} observed, {} numeric at least once, {} nonzero, {} changing, {} incomplete",
                rows.len(),count(|x|x.valid>0),count(|x|x.nonzero>0),count(|x|x.changes>0),
                rows.values().filter(|s|s.valid!=rounds).count());
            for ((name,unit),s) in rows {
                let important=match group.as_str() {
                    "Temperature estimates" => true,
                    "SMC" => matches!(name.as_str(),"B0AV"|"B0AC"|"B0AP"|"B0AT"|"B0CT"|"TB0T"|"PDTR"|"PSTR"|"VD0R"|"ID0R"|"BC1V"|"BC2V"|"BC3V"),
                    "Energy Model" => name.ends_with("CPU Energy") || name.ends_with("GPU Energy") ||
                        name.ends_with(" DRAM") || name.ends_with(" ANE"),
                    _ => false,
                };
                if !detail && !important {continue}
                let text=match s.last {
                    None => "missing/rejected".into(),
                    Some(_) if group=="Energy Model" && s.nonzero==0 => "no positive delta".into(),
                    Some(v) if important => format!("{v:.5} {unit} (mean {:.5})",s.total/s.valid as f64),
                    Some(v) => format!("{v:.6} {unit}"),
                };
                println!("  {name}: {text}  [numeric {}/{rounds}, changes {}, rejected {}]",s.valid,s.changes,s.rejected);
            }
        }
        for (name,(n,max)) in &self.checks {
            println!("{name}: {n} checks, max absolute difference {max:.5}");
        }
    }
}

extern "C" fn record(ctx:*mut c_void, group:*const c_char, name:*const c_char, unit:*const c_char, raw:f64) {
    if ctx.is_null() || group.is_null() || name.is_null() || unit.is_null() {return}
    // All strings are borrowed for this synchronous call only.
    let state=unsafe { &mut *ctx.cast::<Session>() };
    let string=|p| unsafe { CStr::from_ptr(p) }.to_string_lossy().trim().to_owned();
    let (group,name,unit)=(string(group),string(name),string(unit));
    if group=="end" { state.finish_round(); return }
    if name.chars().any(char::is_control) {return}
    let (label,v)=normalize(&group,&name,&unit,raw);
    if group=="SMC" && label!=unit {
        if let Some(x)=v {state.current.insert(name.clone(),x);}
    }
    state.groups.entry(group).or_default().entry((name,label.into())).or_default().add(v);
}

pub fn scan(detail:bool,rounds:u32,ms:u32) -> bool {
    if unsafe { geteuid() }==0 {eprintln!("Run without sudo.");return false}
    let mut state=Session::default();
    let start=Instant::now();
    let cpu=unsafe { super::cpu_seconds() };
    unsafe { hardware_scan(rounds,ms,record,(&mut state as *mut Session).cast()); }
    let elapsed=start.elapsed().as_secs_f64();
    let used=unsafe { super::cpu_seconds() }-cpu;
    state.display(detail,rounds as usize);
    println!("{rounds} rounds in {elapsed:.3}s, process CPU {:.3}% of one core (includes discovery)",used*100.0/elapsed);
    state.groups.values().any(|rows|rows.values().any(|s|s.valid>0))
}

#[test]
fn units_and_sentinels() {
    assert_eq!(normalize("Energy Model","GPU","nJ",125e6).1,Some(0.125));
    assert_eq!(normalize("Energy Model","CPU","mJ",2000.).1,Some(2.));
    assert_eq!(normalize("Energy Model","CPU","?",1.).1,None);
    assert_eq!(normalize("Energy Model","CPU","J",-1.).1,None);
    assert_eq!(normalize("SMC","B0AC","si16",-200.).1,Some(-200.));
    assert_eq!(normalize("HID-T","x","",f64::NAN).1,None);
    assert_eq!(normalize("SMC","Tp00","flt",31.).0,"°C?");
    assert_eq!(normalize("SMC","TXYZ","flt",31.).0,"flt");
    assert_eq!(normalize("SMC","Tg04","flt",0.).1,None);
}
#[test]
fn missing_does_not_count_as_change() {
    let mut s=Series::default();
    for v in [Some(0.),None,Some(1.),Some(2.)] {s.add(v);}
    assert_eq!((s.valid,s.nonzero,s.changes,s.rejected),(3,2,1,1));
}

#[test]
fn hardware_checks_use_only_same_round() {
    let mut state=Session::default();
    state.current.insert("VD0R".into(),20.0);
    state.finish_round();
    state.current.insert("ID0R".into(),1.0);
    state.current.insert("PDTR".into(),20.0);
    state.finish_round();
    assert!(state.checks.is_empty());
    for (k,v) in [("B0AV",12000.),("B0AC",-250.),("B0AP",-3000.)] {
        state.current.insert(k.into(),v);
    }
    state.finish_round();
    assert_eq!(state.checks.values().next(),Some(&(1,0.0)));
}

#[cfg(macwatt_app)]
pub(super) fn detail() -> super::Detail {
    let mut state = Session::default();
    unsafe { hardware_scan(2, 500, record, (&mut state as *mut Session).cast()); }
    let get = |group: &str, suffix: &str, unit: &str| {
        state.groups.get(group).and_then(|rows| {
            rows.iter().find(|((key, u), _)| key.ends_with(suffix) && u == unit)
                .and_then(|(_, s)| {
                    if unit == "W" {
                        (s.valid == 2 && s.nonzero > 0).then(|| s.total / s.valid as f64)
                    } else { s.last }
                })
        }).unwrap_or(f64::NAN)
    };
    let count = |group: &str| state.groups.get(group).map(|rows|
        rows.values().filter(|s| s.valid > 0).count() as f64).unwrap_or(0.);
    let [a,b,c,pack] = ["BC1V","BC2V","BC3V","B0AV"].map(|k| get("SMC",k,"mV"));
    let spread = if (a+b+c-pack).abs() <= 25. {
        a.max(b).max(c) - a.min(b).min(c)
    } else { f64::NAN };
    super::Detail {
        tp: get("Temperature estimates","Tp group","°C?"),
        te: get("Temperature estimates","Te group","°C?"),
        tg: get("Temperature estimates","Tg group","°C?"),
        gpu: get("Energy Model"," GPU Energy","W"),
        cpu: get("Energy Model"," CPU Energy","W"),
        spread, smc: count("SMC"),
        hid: count("HID-T")+count("HID-V")+count("HID-I"),
        energy: count("Energy Model"),
    }
}
