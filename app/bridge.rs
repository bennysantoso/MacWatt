// C ABI for the SwiftUI client. See Bridge.h for the field order.
#[path = "../hardware.rs"]
mod hardware;
extern "C" {
    fn sample(out: *mut i64, len: usize) -> i32;
    fn close_sensor();
    fn cpu_seconds() -> f64;
    fn smc_live(values: *mut f64, count: usize, on_battery: i32);
    fn external_state() -> i32;
    fn IOPSGetTimeRemainingEstimate() -> f64;
    fn adapter_limit(nominal: *mut f64) -> f64;
}

#[repr(C)]
pub struct Power {
    voltage: f64, current: f64, input: f64, battery: f64, load: f64,
    pack_voltage: f64, pack_current: f64, updated: f64, external: f64,
    charging: f64, percent: f64, cycles: f64, temperature: f64, limit: f64,
    smc: f64, bank1: f64, bank2: f64, bank3: f64, remaining_seconds: f64,
    design_mah: f64, raw_max_mah: f64, nominal_voltage: f64,
}

// Reuse slow metadata only while the power source and live readings are valid.
#[no_mangle]
pub unsafe extern "C" fn mw_live_update(frame: *mut Power) -> i32 {
    let Some(p) = frame.as_mut() else { return 0 };
    if p.smc != 1. || external_state() as f64 != p.external { return 0; }
    let mut live = [f64::NAN; 11];
    smc_live(live.as_mut_ptr(), live.len(), (p.external == 0.) as i32);
    p.smc = 0.;
    p.bank1 = f64::NAN;
    p.bank2 = f64::NAN;
    p.bank3 = f64::NAN;
    let previous_voltage = p.voltage;
    p.apply(live);
    // A voltage step warrants refreshing the adapter menu before using its ceiling.
    if p.external == 1. && (p.voltage-previous_voltage).abs() > 1. { return 0; }
    p.smc as i32
}

#[no_mangle]
pub unsafe extern "C" fn mw_power(out: *mut Power) -> i32 {
    if out.is_null() { return 0; }
    let mut x = [i64::MIN; 19];
    let ok = sample(x.as_mut_ptr(), x.len());
    let mut nominal_voltage = f64::NAN;
    let limit = if ok == 1 && x[11] == 1 { adapter_limit(&mut nominal_voltage) } else { f64::NAN };
    close_sensor();
    if ok != 1 { return 0; }
    let mut frame = Power::from_registry(&x, limit, nominal_voltage);
    let mut live = [f64::NAN; 11];
    smc_live(live.as_mut_ptr(), live.len(), (frame.external == 0.) as i32);
    frame.apply(live);
    out.write(frame);
    1
}

impl Power {
    // Field positions follow sample() in sensors.m.
    unsafe fn from_registry(x: &[i64; 19], limit: f64, nominal_voltage: f64) -> Power {
        let v = |i: usize| if x[i] == i64::MIN { f64::NAN } else { x[i] as f64 };
        Power {
            voltage: v(0)/1000., current: v(1)/1000., input: v(2)/1000.,
            battery: v(3)/1000., load: v(4)/1000., pack_voltage: v(8)/1000.,
            pack_current: v(9)/1000., updated: v(10), external: v(11),
            charging: v(12), percent: v(13), cycles: v(14), temperature: v(15)/100., limit, nominal_voltage,
            design_mah: if x[16] > 0 { v(16) } else { f64::NAN },
            raw_max_mah: if x[17] > 0 { v(17) } else { f64::NAN },
            remaining_seconds: if x[11] == 0 {
                let seconds = IOPSGetTimeRemainingEstimate();
                if seconds.is_finite() && seconds >= 0. { seconds } else { f64::NAN }
            } else { f64::NAN },
            smc: 0., bank1: f64::NAN, bank2: f64::NAN, bank3: f64::NAN,
        }
    }
}

#[repr(C)]
pub struct Detail {
    tp: f64, te: f64, tg: f64, gpu: f64, cpu: f64, spread: f64,
    smc: f64, hid: f64, energy: f64,
}

#[no_mangle]
pub unsafe extern "C" fn mw_detail(out: *mut Detail) {
    if !out.is_null() { out.write(hardware::detail()); }
}

impl Power {
    // Keep a complete registry fallback on missing keys or an inconsistent transition.
    // PSTR is a separate system estimate, not guaranteed to equal PDTR - B0AP.
    fn apply(&mut self, data: [f64; 11]) {
        let [v, i, input, system, mv, ma, mw, temp, b1, b2, b3] = data;
        let online = self.external == 1.;
        if !(online || self.external == 0.) || !(0.01..=300.).contains(&system)
            || !(1000.0..=30000.).contains(&mv) || !(-30000.0..=30000.).contains(&ma)
            || !(-300000.0..=300000.).contains(&mw) {
            return;
        }
        if online && (!(4.0..=50.).contains(&v) || !(0.0..=10.).contains(&i)
            || !(0.01..=300.).contains(&input) || (v*i-input).abs()>0.15+input*0.05) {
            return;
        }
        if !online && (mw>0. || input>0.5) { return; }
        self.smc=1.;
        self.voltage=if online {v} else {0.};
        self.current=if online {i} else {0.};
        self.input=if online {input} else {0.};
        self.load=system;
        self.battery=mw/1000.;
        self.pack_voltage=mv/1000.;
        self.pack_current=ma/1000.;
        self.temperature=if (1.0..=100.).contains(&temp) {temp} else {f64::NAN};
        if [b1,b2,b3].iter().all(|b| (1000.0..=5500.).contains(b))
            && (b1+b2+b3-mv).abs()<=25. {
            self.bank1=b1; self.bank2=b2; self.bank3=b3;
        }
    }
}

#[cfg(test)]
mod live_tests {
    use super::*;
    const AC: [f64;11] = [20.,0.5,10.,6.,12000.,333.,4000.,29.,4000.,4002.,3998.];

    fn frame(online: bool) -> Power {
        // All fields are f64, and zero is valid for the initial flags.
        let mut p: Power = unsafe { std::mem::zeroed() };
        p.external = if online {1.} else {0.};
        p.input = 7.;
        p.bank1 = f64::NAN;
        p
    }

    #[test]
    fn charging_units() {
        let mut p = frame(true);
        p.apply(AC);
        assert_eq!((p.smc,p.input,p.pack_voltage,p.pack_current,p.battery,p.bank1),
                   (1.,10.,12.,0.333,4.,4000.));
    }

    #[test]
    fn discharge_retains_sign() {
        let mut p = frame(false);
        p.apply([f64::NAN,f64::NAN,0.,6.,12000.,-500.,-6000.,29.,4000.,4000.,4000.]);
        assert_eq!((p.smc,p.input,p.load,p.battery),(1.,0.,6.,-6.));
    }

    #[test]
    fn inconsistent_or_missing_keeps_registry() {
        for (index,value) in [(2,25.),(3,f64::NAN),(5,f64::NAN),(0,0.)] {
            let mut data = AC;
            data[index] = value;
            let mut p = frame(true);
            p.apply(data);
            assert_eq!((p.smc,p.input),(0.,7.));
        }
        let mut p = frame(false);
        p.apply(AC);
        assert_eq!(p.smc,0.);
    }

    // The bridge reads sensors.m output by position. A shifted field fails these ranges.
    #[test]
    fn registry_fields_keep_their_positions() {
        let mut x = [i64::MIN; 19];
        let ok = unsafe { sample(x.as_mut_ptr(), x.len()) };
        unsafe { close_sensor() };
        if ok != 1 { eprintln!("skipped: no battery registry"); return; }
        let p = unsafe { Power::from_registry(&x, f64::NAN, f64::NAN) };
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs_f64();
        assert!((5.0..=20.).contains(&p.pack_voltage), "pack V {}", p.pack_voltage);
        assert!(p.pack_current.abs() <= 30., "pack A {}", p.pack_current);
        assert!((0.0..=100.).contains(&p.percent), "percent {}", p.percent);
        assert!(p.external == 0. || p.external == 1., "external {}", p.external);
        assert!((now-p.updated).abs() < 86400., "update time {}", p.updated);
        assert!((0.0..=100000.).contains(&p.cycles), "cycles {}", p.cycles);
        assert!(p.temperature.is_nan() || (-20.0..=80.).contains(&p.temperature), "temperature {}", p.temperature);
        assert!(p.design_mah.is_nan() || (1000.0..=20000.).contains(&p.design_mah), "design {}", p.design_mah);
    }

    #[test]
    fn invalid_optional_values_do_not_hide_power() {
        let mut data = AC;
        data[7] = f64::NAN;
        data[8] = 3000.;
        let mut p = frame(true);
        p.apply(data);
        assert!(p.temperature.is_nan() && p.bank1.is_nan());
        assert_eq!(p.smc,1.);
    }
}
