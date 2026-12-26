// Repeats the same CPU and GPU loads with cooling in between and logs temperature
// groups, clock, work rate and thermal state. Read-only apart from the load itself.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/resource.h>
#include "../app/Bridge.h"

enum { IDLE, CPU, GPU };
static const char *NAME[] = {"idle", "cpu", "gpu"};
static atomic_int phase;
static atomic_ulong work;
static volatile sig_atomic_t stopped;
static void stop(int s) { (void)s; stopped = 1; }
static double awake(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

static void *cpuWorker(void *unused) {
    volatile double x = 1;
    while (1) {
        if (phase != CPU) { usleep(20000); continue; }
        for (int i = 0; i < 1000000; i++) x = sin(x) + 1;
        work++;
    }
    return unused;
}

static void *gpuWorker(void *setup) {
    void (^batch)(void) = (__bridge void (^)(void))setup;
    while (1) {
        if (phase != GPU) { usleep(20000); continue; }
        @autoreleasepool { batch(); }
        work++;
    }
    return NULL;
}

typedef struct { double cpuTime, pTime, pCycles, joules; } Usage;
static Usage usage(void) {
    struct rusage_info_v6 r = {0};
    mach_timebase_info_data_t t;
    mach_timebase_info(&t);
    proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&r);
    double s = (double)t.numer / t.denom / 1e9;
    return (Usage){(r.ri_user_time + r.ri_system_time) * s, (r.ri_user_ptime + r.ri_system_ptime) * s, r.ri_pcycles, r.ri_energy_nj / 1e9};
}

int main(int argc, char **argv) {
    int rounds = argc > 1 ? atoi(argv[1]) : 0, load = argc > 2 ? atoi(argv[2]) : 0, cool = argc > 3 ? atoi(argv[3]) : 0;
    FILE *csv = argc > 4 ? fopen(argv[4], "w") : NULL;
    if (!csv || rounds < 1 || load < 10 || cool < 5) { fputs("Usage: heat-test rounds load-seconds cool-seconds output.csv\n", stderr); return 2; }
    signal(SIGTERM, stop); signal(SIGINT, stop); signal(SIGHUP, SIG_IGN);

    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLBuffer> buffer = [device newBufferWithLength:4 << 18 options:MTLResourceStorageModePrivate];
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void burn(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
        "float x = float(i); for (uint n = 0; n < 1500; n++) x = fma(sin(x), 1.5f, 0.5f); o[i] = x; }" options:nil error:nil];
    id<MTLFunction> function = [library newFunctionWithName:@"burn"];
    id<MTLComputePipelineState> pipeline = function ? [device newComputePipelineStateWithFunction:function error:nil] : nil;
    if (!queue || !buffer || !pipeline) { fputs("Metal GPU is unavailable.\n", stderr); return 1; }
    void (^batch)(void) = ^{
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
        [encoder setComputePipelineState:pipeline];
        [encoder setBuffer:buffer offset:0 atIndex:0];
        [encoder dispatchThreads:MTLSizeMake(1 << 18, 1, 1) threadsPerThreadgroup:MTLSizeMake(pipeline.maxTotalThreadsPerThreadgroup, 1, 1)];
        [encoder endEncoding];
        [command commit];
        [command waitUntilCompleted];
    };
    pthread_t thread;
    for (NSUInteger i = 0; i < NSProcessInfo.processInfo.activeProcessorCount; i++) pthread_create(&thread, NULL, cpuWorker, NULL);
    pthread_create(&thread, NULL, gpuWorker, (void *)CFBridgingRetain(batch));

    fputs("time,round,phase,second,tp,te,tg,gpu_w,system_w,own_cpu_w,p_clock_ghz,cpu_cores,work_rate,thermal_state,low_power,pack_c,external,percent\n", csv);
    fputs("Mean of the last part of each phase. Work compares its last part with its first sample.\n", stderr);
    const int PLAN[] = {CPU, IDLE, GPU, IDLE};
    for (int step = 0; step <= rounds * 4 && !stopped; step++) {
        int kind = step ? PLAN[(step - 1) % 4] : IDLE, round = step ? (step - 1) / 4 + 1 : 0, seconds = kind ? load : cool;
        double start = awake(), sum[8] = {0}, firstRate = NAN, last = start, next = start;
        int count = 0, hottest = 0;
        Usage before = usage();
        unsigned long done = work;
        phase = kind;
        while (!stopped && awake() - start < seconds) {
            next = fmin(start + seconds, next + 10);
            while (!stopped && awake() < next) usleep(100000);
            Usage now = usage();
            double t = awake(), dt = t - last;
            unsigned long total = work;
            Power p;
            Detail d;
            if (mw_power(&p) != 1) memset(&p, 0, sizeof p), p.load = NAN;
            mw_detail(&d);
            int state = (int)NSProcessInfo.processInfo.thermalState;
            double pTime = now.pTime - before.pTime, rate = (total - done) / dt;
            double clock = kind == CPU && pTime > 0 ? (now.pCycles - before.pCycles) / pTime / 1e9 : NAN;
            double row[8] = {d.tp, d.te, d.tg, p.smc == 1 ? p.load : NAN, (now.joules - before.joules) / dt, clock, rate, d.gpu};
            fprintf(csv, "%ld,%d,%s,%.0f,%.2f,%.2f,%.2f,%.3f,%.3f,%.3f,%.3f,%.2f,%.2f,%d,%d,%.2f,%.0f,%.0f\n", time(NULL), round, NAME[kind], t - start,
                    d.tp, d.te, d.tg, d.gpu, row[3], row[4], clock, (now.cpuTime - before.cpuTime) / dt, rate, state,
                    NSProcessInfo.processInfo.lowPowerModeEnabled, p.temperature, p.external, p.percent);
            fflush(csv);
            if (isnan(firstRate)) firstRate = rate;
            if (t - start > seconds - fmin(60, seconds / 2.0)) { for (int i = 0; i < 8; i++) sum[i] += row[i]; count++; }
            if (state > hottest) hottest = state;
            before = usage(); done = work; last = awake();
            if (state >= NSProcessInfoThermalStateCritical) { fputs("Stopped: thermal state is critical.\n", stderr); stopped = 1; }
            if (p.external != 1) { fputs("Stopped: no adapter.\n", stderr); stopped = 1; }
        }
        phase = IDLE;
        if (count) fprintf(stderr, "%d %-4s Tp %.1f Te %.1f Tg %.1f C | system %.1f W, own CPU %.1f W, GPU %.1f W | P clock %.2f GHz | work %.1f/s (%+.1f%%) | thermal state %d\n",
                           round, NAME[kind], sum[0] / count, sum[1] / count, sum[2] / count, sum[3] / count, sum[4] / count, sum[7] / count,
                           sum[5] / count, sum[6] / count, kind ? (sum[6] / count / firstRate - 1) * 100 : 0, hottest);
    }
    fclose(csv);
    return stopped;
}
