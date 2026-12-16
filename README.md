# MacWatt

Read-only power diagnostics for Apple Silicon MacBooks. MacWatt is a Rust command-line prototype with a small Objective-C bridge to IOKit and Foundation.

## What it shows

- DC input voltage, current and power alongside system load and battery power
- Charger rating, the selected macOS power option and fixed USB Power Delivery profiles
- Battery charge state, temperature, cycle count and voltage spread across banks
- Update age, observed refresh intervals, missed polling deadlines and sampler CPU usage

Availability varies by hardware, power state and macOS version. The initial implementation was tested on an M5 MacBook Air. See [Sensor notes](SENSORS.md) for units and interpretation.

## Build and run

Use macOS with Apple Command Line Tools and a current stable Rust compiler. No Cargo dependencies or administrator privileges are required.

```sh
sh build.sh --test
./macwatt
./macwatt 500 155
```

The first command builds the CLI and runs its unit test. The second takes one snapshot. The third polls every 500 milliseconds for 155 seconds and prints summary statistics. To select a compiler outside PATH, set RUSTC to the path of rustc.

| Argument | Values | Default |
| --- | --- | --- |
| Poll period in milliseconds | 1000, 500, 100, 50, 10 | 1000 |
| Duration in seconds | 0 through 600 | 0, snapshot only |

A polling interval controls how often the program reads the registry. macOS can publish updates much less frequently. Allow time for at least two changes before interpreting the interval statistics.

## Privacy and limits

The CLI keeps sampling data in memory and writes output to the terminal. It has no network client, background service or telemetry log. It does not change charging settings, write SMC values or enumerate applications. Avoid sharing raw system dumps in issue reports.

MacWatt cannot resolve electrical ripple or fast transient faults. Its adapter efficiency estimate comes from an OS energy model. It cannot replace an AC power meter.

## License

MacWatt is licensed under the [GNU General Public License v3.0](LICENSE) (SPDX: `GPL-3.0-only`).
