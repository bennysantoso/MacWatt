# Remaining work

This list tracks open items only. The [README](../README.md) describes features available in the current development build. Remove each item after validation. Keep evidence and unresolved hardware limits in the research notes.

## Battery and energy

- [ ] Compare pack power, bank spread and temperature during charging and discharging at multiple charge levels. Verify the taper pattern before assigning charging reasons.
- [ ] Cross-check accumulated Wh against a compatible energy counter. Test source changes, missing readings, sleep and wake on hardware.
- [ ] Measure battery impact over matched sessions with MacWatt on and off. Repeat idle memory tests after using the dashboard and investigate RSS above 40 MiB.

## Charger and hardware

- [ ] Repeat the voltage test with different adapters and controlled reconnects. Check for stale USB-PD contracts and distinguish a profile change from an interruption.
- [ ] Validate selected sensor readings across devices. Investigate CPU energy and internal rail identifiers. Document unsupported channels when evidence is insufficient.
- [ ] Verify temperature grouping and throttling indicators under repeatable workloads. Keep electrical ripple and uncalibrated rail wattage out of the reported measurements.

## Application and release

- [ ] Test login startup with explicit permission, display changes, sleep and wake, and 24–72 hour stability.
- [ ] Record compatibility results for available M-series models and macOS versions. Document untested combinations and check fallback behavior.
- [ ] Review open findings before assigning 1.0.0. Publish the stable source, ZIP and SHA-256 together on GitHub only after that review.
