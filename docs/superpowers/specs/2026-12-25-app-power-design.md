# Per-app power design

Approved 2026-12-25.

**Why:** show which app is using power. MacWatt could only show the whole system.

**Goals**
- An **Apps** tab in the Dashboard lists the top 10 apps with CPU power (W), GPU time (%) and CPU energy this session (mWh).
- Helpers count toward the app responsible for them.
- Scan every five seconds, only while the tab is visible. Eco background work does not change.
- Keep data in memory. **Reset session** clears it.
- Show unavailable values as "—", never 0.

**Non-goals:** saved history, notifications, quitting apps, splitting system load between apps.

**Constraints:** normal user, read-only, macOS 14, no new dependencies.

**Approaches**
1. CPU in watts and GPU as time. **Chosen:** both are measured, and GPU-heavy apps stay visible.
2. CPU only. Simpler, but a game would look efficient.
3. Split system load between apps. Easy to read, but the numbers would be guesses.

**Builder's calls**
- One Swift file reads the counters directly. The Rust engine and C bridge stay unchanged.
- A sort control (CPU, GPU, Session) is needed because a GPU-heavy app can fall outside the top 10 by CPU.
- Without the undocumented responsibility call, group by the outermost `.app` in the path.
- Processes that start and exit between two scans are missed.
