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

### Charging near full

On 17 December 2026 the battery charged from 95 to 100% on a 61 W Apple charger at its 20 V, 59.8 W profile. The battery registry was read every 30 s, and it updated about once a minute. Power is its pack voltage times current.

| Level | Readings | Time | Mean W | First to last W | Current mA |
|---|---:|---|---:|---|---|
| 95% | 2 | 18:41–18:42 | 18.32 | 18.91 → 17.73 | 1,418 → 1,329 |
| 96% | 3 | 18:43–18:45 | 15.51 | 16.54 → 14.50 | 1,240 → 1,087 |
| 97% | 3 | 18:46–18:48 | 12.89 | 13.78 → 12.08 | 1,033 → 906 |
| 98% | 4 | 18:49–18:52 | 9.89 | 11.15 → 8.79 | 836 → 659 |
| 99% | 17 | 18:53–19:09 | 5.53 | 8.32 → 3.56 | 624 → 267 |
| 100% | 1 | 19:10 | 2.87 | 2.87 | 215 |

Pack voltage stayed between 13.336 and 13.343 V while current fell, so the taper is consistent with a constant-voltage stage. Earlier, at 95%, `--check-battery` took 123 of 123 live samples at a mean of 24.05 W and 1.804 A. Its two full minutes measured 25.20 and 22.98 W, with a peak of 31.3 °C and a 15 mV bank spread.

This covers one charge on one charger. System load was not held constant, and builds ran during part of it. The taper cannot be separated from load or temperature changes. Lower levels are covered in the next sections.

### Charging from 12 to 23%

On 22 December 2026 the M5 MacBook Air charged on an Advan charger, sold as 45–60 W, that offered a 20 V, 3 A profile. The Probe read AppleSMC every 30 s. The rows cover the uninterrupted charge before the unplug test.

| Level | Readings | Time | Mean battery W | Mean battery A | Mean input W | Peak °C |
|---|---:|---|---:|---:|---:|---:|
| 12–14% | 4 | 21:43–21:44 | 49.37 | 4.219 | 55.69 | 31.2 |
| 15–19% | 6 | 21:45–21:47 | 48.41 | 4.104 | 55.62 | 31.6 |
| 20–23% | 5 | 21:48–21:50 | 49.65 | 4.172 | 55.56 | 31.9 |

Input voltage drifted from 19.311 to 19.245 V. The 30-second voltage test completed with 32 samples between 19.301 and 19.311 V and no profile change. Battery power dipped to about 45.5 W for two readings at 18 to 19% while input and system power stayed level. The cause is unknown. Higher levels were recorded on another charger, as described below.

### Repeated unplugging

The charger was then unplugged five times with the dashboard open, 16 to 25 s apart. The app counted 0 to 5, one per removal, and the macOS power source log recorded the same five. The displayed system peak rose from 14.3 to 26.4 W across the reconnects, so it can include short transients.

On 23 December 2026 the test was repeated on the 61 W Apple charger with Eco on and the windows closed, so the app sampled every 5 s. The charger was removed five times between 08:03 and 08:07, for 22 to 25 s each. The app counted 0 to 5 and the macOS power log shows the same five. Shorter removals were not tested and could fall between two samples.

### Charging from 25 to 100%

After the unplug test, the same Mac charged on the 61 W Apple charger at 20 V and 2.99 A, from 22:45 on 22 December to 00:53 on 23 December 2026. The Probe read AppleSMC every 30 s and returned all 257 readings without a gap.

| Level | Readings | Time | Mean battery W | Mean battery A | Mean input W | Mean system W | Peak °C |
|---|---:|---|---:|---:|---:|---:|---:|
| 25–39% | 20 | 22:45–22:54 | 50.58 | 4.204 | 56.60 | 5.59 | 31.5 |
| 40–54% | 20 | 22:55–23:04 | 50.86 | 4.134 | 56.58 | 5.73 | 31.5 |
| 55–59% | 8 | 23:05–23:08 | 47.57 | 3.830 | 54.05 | 5.61 | 31.4 |
| 60–74% | 28 | 23:09–23:22 | 37.54 | 2.965 | 46.55 | 8.78 | 32.2 |
| 75–79% | 14 | 23:23–23:29 | 25.99 | 2.024 | 40.56 | 12.94 | 34.0 |
| 80–89% | 28 | 23:30–23:43 | 26.53 | 2.022 | 31.78 | 4.42 | 34.1 |
| 90–94% | 20 | 23:44–23:53 | 18.34 | 1.376 | 23.23 | 4.24 | 31.5 |
| 95–99% | 57 | 23:54–00:22 | 6.47 | 0.485 | 11.17 | 3.96 | 29.6 |
| 100% | 62 | 00:22–00:53 | 1.99 | 0.149 | 6.59 | 3.97 | 27.4 |

Charging current fell in three stages, each while pack voltage held nearly level:

- From 57 to 61% at about 12.50 V, current fell from 3.98 to 3.16 A.
- From 72 to 76% at about 12.81 V, current fell from 3.02 to 2.01 A. It then stayed near 2.0 A up to 89%.
- From 90% at about 13.33 V, current fell until charging stopped at 100%, about 28 minutes after 100% first appeared.

The first and last declines occurred while system power was mostly 4 to 6 W, and input power fell with battery power. Neither is explained by system load or by the adapter limit. Pack temperature was slightly falling in both. System load varied between 72 and 79%, so the second stage is less clean, but the lower current remained at 80–89% with system power near 4.4 W. The voltage plateaus suggest staged charging control. The Mac does not report a reason, so MacWatt should not name one.

One load burst at 63% raised system power to 36.6 W and cut battery power to 20.5 W while input stayed at 56.4 W. At 95% the battery took 11.5 W, against 18.3 W on 17 December with the same charger model. The cause of that difference is unknown.

The 30-second voltage test completed with 32 samples between 19.649 and 19.652 V and no profile change. A second charger is covered below.

The app's charge curve ran during the same charge and was compared with this log in its 16 bands from 25 to 100%, using only log readings above 0.1 W as the app does. Mean power agreed within 2.0% in 15 bands. The 60–64% band differed by 4.4% (38.03 W in the app, 36.44 W in the log), because the log caught the short load burst in one of only nine readings. Peak temperature agreed within 0.1 °C and peak bank spread within 3 mV. The app covered 123.6 minutes against about 126 in the log, with the largest shortfall in the first band. Both read AppleSMC, so this checks the app's averaging and banding, not absolute accuracy.

### Discharging from 100 to 19%

On 23 December 2026 the same Mac ran on battery from 02:17 to 07:56 with the display on. An artificial CPU load kept power near 9 W until 22%, after a few minutes of adjustment at 100%. It then idled near 3 W. The app's discharge curve was compared with the battery registry's running discharge counter, read every 30 s. The counter adds mW about once per second, as described under Energy totals.

| Level | App mean W | Counter mean W | Difference |
|---|---:|---:|---:|
| 95–99% | 9.01 | 9.05 | -0.4% |
| 90–94% | 8.73 | 8.81 | -0.9% |
| 85–89% | 9.07 | 9.11 | -0.4% |
| 80–84% | 8.79 | 8.90 | -1.2% |
| 75–79% | 8.73 | 8.87 | -1.6% |
| 70–74% | 8.83 | 8.91 | -0.9% |
| 65–69% | 8.73 | 8.81 | -0.9% |
| 60–64% | 8.81 | 8.88 | -0.8% |
| 55–59% | 8.75 | 8.84 | -1.0% |
| 50–54% | 9.29 | 9.10 | +2.1% |
| 45–49% | 8.92 | 8.85 | +0.8% |
| 40–44% | 8.90 | 8.86 | +0.5% |
| 35–39% | 8.93 | 8.93 | -0.0% |
| 30–34% | 8.89 | 8.94 | -0.6% |
| 25–29% | 8.87 | 8.97 | -1.1% |
| 20–24% | 3.61 | 3.68 | -2.0% |

The 100% and 15–19% bands were left out because the counter readings did not cover them fully. Band edges in the counter are accurate to about a minute.

The separate 30 s AppleSMC log had no gaps, but its battery power read 7 to 11% above the app in the bands from 25 to 99%. The counter agrees with the app, so that log is biased. Each reading ran a full sensor sweep, whose own load probably raised the value it recorded. This was not isolated. Pack temperature peaked at 31.5 °C, and peak temperatures agreed with the app within 0.1 °C. All sources probably share firmware measurements, so this checks the app's averaging, not absolute accuracy.

The running app's Energy tab covered 20,309 s of this session. It showed 45.786 Wh of system energy and 45.683 Wh from the battery. Both counters gave about 45.86 Wh for the same period, so the app was 0.15% and 0.4% lower. The counter values at the start and end were interpolated between updates.

### Charging from 29 to 93% on a second charger

On 23 December 2026 the M5 MacBook Air charged on the Advan charger from 08:09. The log used the same 30 s AppleSMC readings and had no gaps. Low Power Mode was on from about 08:13. The rows stop before a reconnect test at 93%.

| Level | Readings | Time | Mean battery W | Mean battery A | Mean input W | Mean system W | Peak °C |
|---|---:|---|---:|---:|---:|---:|---:|
| 29–48% | 26 | 08:09–08:22 | 50.76 | 4.194 | 55.68 | 4.52 | 34.0 |
| 48–71% | 43 | 08:22–08:43 | 38.00 | 3.054 | 41.81 | 3.43 | 34.0 |
| 72–76% | 11 | 08:44–08:49 | 30.71 | 2.396 | 34.07 | 3.07 | 33.0 |
| 77–89% | 36 | 08:49–09:07 | 26.53 | 2.027 | 30.20 | 3.23 | 32.5 |
| 90–93% | 13 | 09:07–09:13 | 20.45 | 1.534 | 25.07 | 4.10 | 32.1 |

The declines near 12.81 V from 72% and near 13.33 V from 90% matched the Apple charger, with system power near 3 to 4 W. The earlier decline near 12.50 V could not be compared, because the charger had already limited the current. Levels above 94% were not recorded on this charger.

**Profile change.** Between 08:22:10 and 08:22:40, at 48%, the charger's 20 V profile fell from 2.99 to 2.24 A without a disconnect, and input power fell from 55.6 to 41.8 W. The cause is unknown. The app counted one profile change and started a new voltage series: its 502 samples at 09:04 match 5 s sampling since the change. Only this one change, at the same voltage, has been observed.

**Reconnect.** At 09:14 the charger was removed for about 11 s. The app counted one disconnect, and its voltage series restarted with 21 samples. The charger offered 2.99 A again. The profile-change count stayed at one, because a reconnect is counted as a disconnect.

**App totals.** After 3,249 s the Energy tab showed 3.187 Wh of system energy, 36.511 Wh of DC input and 33.324 Wh into the battery. Each was within 0.1% of the registry counters over the same period, with the end points interpolated. Mean power in the app's charge curve agreed with the log within 1.6% in the 12 bands from 30 to 89%.

### Energy totals

On 17 and 18 December 2026 a test harness ran the app's session integration on live AppleSMC readings for about eight hours, at 1 s and at the 5 s Eco interval. Its Wh totals were compared with the running totals in the battery registry's PowerTelemetryData. Those counters add mW about once per second and are published about once per minute, so Wh is taken as their change divided by 3.6 million. The adapter was a 61 W Apple charger.

| Window | Quantity | Counter Wh | 1 s | 5 s |
|---|---|---:|---:|---:|
| Charging 98 to 100%, 1,248 s | system | 1.4662 | +0.15% | -0.39% |
| | DC input | 3.4797 | +0.06% | +0.08% |
| | battery in | 2.0135 | -0.06% | +0.22% |
| On battery and awake, 8,220 s | system | 2.0682 | +0.09% | +0.04% |
| | battery out | 2.0682 | +0.24% | +1.50% |
| Adapter connected, then removed, 510 s | system | 0.9964 | +0.15% | -0.77% |
| | DC input | 1.1496 | -0.24% | -0.68% |
| | battery in | 0.8678 | -0.09% | -0.42% |
| | battery out | 0.7146 | +0.24% | -0.12% |
| On battery after removal, 480 s | system | 0.9222 | -0.07% | -0.17% |
| | battery out | 0.9222 | -0.31% | +2.82% |

The two intervals that span a source change are skipped by design. Over five hours of mostly sleep, the 1 s total covered 242 of 18,194 s and stayed 0.009 Wh below the system counter. Sleep added no false energy. The DC input counter jumped by an impossible 70,390 Wh during that period, so input was compared only while charging.

The comparison supports the integration, not absolute accuracy. The counters and AppleSMC probably share the same firmware measurements, and no external meter was used. The harness skips the app's plausibility filter and keeps sampling while the display is off, which the app does not. The battery showed 98 to 100% throughout. A later battery-only session covered 100 to 19%, as described above. Charging from about 31 to 88% was compared on a second charger. Missing readings are covered only by `--check-session`.

The running app counted one of two adapter removals. A reading rejected just after unplugging can clear the previous power source, which reproduces the missed count in `--check-session`. With the fix, five of five removals were counted, as described above.

### MacBook Pro M1

On 21 December 2026 the 0.4.0-dev pre-release ran on a 13-inch MacBook Pro M1 (MacBookPro17,1) with macOS 27.2.1 (26B131). It was on battery at 31%, with 991 cycles and a raw maximum of 4,218 of 5,103 design mAh. The bundled Probe ran a 10-second live check and `--hardware 3 1000`.

| Provider | M1 candidates | Changed between readings | M5 candidates |
|---|---:|---:|---:|
| AppleSMC | 309 | 193 | 299 |
| IOHID temperature | 57 | 28 | 47 |
| IOHID voltage | 38 | 29 | 42 |
| IOHID current | 36 | 22 | 39 |
| IOReport Energy Model | 97 | 1 | 167 |
| IOReport CPU Stats | 16 | 16 | 72 |
| IOReport GPU Stats | 130 | 34 | 133 |

The SMC index returned 1,764 entries with 37 lookup errors. Every AppleSMC key the app reads for power and battery was present and numeric: B0AV, B0AC, B0AP, BC1V–BC3V, B0AT, TB0T, B0CT, PSTR, VD0R, ID0R and PDTR. B0AV × B0AC matched B0AP within 0.14 mW and the bank sum matched B0AV within 1 mV. The live check read 10 of 10 samples with no failures at 0.054% of one core.

- No Tg candidates exist, so the Tg estimate is unavailable. Tp and Te were present.
- As on M5, only GPU Energy changed. CPU Energy showed no positive delta.
- The six candidate cell currents were unavailable.
- The battery registry snapshot was 48 s old during the scan and reported −21.9 W while AppleSMC read −7.7 W. On M5 the registry updated about once a minute, so this age is probably normal and the two values cover different moments. The app uses the live AppleSMC values when they pass validation.

Adapter readings, charging, the voltage test and the menu bar app's charts were not tested on this Mac.

### MacBook Pro M5

On 25 December 2026 a local 0.4.0-dev build from commit b7b16fc ran on a MacBook Pro M5 (Mac17,2) with macOS 27.3.1 (26C91). It was built with rustc 1.101.0. All 12 unit tests passed. The Mac was charging at 75% on a 68 W adapter, with 22 cycles and a raw maximum of 6,362 of 6,249 design mAh (101.8%). The app ran `--check-session`, `--check-profile-stress`, `--check-live`, `--check` and `--check-adapter`, and all five passed. The bundled Probe ran `--hardware 3 1000`.

| Provider | MacBook Pro M5 candidates | Changed between readings | MacBook Air M5 candidates |
|---|---:|---:|---:|
| AppleSMC | 318 | 257 | 299 |
| IOHID temperature | 47 | 35 | 47 |
| IOHID voltage | 42 | 36 | 42 |
| IOHID current | 39 | 31 | 39 |
| IOReport Energy Model | 169 | 1 | 167 |
| IOReport CPU Stats | 72 | 41 | 72 |
| IOReport GPU Stats | 133 | 31 | 133 |

The SMC index returned 2,906 entries with 38 lookup errors. Every AppleSMC key the app reads for power and battery was present and numeric. Over three rounds B0AV × B0AC matched B0AP within 0.96 mW, the bank sum matched B0AV within 1 mV and VD0R × ID0R matched PDTR within 1.3 mW.

- The selected profile was 20 V at 3.4 A and matched one controller row. The registry snapshot showed 60.2 W input, 54.5 W to the battery and 5.7 W system load.
- The live check read 16 AppleSMC samples with 15 changes at a mean interval of 1.002 s and a maximum of 1.039 s.
- The 30-second voltage test completed with 32 samples from 19.990 to 20.000 V, a standard deviation of 2.6 mV and no profile changes.
- Bank spread was 6 to 7 mV. Pack temperature was about 36 °C.
- As on the other two Macs, only GPU Energy changed. CPU Energy showed no positive delta.
- Three of the six candidate cell currents were numeric: 1,803, 2,137 and 2,478 mA against a pack current of 4,290 mA. Their meaning is not established.

Battery operation, the two-minute battery check, a full charge curve and the menu bar app's windows were not tested on this Mac.

### Reproduction and design boundary

Run sh build.sh --test with rustc on PATH or via RUSTC. Run ./macwatt --discover 20 1000 as a normal user. This prints the current inventory and aggregate checks without saving samples. Different workloads, power sources and OS versions will change counts. The load trial was a separate experiment and is not triggered by the CLI. No external calibration, high-frequency ripple, sustained throttling, or isolated rail attribution was demonstrated.

The HTML design preview contains synthetic values. It has no sensor connection. The proposed app uses a Rust sampler and native macOS menu bar interface. Always show age and unavailable states, and avoid polling the full inventory for Mini mode.
