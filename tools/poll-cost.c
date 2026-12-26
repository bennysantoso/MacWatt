// Measures what MacWatt's sensor polling costs the whole system.
// One Eco poll is too small to see, so polling runs hundreds of times faster in
// alternating blocks and the difference is scaled back. Read-only.
#include <CoreGraphics/CoreGraphics.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <math.h>
#include <notify.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#include "../app/Bridge.h"

void smc_live(double *values, size_t count, int onBattery);
int external_state(void);

enum { LEVELS = 3 };
static const double RATE[LEVELS] = {0, 50, 200}; // Polls per second. Eco is 0.2.
static const double ECO = 0.2;
static volatile sig_atomic_t stopped;
static void stop(int s) { (void)s; stopped = 1; }

static double awake(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }     // Pauses in sleep
static double elapsed(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9; } // Includes sleep
static double energy(void) {
    struct rusage_info_v6 r;
    return proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&r) ? NAN : r.ri_energy_nj / 1e9;
}
static uint64_t lowPower(void) {
    static int token = -1;
    uint64_t state = 0;
    if (token < 0) notify_register_check("com.apple.system.lowpowermode", &token);
    notify_get_state(token, &state);
    return state;
}

typedef struct { double system, own, rate; int samples, failures, external, asleep, slept; uint64_t low; } Block;

// Settle for a tenth of the block, then sample system power once per second in every block.
static Block run(int level, double seconds) {
    Block b = {0};
    Power frame;
    int have = 0, polls = 0;
    double start = awake(), settle = start + seconds / 10, end = start + seconds, sleepBase = elapsed() - start;
    double nextPoll = start, nextSample = settle, e0 = NAN, t0 = 0;
    b.external = external_state();
    b.low = lowPower();
    b.asleep = CGDisplayIsAsleep(CGMainDisplayID());
    for (double now = start; now < end && !stopped; now = awake()) {
        if (now >= settle && !t0) { t0 = now; e0 = energy(); polls = 0; }
        if (now >= nextSample) {
            double v[11];
            smc_live(v, 11, b.external == 0);
            if (v[3] > 0.01 && v[3] < 300) { b.system += v[3]; b.samples++; }
            nextSample += 1;
        }
        if (RATE[level] > 0 && now >= nextPoll) {
            // Eco alternates a live update with a full snapshot, because metadata lasts 10 seconds.
            if (!(have && mw_live_update(&frame) == 1)) { if (mw_power(&frame) != 1 || frame.smc != 1) b.failures++; have = 1; }
            else have = 0;
            polls++;
            nextPoll = fmax(nextPoll + 1 / RATE[level], now);
        }
        double next = fmin(end, nextSample);
        if (!t0) next = fmin(next, settle);
        if (RATE[level] > 0) next = fmin(next, nextPoll);
        double wait = next - awake();
        if (wait > 0) usleep((useconds_t)(wait * 1e6));
    }
    double dt = awake() - t0;
    b.system = b.samples ? b.system / b.samples : NAN;
    b.own = (energy() - e0) / dt;
    b.rate = polls / dt;
    b.slept = elapsed() - awake() - sleepBase > 0.5;
    if (b.external != external_state() || b.low != lowPower() || b.asleep != (int)CGDisplayIsAsleep(CGMainDisplayID())) b.external = -1;
    return b;
}

static int ascending(const void *a, const void *b) { double x = *(double *)a, y = *(double *)b; return (x > y) - (x < y); }

int main(int argc, char **argv) {
    double minutes = argc > 1 ? atof(argv[1]) : 90, block = argc > 2 ? atof(argv[2]) : 30;
    FILE *csv = argc > 3 ? fopen(argv[3], "w") : NULL;
    if (!csv || minutes <= 0 || block < 4) { fputs("Usage: poll-cost minutes block-seconds output.csv\n", stderr); return 2; }
    signal(SIGTERM, stop); signal(SIGINT, stop); signal(SIGHUP, SIG_IGN);
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0); // Same class as the app's sampler
    static const int ORDER[6][LEVELS] = {{0,1,2},{2,1,0},{1,2,0},{0,2,1},{2,0,1},{1,0,2}};
    int cycles = (int)ceil(minutes * 60 / (block * LEVELS)), used = 0, skipped = 0;
    double *delta[LEVELS], own[LEVELS] = {0}, rate[LEVELS] = {0};
    for (int l = 0; l < LEVELS; l++) delta[l] = calloc(cycles, sizeof(double));
    fputs("cycle,time,level,rate,system_w,own_w,samples,failures,source,low_power,display_asleep,slept\n", csv);
    for (int c = 0; c < cycles && !stopped; c++) {
        Block b[LEVELS];
        int valid = 1;
        for (int i = 0; i < LEVELS && !stopped; i++) {
            int l = ORDER[c % 6][i];
            b[l] = run(l, block);
            fprintf(csv, "%d,%ld,%d,%.2f,%.4f,%.6f,%d,%d,%d,%llu,%d,%d\n", c, time(NULL), l, b[l].rate, b[l].system, b[l].own,
                    b[l].samples, b[l].failures, b[l].external, b[l].low, b[l].asleep, b[l].slept);
            fflush(csv);
        }
        if (stopped) break;
        for (int l = 0; l < LEVELS; l++)
            if (b[l].slept || b[l].external < 0 || !b[l].samples || b[l].failures || b[l].external != b[0].external
                || b[l].low != b[0].low || b[l].asleep != b[0].asleep) valid = 0;
        if (!valid) skipped++;
        else {
            for (int l = 0; l < LEVELS; l++) {
                delta[l][used] = b[l].system - b[0].system;
                own[l] += b[l].own - b[0].own;
                rate[l] += b[l].rate;
            }
            used++;
        }
        Power p;
        if (mw_power(&p) == 1 && p.external == 0 && p.percent < 20) { puts("Stopped early: battery below 20%."); break; }
    }
    fclose(csv);
    printf("Cycles used %d, skipped %d\n", used, skipped);
    if (used < 2) { puts("Not enough valid cycles for a result."); return 1; }
    for (int l = 1; l < LEVELS; l++) {
        // Unrelated activity adds spikes of several watts, so use the median and its rank-based 95% range.
        double mean = 0, r = rate[l] / used, k = ECO / r * 1000, cpu = own[l] / used;
        for (int i = 0; i < used; i++) mean += delta[l][i] / used;
        qsort(delta[l], used, sizeof(double), ascending);
        double median = (delta[l][(used - 1) / 2] + delta[l][used / 2]) / 2;
        int rank = (int)fmax(0, floor((used - 1.96 * sqrt(used)) / 2));
        double low = delta[l][rank], high = delta[l][used - 1 - rank];
        printf("%.0f polls/s: system median %+.0f mW, 95%% range %+.0f to %+.0f, mean %+.0f. Own CPU %+.0f mW\n",
               r, median * 1000, low * 1000, high * 1000, mean * 1000, cpu * 1000);
        printf("  Scaled to Eco: system %.3f mW, range %.3f to %.3f. Own CPU %.3f mW, outside it %.3f mW\n",
               median * k, low * k, high * k, cpu * k, (median - cpu) * k);
    }
    if (used < 10) puts("Fewer than 10 cycles. Treat these ranges as a trial only.");
    puts("Both rates should give similar Eco values. If not, the scaling does not hold.");
    puts("The app's own CPU cost is higher than here, because it also starts cold and draws the menu bar.");
    puts("Add the cost outside own CPU to the app's measured energy. Waking an idle CPU may be underestimated.");
    return 0;
}
