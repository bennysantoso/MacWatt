# Remaining work

This list tracks open items only. The [README](../README.md) describes features available in the current development build. Remove each item after validation. Keep evidence and unresolved hardware limits in the research notes.

## Current priorities, in order

### 0.2.2 · Performance

- [ ] Repeat matched on/off trials over longer quiet sessions. The short trial could not resolve the app's contribution above system variation.
- [ ] Investigate the remaining RSS above 40 MiB after dashboard use. Track process footprint separately from RSS.

### 0.3.0 · Charger

- [ ] Repeat the voltage test with different adapters and controlled reconnects. Verify the profile-change counter against an actual contract transition, including a change at the same voltage.

### 0.4.0 · Battery

- [ ] Validate the curves over multiple state-of-charge bands and different adapters. Verify sustained taper separately from changes in load or temperature before assigning charging reasons.

## Deferred work from 0.5.0 onwards

- [ ] Cross-check accumulated Wh against a compatible energy counter. Test source changes, missing readings, sleep and wake on hardware.
- [ ] Validate selected sensor readings across devices. Investigate CPU energy and internal rail identifiers. Document unsupported channels when evidence is insufficient.
- [ ] Verify temperature grouping and throttling indicators under repeatable workloads. Keep electrical ripple and uncalibrated rail wattage out of the reported measurements.

## Application and release

- [ ] Test login startup with explicit permission, display changes, sleep and wake, and 24–72 hour stability.
- [ ] Record compatibility results for available M-series models and macOS versions. Document untested combinations and check fallback behavior.
- [ ] Review open findings before assigning 1.0.0. Publish the stable source, ZIP and SHA-256 together on GitHub only after that review.
