# Remaining work

This list tracks open items only. The [README](../README.md) describes features available in the current development build. Remove each item after validation. Keep evidence and unresolved hardware limits in the research notes.

## Open validation

- [ ] Verify the profile-change counter when a charger switches to another voltage. A change at the same voltage is validated. Simulated voltage changes are counted when the adapter menu lags the voltage.

## Application and release

- [ ] Test login startup with explicit permission, display changes, sleep and wake, and 24–72 hour stability.
- [ ] Record compatibility results for available M-series models and macOS versions. Document untested combinations and check fallback behavior.
- [ ] Review open findings before assigning 1.0.0. Publish the stable source, ZIP and SHA-256 together on GitHub only after that review.
