#include <stdint.h>
#include <stddef.h>
// All calls run on one serial worker. Missing numbers are NaN.
typedef struct {
    double voltage, current, input, battery, load, packVoltage, packCurrent;
    double updated, external, charging, percent, cycles, temperature, limit;
} Power;
typedef struct {
    double tp, te, tg, gpu, cpu, spread, smc, hid, energy;
} Detail;
int mw_power(Power *out);
void mw_detail(Detail *out);
