# MacWatt hardware validation

MacBook Air M5 · macOS 27.3 · 17 December 2026 · normal user outside the Codex sandbox

The engine talks to three local interfaces through an Objective-C bridge linked into the Rust executable. No helper, network, macmon installation or administrator privileges are required at runtime. The final 20-round pass used a one-second pause and took 23.285 s. CPU time including discovery was 2.222% of one core. This is a diagnostic sweep, too expensive to run continuously for a lightweight menu item. Collect a small selected set in production. The battery snapshot precedes the sweep and can be older than the advanced readings.

## Coverage

| Provider | Candidates | Numeric at least once | Changed between readings |
|---|---:|---:|---:|
| AppleSMC | 299 | 299 | 250 |
| IOHID temperature | 47 | 46 | 38 |
| IOHID voltage | 42 | 42 | 42 |
| IOHID current | 39 | 39 | 36 |
| IOReport Energy Model | 167 | 167 | 1 |
| IOReport CPU Stats | 72 | 72 | 63 |
| IOReport GPU Stats | 133 | 133 | 37 |

Numeric includes zero and uncalibrated raw values. These counts describe overlapping signals and counters. They do not imply independent instruments. The three additional temperature group averages are derived, excluded from the table. Tests in a restricted shell also confirmed that advanced access can fail without breaking the battery-only CLI.

### AppleSMC

The index returned 2,432 entries. Metadata queries succeeded for 2,394. The remaining 38 returned kIOReturnNotPrivileged (0xe00002c1) in a separate diagnostic. No attempt was made to override this. Read scope was temperature, power, voltage and current candidates by T/P/V/I prefix plus an explicit battery list. Data from other keys, opaque buffers and identity strings was deliberately excluded. An unsupported type remains unavailable. The 299 candidates are not a complete map of all possible SMC functions.

| Key | Interpretation on this machine | Evidence and limits |
|---|---|---|
| B0AV, B0AC, B0AP | pack mV, signed mA and mW | Maximum absolute V × I residual 0.988 mW in the final run. In a separate CPU load run the maximum reached 600.755 mW. Reads are sequential and can straddle updates. |
| BC1V, BC2V, BC3V | candidate bank mV | Sum within 2 mV of B0AV in the final run. No mapping to individual parallel cells. |
| B0CT, B0DC, B0FC, B0RM | cycle count, capacity candidates in mAh | Cycle and design values agreed with the battery registry. Do not equate raw ratios with OS health. |
| B0AT, TB0T | estimated pack °C | B0AT uses tenths of kelvin converted to °C. TB0T float and HID gas gauge readings show similar values. B1AT and B2AT remain raw. |
| VD0R, ID0R, PDTR | candidate input V, A and W | Maximum V × I residual 5.34 mW in 20 final rounds. Errors below 15 mW in separate idle and load tests. Shared firmware may compute all three. Does not measure AC wall power. |
| PSTR | candidate system watts | Rose with CPU load and agreed with macmon in a spot check. The same underlying sensor may feed both. |
| Tp, Te, Tg | estimated temperature groups | 14, 4 and 23 candidates respectively. Differing thermal response and plausible agreement with macmon. Group means do not identify cores or calibrated junction temperatures. |

The #KEY count uses big endian. Tested Apple Silicon battery scalars use little endian. The ioft decoder interprets signed 48.16 as a hypothesis. Some decoded values are implausible for ordinary thermal readings. Keep those unlabelled. See [Linux macsmc power](https://github.com/torvalds/linux/blob/master/drivers/power/supply/macsmc-power.c) and [community key research](https://github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md).

### IOReport

Only the three listed groups were subscribed. Channels use two consecutive snapshots and actual monotonic elapsed time. The energy path converts recognized joule scales to watts. Unknown units and negative deltas are rejected. A zero-only series is shown as no positive delta. CPU and GPU stats include raw counter deltas, summed state residency ticks and histogram hits. These are activity indicators without a calibrated power interpretation. The per-session ordinal distinguishes unnamed channels and must not be treated as a persistent ID.

GPU Energy (nJ) changed in every final interval. The other 166 energy channels including CPU Energy, ANE and DRAM showed no positive delta. During a two-worker CPU trial, macmon mean CPU estimates rose from 0.57 W to 10.53 W while CPU Energy stayed flat. This disproves treating zero as observed CPU power. The [macmon documentation](https://github.com/vladkens/macmon) describes M5 fallbacks. MacWatt does not implement that estimate. One GPU stats series had an incomplete reading in the load trial. All 133 provided numeric readings throughout the final trial. No per-app attribution.

### IOHID

Only temperature and power-sensor usage pairs are matched. The als-temp service produced no accepted temperature across the runs. Six gas-gauge services have identical product labels. Session ordinals prevent them from overwriting each other. Current and voltage event values include unexpectedly large values and zeros. Neither amperes nor volts are established for those rails. No inferred rail power is exposed. See [Stats HID](https://github.com/exelban/stats/blob/HEAD/Modules/Sensors/reader.m) and [iSMC event code](https://github.com/dkorunic/iSMC/blob/HEAD/hid/get.go).

### Memory after dashboard use

The memory target is a physical footprint below 40 MiB once the app has settled after the last window closes. It replaces the earlier 40 MiB RSS target. Two runs of three open and close cycles settled at 37.2 and 37.4 MiB footprint with 82.8 MiB RSS. Footprint two seconds after a close ranged from 39.4 to 41.4 MiB. A vmmap snapshot during the settled minute attributed 37.4 MiB to dirty pages, including 11.6 MiB of live heap. The other 45 MiB or so of RSS is therefore clean memory, mostly file-backed framework pages, and exceeds 40 MiB on its own. Three cycles cannot rule out slow growth over days.

### Reproduction and design boundary

Run sh build.sh --test with rustc on PATH or via RUSTC. Run ./macwatt --discover 20 1000 as a normal user. This prints the current inventory and aggregate checks without saving samples. Different workloads, power sources and OS versions will change counts. The load trial was a separate experiment and is not triggered by the CLI. No external calibration, high-frequency ripple, sustained throttling, or isolated rail attribution was demonstrated.

The HTML design preview contains synthetic values. It has no sensor connection. The proposed app uses a Rust sampler and native macOS menu bar interface. Always show age and unavailable states, and avoid polling the full inventory for Mini mode.
