#include <stdint.h>
#include <stddef.h>
// Power and detail each run on a dedicated serial queue. Missing numbers are NaN.
typedef struct {
    double voltage, current, input, battery, load, packVoltage, packCurrent;
    double updated, external, charging, percent, cycles, temperature, limit;
    double smc, bank1, bank2, bank3, remainingSeconds, designMAh, rawMaxMAh, nominalVoltage;
} Power;
typedef struct {
    double tp, te, tg, gpu, cpu, spread, smc, hid, energy;
} Detail;
int mw_power(Power *out);
void mw_detail(Detail *out);
// Requires a previous valid live frame. Returns zero to request a full snapshot.
int mw_live_update(Power *frame);
int mw_usage(double *out); // CPU seconds, RSS and footprint in MiB, idle and interrupt wakeups
