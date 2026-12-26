# MacWatt

Read-only power diagnostics for Apple Silicon MacBooks. MacWatt provides a macOS menu bar app and a command-line tool. The core is written in Rust with an Objective-C bridge to macOS interfaces and a SwiftUI front end.

## Features in 0.5.0-dev

- Show DC input power when connected to an adapter and system load on battery.
- Poll AppleSMC every five seconds in the background by default and every second while the panel or dashboard is open. Keep a 60-second chart in memory.
- Reuse battery metadata for up to 10 seconds while live readings remain valid and the power source stays the same.
- Fit the panel to the available screen height and scroll when needed. Closing the panel releases its SwiftUI view while menu bar monitoring continues.
- Display battery power, charge status, temperature, cycle count and the macOS runtime estimate when available.
- Explore 11 AppleSMC channels and one calculated bank spread without increasing the sampling rate.
- Run a passive 30-second charger voltage test using the live stream.
- List the apps using the most CPU power, with GPU time and CPU energy for the session.
- Inspect adapter limits, battery capacity and experimental sensor data.
- Measure observed telemetry update intervals with the CLI.

Available readings depend on the Mac, power state and macOS version. The initial CLI implementation was tested on an M5 MacBook Air.

## Power and privacy

- Leave **Eco** enabled for background monitoring. Close the panel and dashboard to return to the five-second interval.
- Use **Sensors → Full scan** only when you need a hardware inventory. It runs a separate, short-lived process.
- Monitoring keeps readings in memory and requires no network connection. Quitting clears the session and chart history.
- MacWatt never writes SMC values or changes charging limits. Launch at Login is optional.

## Development status

Recent validation on one M5 MacBook Air covered 30 W and 60 W adapters, a 30-second voltage test and two-minute battery profiles near 99% charge. Charging was also [recorded from 12 to 100%](docs/Hardware-validation.md#charging-from-25-to-100) across two chargers. One live profile change, from 60 to 45 W at 20 V, was counted correctly. Changes to another voltage still need validation. Eco samples every five seconds with the windows closed.

Build from source while the [roadmap](docs/Roadmap.md) is in progress. There is no stable 1.0.0 release yet. Development builds are published as [pre-releases](https://github.com/bennysantoso/MacWatt/releases) with a ZIP and SHA-256 checksum for testing on Apple Silicon. They are ad-hoc signed and not notarized, so macOS blocks the first launch: open **System Settings → Privacy & Security** and click **Open Anyway**. Development builds have been tested most extensively on one M5 MacBook Air. An [M5 MacBook Pro](docs/Hardware-validation.md#macbook-pro-m5) passed the live, sensor and 30-second voltage checks while charging. An [M1 MacBook Pro](docs/Hardware-validation.md#macbook-pro-m1) passed sensor checks on battery and on an adapter. [Sustained load tests](docs/Hardware-validation.md#throttling-and-app-power-on-three-macs) covered all three. The fanless Air throttled while macOS reported only Fair thermal pressure.

## Requirements for a source build

- Apple Silicon Mac with macOS 14 or later for the menu bar app
- Xcode Command Line Tools, including clang and Swift
- Stable Rust compiler (`rustc`) on PATH

No Cargo dependencies or administrator privileges are required. Set `RUSTC` to use a compiler outside PATH.

## Build and run

Run commands from the repository root.

### Menu bar app

```sh
sh build-app.sh
open build/MacWatt.app
```

The build creates and ad-hoc signs the app. Click the wattage in the menu bar to open the power summary. Select **Sensor details** to scan AppleSMC, IOHID and IOReport in the background. Use **Rescan** to update those diagnostics, **Compact** to return to the summary and **Quit** to exit.

The source label shows **AppleSMC** when live power readings pass validation. If required readings are missing or inconsistent, MacWatt falls back to **IORegistry** when available. The chart resets on fallback, a change of power source or a gap longer than 2.5 seconds (6 seconds in Eco mode). Battery percentage, cycle count and adapter limit come from macOS separately. **IORegistry data age** applies to the registry snapshot.

### Dashboard

Click the menu bar wattage and choose **Dashboard** to open the full window.

- **Test** starts a passive 30-second voltage check. Connect an adapter and keep the dashboard visible. It stops on missing data, a sample gap above 2.5 seconds, a voltage step over 1 V relative to the first reading, or loss of visibility. No additional load is generated.
- **Settings** offers optional Launch at Login. Place the app in Applications first. In Eco mode a fully obscured dashboard returns to background polling when the panel is closed. Automatic sampling pauses during display sleep and resumes with a new snapshot on wake.
- **Energy** integrates successive live readings over elapsed time. The app skips missing readings, long gaps and power-source transitions. Input, system and battery energy overlap. Do not add them together.
- **Battery** charts signed power over the last minute. Positive values indicate charging and negative values indicate discharge. It shows the raw maximum and design capacity, their ratio, the macOS time estimate when available, and current and peak bank spread. Raw capacity can exceed design capacity. It is distinct from battery health.
- **Charger** shows the selected voltage and current ceiling, sampled voltage statistics and the largest observed voltage decrease across a current rise of at least 0.1 A. The UI withholds utilization when the live voltage differs from the menu voltage by more than the greater of 0.5 V and 5%. This is a consistency heuristic. A profile change counts when a reading matches a different selected profile than the last matching reading of the same connection. Snapshots can miss brief changes and do not capture the USB-PD protocol exchange. A voltage change above 1 V, a gap in valid samples or reconnecting the adapter starts a new voltage series. These observations cannot isolate cable resistance or establish charger quality.
- **Apps** lists the top 10 apps by CPU power, GPU time or session CPU energy. It scans every five seconds, only while the tab is visible, so the session column covers only that time. Helpers and commands count toward the app that started them. CPU power comes from macOS energy counters. GPU time is the share of the interval an app kept the GPU busy, not watts. System processes that need administrator access show "—" for CPU, and very short processes can be missed. The list does not add up to system load. Low Power Mode lowers CPU power for the same work, so the tab shows when it is on. Compare readings only in the same mode.
- **Sensors** charts a selected AppleSMC channel or calculated bank spread using the existing 60-second buffer. The mean time between changes requires at least two changes in a continuous sequence. Missing values break the line. Adapter channels are unavailable on battery. The bundled read-only Probe runs on demand. Use **USB-PD snapshot** for a registry snapshot or **Full scan** for three rounds of advanced diagnostics. The snapshot is static. Compare the selected profile with the winning option. Fixed-profile controller rows show whether their voltage and operating current match the macOS selection. A mismatch can reflect a cached contract, a different port or a lower requested current. A match does not uniquely identify a physical port.
- **Reset session** asks for confirmation, then clears accumulated statistics. The rolling chart remains available. Turn off **Eco** for one-second background polling until the app quits. Short events may be missed at either rate.

### Battery profiles

Open **Dashboard → Battery**. Choose **Charge curve** or **Discharge curve**. Each row summarizes a 5-percentage-point band. The last band contains only 100%. Charging requires positive pack current and power above 0.1 W on an adapter. Discharge requires negative current and power below −0.1 W on battery. Pack power used to supplement an adapter is excluded from these two curves.

- Power and current are time-weighted averages. Temperature and bank spread are peaks. Time is valid coverage.
- The 42 fixed slots use the existing samples. Intervals spanning a band boundary, power-source change, stale charge level, fallback or gap do not contribute. Session reset clears the curves.
- The charging trend compares the two most recent complete minutes of uninterrupted charging. Gaps, sleep, stopping charge or a large contract change restart the comparison. It does not infer a cause.
- **Inspect raw charging flags** runs a manual snapshot while connected. A code can outlive a connection or conflict with present pack current. Avoid interpreting unknown codes as faults.
- On battery the sampler skips adapter voltage and current, while retaining the input power check for transitions.

### Local package checks

Run `sh tools/package.sh` on Apple Silicon to test the engine, build the app, validate archive contents, verify the extracted signature and run the session checks. Development packages are for local testing only.

### Battery validation

Run from the project root after building the app.

```sh
app=./build/MacWatt.app/Contents/MacOS/MacWatt
"$app" --check-session
"$app" --check-profile-stress
"$app" --check-battery
# With a charger connected
"$app" --check-adapter
```

The stress check replays 259,201 synthetic samples. It tests the fixed-size aggregates, not real-time endurance. The battery check takes about two minutes and reports observed interval coverage. A missing trend indicates insufficient continuous charging. The adapter check uses the same passive 30-second test as the dashboard. Pass both flags together to run the voltage test during the two-minute battery check without extra polling.

### Measure app overhead

Run `./build/MacWatt.app/Contents/MacOS/MacWatt --benchmark-ui` from the project root. A temporary process opens and closes its own windows. Keep the display awake and the windows visible. Each of four phases has two seconds of settling time and 25 seconds of measurement. Discard phases marked invalid. Results include CPU as a percentage of one core, resident size, physical footprint and process wakeup counter deltas. RSS and footprint use different accounting. Neither measures battery drain.

To estimate what polling costs the whole system, run `sh tools/poll-cost.sh`. It takes 90 minutes. Leave the Mac idle with the lid open and use one power source throughout. The test polls the sensors at two high rates in alternating blocks and scales the difference to the Eco interval. It keeps the Mac awake only while it runs and saves the raw data in `work/`. On battery it stops below 20%.

To check temperature groups and throttling, run `sh tools/heat-test.sh` with an adapter connected. It takes about 45 minutes: three rounds of full CPU load and full GPU load with cooling in between. It logs temperature groups, clock, work rate and thermal state to `work/`. A falling work rate at a steady load indicates throttling. Fans may be audible. It stops if macOS reports a critical thermal state or the adapter is removed.

To watch the readings under load, run `sh tools/load-test.sh 50 1`. It holds CPU, RAM and GPU near 50% of the whole system for one minute and stops if the Mac becomes critically hot. The first value is 50 to 80 and the second is minutes, or seconds such as `30s`. It needs Xcode Command Line Tools.

For an additional check run `./build/MacWatt.app/Contents/MacOS/MacWatt --check-layout --repeat-layout --check-idle`. The test opens three battery views in turn, checks window bounds and controller release, then measures a minute of background activity. Keep the display awake and leave the test windows alone until they close. A successful run checks delivery and cleanup. It does not certify energy savings or enforce an RSS threshold.

### Verify live monitoring

Run these checks as a normal user after building the app.

```sh
./build/MacWatt.app/Contents/MacOS/MacWatt --check-live
./build/MacWatt.app/Contents/MacOS/MacWatt --check
```

`--check-live` monitors 16 updates over about 15 seconds. It reports the number of valid AppleSMC samples, observed wattage changes and mean and maximum intervals in seconds. A steady reading can be valid. The interval measures app updates and does not establish the hardware sampling rate. `--check` runs a separate diagnostic scan and summarizes sensor availability.

### Check app power

Run `./build/MacWatt.app/Contents/MacOS/MacWatt --check-apps`. It takes two scans five seconds apart, then prints the CPU cost of each scan, the power source, Low Power Mode and the top apps by CPU power and GPU time.

### Command line

```sh
sh build.sh --test
./macwatt
./macwatt 500 155
```

The build command compiles the CLI and runs the CLI and app bridge unit tests. Running without arguments takes a snapshot. The last example polls every 500 milliseconds for 155 seconds and prints timing statistics.

| Argument | Accepted values | Default |
| --- | --- | --- |
| Poll period in milliseconds | 1000, 500, 100, 50, 10 | 1000 |
| Duration in seconds | 0–600 | 0, snapshot only |

Polling frequency can exceed the rate at which macOS publishes new values. Allow at least two observed changes before interpreting interval statistics.

### Advanced diagnostics

```sh
./macwatt --hardware
./macwatt --discover 5 1000
```

These modes take an initial battery snapshot when available and query AppleSMC, IOHID and IOReport. `--hardware` prints a summary and `--discover` includes selected keys, services and channels. Optional arguments specify rounds (1–120, default 3) and sleep between rounds in milliseconds (100–5000, default 1000). Sensor calls add time.

Run as a normal user. The advanced path uses undocumented interfaces and refuses root execution. Exit status 1 indicates unavailable data and 2 indicates invalid arguments. For an independent probe, run `sh tools/Check-Sensors.command`.

## Reading the data

The CLI reports input voltage, current and power alongside system load and signed battery power. Charger ratings and USB Power Delivery profiles may be available. Actual draw can be below the negotiated limit.

Some sensor units are inferred and some channels may be missing, stale or duplicated. Avoid summing overlapping channels. MacWatt cannot measure electrical ripple, fast transients or direct wall power. Its adapter efficiency estimate depends on OS energy fields.

The tools read sensor data without changing charging settings or writing SMC values. Avoid sharing raw system dumps in issue reports.

## Documentation

- [Research notes](docs/Research-0.3.md) cover validation and limitations.
- [Sensor notes](SENSORS.md) explain fields, units and timing.
- [Hardware validation](docs/Hardware-validation.md) describes measured scope and unresolved channels.
- [Interactive preview](docs/MacWatt-Preview.html) uses simulated values and can be opened locally.

## License

MacWatt is licensed under the [GNU General Public License v3.0](LICENSE) (SPDX: `GPL-3.0-only`).
