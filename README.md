# MacWatt

Read-only power diagnostics for Apple Silicon MacBooks. MacWatt provides a macOS menu bar app and a command-line tool. The core is written in Rust with an Objective-C bridge to macOS interfaces and a SwiftUI front end.

## Features in v0.3.1

- Show DC input power when connected to an adapter and system load on battery.
- Poll AppleSMC every five seconds in the background by default and every second while the panel or dashboard is open. Keep a 60-second chart in memory.
- Reuse battery metadata for up to 10 seconds while live readings remain valid and the power source stays the same.
- Fit the panel to the available screen height and scroll when needed. Closing the panel releases its SwiftUI view while menu bar monitoring continues.
- Display battery power, charge status, temperature and cycle count when available.
- Inspect adapter limits, battery bank voltage spread and experimental sensor data.
- Measure observed telemetry update intervals with the CLI.

Available readings depend on the Mac, power state and macOS version. The initial CLI implementation was tested on an M5 MacBook Air.

## Development builds

Until the first stable release, build MacWatt locally from source. Public ZIP downloads and SHA-256 checksums are reserved for stable releases. Current builds use ad-hoc signing and have only been tested on one M5 MacBook Air.

## Requirements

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

- **Settings** offers optional Launch at Login. Place the app in Applications first. In Eco mode a fully obscured dashboard returns to background polling when the panel is closed. Automatic sampling pauses during display sleep and resumes with a new snapshot on wake.
- **Energy** integrates successive live readings over elapsed time. The app skips missing readings, long gaps and power-source transitions. Input, system and battery energy overlap. Do not add them together.
- **Charger & battery** shows sampled voltage statistics, the largest observed voltage decrease across a current rise of at least 0.1 A and the battery bank spread. A voltage change above 1 V starts a new voltage series. These observations cannot isolate cable resistance or establish charger quality.
- **Sensor explorer** runs the bundled read-only Probe on demand. Use **USB-PD snapshot** for a registry snapshot or **Full scan** for three rounds of advanced diagnostics. The snapshot is static. Check the selected profile against the winning option because controllers may retain older contracts.
- **Reset session** clears accumulated statistics. The rolling chart remains available. Turn off **Eco** for one-second background polling until the app quits. Short events may be missed at either rate.

### Verify live monitoring

Run these checks as a normal user after building the app.

```sh
./build/MacWatt.app/Contents/MacOS/MacWatt --check-live
./build/MacWatt.app/Contents/MacOS/MacWatt --check
```

`--check-live` monitors 16 updates over about 15 seconds. It reports the number of valid AppleSMC samples, observed wattage changes and mean and maximum intervals in seconds. A steady reading can be valid. The interval measures app updates and does not establish the hardware sampling rate. `--check` runs a separate diagnostic scan and summarizes sensor availability.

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
