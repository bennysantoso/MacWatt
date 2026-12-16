# MacWatt 0.3 research notes

## How to reproduce

Build both targets from the project root. Use a normal macOS account. The checks below write no telemetry files.

```sh
sh build.sh --test
sh build-app.sh
build/MacWatt.app/Contents/MacOS/MacWatt --check-session
build/MacWatt.app/Contents/MacOS/MacWatt --check-live
build/MacWatt.app/Contents/MacOS/MacWatt --check-layout
```

The first check uses synthetic samples for integration, gaps and a source transition. The second forces one-second sampling for 16 updates. The third opens the popover and dashboard briefly. Window bounds checks cannot detect every visual defect.

For an optional discharge experiment, disconnect the adapter and run `python3 tools/pack_check.py`. This uses a single CPU thread for three two-second bursts. Each pair includes sensor discovery overhead and can miss fast transitions. The script rejects inconsistent pack power and small current steps. Treat accepted ratios as operating-point observations only. Temperature, charge level, load timing and battery management affect them. Never use them as cell health thresholds.

## M5 findings and open questions

- The port controller retained a four-entry contract with no input. The CLI now gates its profile output on the external connection flag. Compare menu, winning option and measured voltage. These are related software reports and lack independent electrical calibration.
- On this adapter the selected 20 V, 1.49 A option agreed with the winning power option. Both are limits. Sampled voltage variation misses brief events and high-frequency ripple.
- System power responded to a short single-thread workload. The CPU energy channel showed no positive delta. Keep CPU watts unavailable. CPU activity counters cannot be substituted directly.
- HID current and voltage services showed changes. Pairing services by enumeration order or correlation alone cannot identify rails or their units. Require documented identifiers or independent reference measurements before presenting rail watts.
- Session energy integrates supported intervals only. Never add input, pack and system figures. The DC residual is not wall loss.
- Background CPU time is a proxy. Compare repeated quiet runs with the same power source, brightness, display state and workload. Alternate app-off and app-on runs. Do not infer extra battery hours from CPU percentage.

## Further work

Keep per-app attribution disabled until there is a validated model that avoids collecting unrelated process data. Runtime projections need a reliable remaining-energy source and sufficient stable discharge coverage. Distribution requires a signing identity and a separate notarization workflow. Local builds use ad-hoc signatures.
