// C ABI for the SwiftUI client. See Bridge.h for the field order.
#[path = "../hardware.rs"]
mod hardware;
extern "C" {
    fn sample(out: *mut i64, len: usize) -> i32;
    fn close_sensor();
    fn cpu_seconds() -> f64;
    fn adapter_limit() -> f64;
}

#[repr(C)]
pub struct Power {
    voltage: f64, current: f64, input: f64, battery: f64, load: f64,
    pack_voltage: f64, pack_current: f64, updated: f64, external: f64,
    charging: f64, percent: f64, cycles: f64, temperature: f64, limit: f64,
}

#[no_mangle]
pub unsafe extern "C" fn mw_power(out: *mut Power) -> i32 {
    if out.is_null() { return 0; }
    let mut x = [i64::MIN; 19];
    let ok = sample(x.as_mut_ptr(), x.len());
    let limit = if ok == 1 { adapter_limit() } else { f64::NAN };
    close_sensor();
    if ok != 1 { return 0; }
    let v = |i: usize| if x[i] == i64::MIN { f64::NAN } else { x[i] as f64 };
    out.write(Power {
        voltage: v(0)/1000., current: v(1)/1000., input: v(2)/1000.,
        battery: v(3)/1000., load: v(4)/1000., pack_voltage: v(8)/1000.,
        pack_current: v(9)/1000., updated: v(10), external: v(11),
        charging: v(12), percent: v(13), cycles: v(14), temperature: v(15)/100., limit,
    });
    1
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
