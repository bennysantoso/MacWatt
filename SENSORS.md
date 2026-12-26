# Sensor notes

MacWatt reads selected IOKit properties. Most keys below are undocumented and can change across hardware generations. Check for missing fields before interpreting a value.

| Registry source | Fields | Interpretation |
| --- | --- | --- |
| AppleSmartBattery.PowerTelemetryData | SystemVoltageIn, SystemCurrentIn, SystemPowerIn | DC input in mV, mA and mW |
| Same dictionary | SystemLoad, BatteryPower | Load and signed battery flow in mW. Charging was observed with positive battery power. |
| Same dictionary | SystemPowerInAccumulatorCount | Counter changes distinguish new publications from repeated reads. |
| AppleSmartBattery | Voltage, InstantAmperage, CurrentCapacity, CycleCount, UpdateTime | Pack mV, mA, charge percentage, cycles and source timestamp |
| AppleSmartBatteryPack.BatteryData | Temperature, DesignCapacity, AppleRawMaxCapacity | Hundredths of a degree Celsius and candidate mAh values. Capacity ratio is distinct from macOS health. |
| AppleSmartBatteryBank.BatteryData | CellVoltage | Bank voltage in mV. Compare sum with pack before reporting spread. |
| AppleSmartBatteryCell.CellData | CellCurrent, CellDisconnect | Experimental. Some entries lack data. Do not sum series currents. |
| AppleChargerData.ChargerData | NotChargingReason, SlowChargingReason, ChargerInhibitReason | Raw diagnostic fields. No reason bit mapping assumed. |
| IOPortFeaturePowerSource | WinningPowerSourceOption | Selected voltage and current limit. Actual input draw can be lower. |
| AppleSmartBattery.AdapterDetails | Watts, UsbHvcMenu, UsbHvcHvcIndex | Adapter rating and OS profile selection |
| AppleSmartBattery.PortControllerInfo | PortControllerNPDOs, PortControllerPortPDO, PortControllerActiveContractRdo | Experimental fixed profile decoding. A controller may retain old profiles. |

## Consistency checks

Compare input watts with volts times amps. Compare input power with system load plus signed battery power. These identities help detect scale or timing errors. Summing all three quantities double-counts power. No component-level power attribution is attempted.

The optional efficiency model divides SystemEnergyConsumed by WallEnergyEstimate. It requires a matching AdapterEfficiencyLoss difference and checks that the DC energy field times 3.6 approximates input mW. These assumptions need validation on other devices. Direct wall power and cable losses remain unknown.

## Timing

The Rust sampler uses a monotonic clock, skips missed deadlines and breaks change histories at missing values. Cold discovery covers banks, controllers, charger fields and thermal state. The timed loop tracks only the fields in KEYS in main.rs. A change interval measures observed publication behavior or a change in value. It cannot establish the hardware conversion rate.

## References

- [Apple IOKit property reads](https://developer.apple.com/documentation/iokit/1514293-ioregistryentrycreatecfproperty/)
- [Apple IOPowerSources](https://developer.apple.com/documentation/iokit/1523839-iopscopypowersourcesinfo)
- [Linux USB PD field definitions](https://github.com/torvalds/linux/blob/master/include/linux/usb/pd.h)
- Related implementations include [macpow](https://github.com/k06a/macpow), [Stats](https://github.com/exelban/stats), [chargestat](https://github.com/tjdcs/chargestat) and [ytomasch/macwatt](https://github.com/ytomasch/macwatt). This repository is an independent project.

## Advanced providers

The separate hardware.rs module consumes a synchronous native callback from hardware.m. It tracks numeric, changing, missing and zero-only channels separately. Use --discover for the inventory. A question mark marks inferred units. Unmapped scalar types (flt, ioft, si32 and similar) identify encodings only. A device can expose many aliases for the same measurement. Do not sum overlapping power or temperature groups.

See [Hardware validation](docs/Hardware-validation.md) for actual scope, measured results and unresolved channels.

## Unsupported channels

| Channel | Evidence | Decision |
| --- | --- | --- |
| IOReport CPU Energy | Zero under CPU load on two M5 Macs and on a busy M1 | Not a CPU power reading. The Apps tab uses per-process energy instead. |
| IOReport ANE, DRAM | Zero in every scan on the M5 Macs, and not found on the M1 | Not reported. |
| IOHID voltage and current services | No documented rail names or units, some implausible values | Listed as raw values. No rail power is calculated. |
| Electrical ripple | Readings change about once a second | Cannot be measured with these sensors. |

## Per-app counters

| Source | Field | Use |
| --- | --- | --- |
| proc_pid_rusage, RUSAGE_INFO_V6 | ri_energy_nj | Cumulative CPU energy in nanojoules. Readable for processes of the same user. Does not include GPU work. |
| AGX user clients under IOAccelerator | AppUsage, accumulatedGPUTime | Cumulative GPU time in nanoseconds. Readable for all processes. Time is not power. |
| responsibility_get_pid_responsible_for_pid | process ID | Undocumented. Groups helpers under an app. Without it MacWatt groups by app bundle path. |
