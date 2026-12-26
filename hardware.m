#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <math.h>
#include <errno.h>
#include <time.h>
#include <unistd.h>

// AppleSMC user client. Only index lookup (8), key metadata (9) and read bytes (5).
typedef struct {
    uint32_t key;
    uint8_t reserved[24];
    uint32_t size, type;
    uint8_t attr, pad[3], result, status, op;
    uint32_t index;
    uint8_t data[32];
} Message;
_Static_assert(sizeof(Message)==80 && offsetof(Message,data)==48,"unexpected ABI");

// Calls are synchronous. Rust copies the short labels before returning.
typedef void (*Sink)(void *, const char *, const char *, const char *, double);
typedef struct { Sink send; void *ctx; } Output;
static void emit(Output o, NSString *source, NSString *name, NSString *unit, double value) {
    o.send(o.ctx, source.UTF8String, name.UTF8String, unit.UTF8String, value);
}

static BOOL request(io_connect_t port, Message in, Message *out) {
    size_t n = sizeof(*out);
    memset(out, 0, n);
    return IOConnectCallStructMethod(port, 2, &in, sizeof(in), out, &n) == KERN_SUCCESS
        && n == sizeof(*out) && !out->result;
}
static NSString *fourCC(uint32_t word) {
    uint32_t be = htonl(word);
    return [[NSString alloc] initWithBytes:&be length:4 encoding:NSASCIIStringEncoding];
}
static uint32_t integer(const Message *m, int size) {
    uint32_t v = 0;
    for (int i=0; i<size; i++) v = (v << 8) | m->data[i];
    return v;
}
typedef struct { uint32_t key, size, type; } Key;
static NSArray *inventory(io_connect_t port) {
    Message out;
    if (!request(port,(Message){.key=0x234b4559,.size=4,.op=5},&out)) {
        puts("SMC: #KEY unavailable");
        return @[];
    }
    unsigned count = integer(&out,4);
    if (!count || count>16384) { puts("SMC: invalid key count"); return @[]; }
    NSMutableArray *selected = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSSet *battery = [NSSet setWithArray:@[@"B0AV",@"B0AC",@"B0AP",@"B0AT",@"B0CT",
        @"B0DC",@"B0FC",@"B0RM",@"BC1V",@"BC2V",@"BC3V",@"B1AT",@"B2AT",@"VBUS"]];
    unsigned failed=0, duplicates=0;
    for (unsigned i=0; i<count; i++) {
        if (!request(port,(Message){.index=i,.op=8},&out)) { failed++; continue; }
        uint32_t k=out.key;
        if ([seen containsObject:@(k)]) { duplicates++; continue; }
        [seen addObject:@(k)];
        if (!request(port,(Message){.key=k,.op=9},&out)) { failed++; continue; }
        NSString *label=fourCC(k);
        if (!label || ![label length] || [label rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) continue;
        // No arbitrary blobs, strings, IDs, diagnostic buffers or control keys.
        BOOL candidate = [@"TPVI" containsString:[label substringToIndex:1]] || [battery containsObject:label];
        if (!candidate) continue;
        BOOL scalar = (out.size==8 && out.type=='ioft') || (out.size==4 && (out.type=='flt ' || out.type=='si32' || out.type=='ui32'))
                   || (out.size==2 && (out.type=='ui16' || out.type=='si16'));
        Key key={k,scalar ? out.size : 0,out.type};
        [selected addObject:[NSValue valueWithBytes:&key objCType:@encode(Key)]];
    }
    printf("SMC: %u indices, %u lookup errors, %u duplicates, %lu candidates\n",
           count,failed,duplicates,(unsigned long)selected.count);
    return selected;
}
static double readScalar(io_connect_t port, Key k) {
    Message out;
    double v=NAN;
    if (k.size && request(port,(Message){.key=k.key,.size=k.size,.op=5},&out)) {
        if (k.type=='flt ') {
            float f;
            memcpy(&f,out.data,sizeof(f));
            v=f;
        } else {
            // Apple Silicon scalar payloads are little endian. #KEY alone uses BE.
            uint64_t raw=0;
            memcpy(&raw,out.data,k.size);
            if (k.type=='ioft') { v=(int64_t)raw/65536.0; }
            else if (k.type=='si16') v=(int16_t)raw;
            else if (k.type=='si32') v=(int32_t)raw;
            else v=raw;
        }
    }
    return v;
}

// Owned exclusively by the menu bar sampler queue. Never enumerate the keyspace here.
// The fixed order and encodings match app/bridge.rs.
void smc_live(double *values, size_t count, int onBattery) {
    static const Key expected[] = {
        {'VD0R',4,'flt '}, {'ID0R',4,'flt '}, {'PDTR',4,'flt '}, {'PSTR',4,'flt '},
        {'B0AV',2,'ui16'}, {'B0AC',2,'si16'}, {'B0AP',4,'si32'}, {'TB0T',4,'flt '},
        {'BC1V',2,'ui16'}, {'BC2V',2,'ui16'}, {'BC3V',2,'ui16'}
    };
    enum { N = sizeof(expected)/sizeof(expected[0]) };
    static io_connect_t port;
    static BOOL allowed[N];
    static uint64_t retry;
    if (!values || count != N) return;
    for (int i=0;i<N;i++) values[i]=NAN;
    uint64_t now=clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (!port) {
        if (now<retry || geteuid()==0) return;
        retry=now+15000000000ULL;
        io_service_t service=IOServiceGetMatchingService(0,IOServiceMatching("AppleSMC"));
        if (!service) return;
        kern_return_t result=IOServiceOpen(service,mach_task_self(),0,&port);
        IOObjectRelease(service);
        if (result) { port=0; return; }
        for (int i=0;i<N;i++) {
            Message out;
            Key k=expected[i];
            allowed[i]=request(port,(Message){.key=k.key,.op=9},&out)
                && out.size==k.size && out.type==k.type;
        }
    }
    BOOL failed=NO;
    for (int i=0;i<N;i++) {
        // Keep PDTR as a transition check, but skip adapter V/I on battery.
        if (!allowed[i] || (onBattery && i < 2)) continue;
        values[i]=readScalar(port,expected[i]);
        if (!isfinite(values[i])) failed=YES;
    }
    if (failed || (!allowed[2] && !allowed[3])) {
        IOServiceClose(port);
        port=0;
        retry=now+5000000000ULL;
    }
}

static void readKeys(Output o, io_connect_t port, NSArray *keys) {
    for (NSValue *entry in keys) {
        Key k;
        [entry getValue:&k size:sizeof(k)];
        double v=readScalar(port,k);
        emit(o,@"SMC",fourCC(k.key),fourCC(k.type) ?: @"unknown",v);
    }
}

typedef struct {
    CFTypeRef (*create)(CFAllocatorRef);
    int (*match)(CFTypeRef,CFDictionaryRef);
    CFArrayRef (*services)(CFTypeRef);
    CFTypeRef (*event)(CFTypeRef,int64_t,int32_t,int64_t);
    double (*value)(CFTypeRef,int32_t);
    CFTypeRef (*property)(CFTypeRef,CFStringRef);
} Hid;
static void readHid(Output o, Hid h, NSArray *services, int usage) {
    int t=usage==5 ? 15 : 25;
    NSString *group=usage==5 ? @"HID-T" : usage==3 ? @"HID-V" : @"HID-I";
    int i=0;
    for (id item in services) {
        CFTypeRef s=(__bridge CFTypeRef)item;
        NSString *name=CFBridgingRelease(h.property(s,CFSTR("Product")));
        if (![name isKindOfClass:NSString.class] ||
            !([name hasPrefix:@"PMU "] || [name hasPrefix:@"PMU2 "] ||
              [name isEqual:@"gas gauge battery"] || [name isEqual:@"als-temp"] ||
              [name isEqual:@"NAND CH0 temp"])) name=@"sensor";
        CFTypeRef e=h.event(s,t,0,0);
        double v=e ? h.value(e,t<<16) : NAN;
        if(e) CFRelease(e);
        emit(o,group,[NSString stringWithFormat:@"%02d %@",i++,name],usage==5 ? @"C?" : @"raw",v);
    }
}

typedef struct {
    CFDictionaryRef (*list)(CFStringRef,CFStringRef,uint64_t,uint64_t,uint64_t);
    CFTypeRef (*subscribe)(void*,CFMutableDictionaryRef,CFMutableDictionaryRef*,uint64_t,void*);
    CFDictionaryRef (*sample)(CFTypeRef,CFMutableDictionaryRef,void*);
    CFDictionaryRef (*delta)(CFDictionaryRef,CFDictionaryRef,void*);
    int64_t (*simple)(CFDictionaryRef,int*);
    int (*states)(CFDictionaryRef);
    uint64_t (*ticks)(CFDictionaryRef,int);
    CFStringRef (*unit)(CFDictionaryRef);
    int (*buckets)(CFDictionaryRef);
    int (*hits)(CFDictionaryRef,int);
    uint8_t (*format)(CFDictionaryRef);
} Report;

static void parseRows(Output o, Report r, NSString *group, NSDictionary *delta, double seconds) {
    unsigned index=0;
    for (NSDictionary *row in delta[@"IOReportChannels"]) {
        NSArray *legend=row[@"LegendChannel"];
        NSString *sub=row[@"IOReportSubGroupName"] ?: @"";
        NSString *name=[NSString stringWithFormat:@"%03u %@ %@",index++,sub,
            legend.count>2 ? legend[2] : @"unnamed"];
        CFDictionaryRef ref=(__bridge CFDictionaryRef)row;
        int format=r.format ? r.format(ref) : -1;
        double v=NAN;
        NSString *unit=@"unsupported";
        if(format==1 && r.simple) {
            int64_t raw=r.simple(ref,NULL);
            if(raw!=INT64_MIN) v=raw;
            unit=@"raw delta";
            if([group isEqual:@"Energy Model"]) {
                NSString *label=row[@"IOReportChannelUnit"];
                if (![label isKindOfClass:NSString.class] && r.unit) label=(__bridge NSString *)r.unit(ref);
                if([label isKindOfClass:NSString.class] && label.length) unit=label;
                v=(v>=0 && seconds>0) ? v/seconds : NAN;
            }
        } else if(format==2 && r.states && r.ticks) {
            int n=r.states(ref);
            if(n>0 && n<=1024) {
                v=0;
                for(int j=0;j<n;j++){
                    uint64_t ticks=r.ticks(ref,j);
                    if(ticks>INT64_MAX){v=NAN;break;}
                    v+=ticks;
                }
                unit=@"residency ticks";
            }
        } else if(format==3 && r.buckets && r.hits) {
            int n=r.buckets(ref);
            if(n>0 && n<=4096){
                v=0;
                for(int j=0;j<n;j++){
                    int hits=r.hits(ref,j);
                    if(hits<0){v=NAN;break;}
                    v+=hits;
                }
                unit=@"histogram hits";
            }
        }
        emit(o,group,name,unit,v);
    }
}

// One bounded session. Retain subscriptions, clients and previous snapshots
// across samples, but drain temporary Foundation objects on each round.
void hardware_scan(unsigned rounds, unsigned ms, Sink send, void *ctx) {
 @autoreleasepool {
    if (!send || !rounds || rounds>120 || ms<100 || ms>5000 || geteuid()==0) return;
    Output o={send,ctx};
    io_service_t s=IOServiceGetMatchingService(0,IOServiceMatching("AppleSMC"));
    io_connect_t port=0;
    kern_return_t kr=s ? IOServiceOpen(s,mach_task_self(),0,&port) : kIOReturnNotFound;
    if(s) IOObjectRelease(s);
    if(kr) printf("SMC unavailable 0x%x\n",kr);
    NSArray *keys=kr ? @[] : inventory(port);

    Hid h={dlsym(RTLD_DEFAULT,"IOHIDEventSystemClientCreate"),
           dlsym(RTLD_DEFAULT,"IOHIDEventSystemClientSetMatching"),
           dlsym(RTLD_DEFAULT,"IOHIDEventSystemClientCopyServices"),
           dlsym(RTLD_DEFAULT,"IOHIDServiceClientCopyEvent"),
           dlsym(RTLD_DEFAULT,"IOHIDEventGetFloatValue"),
           dlsym(RTLD_DEFAULT,"IOHIDServiceClientCopyProperty")};
    int usages[]={5,3,2};
    CFTypeRef clients[3]={0};
    NSArray *services[3]={nil};
    if(h.create && h.match && h.services && h.event && h.value && h.property){
        for(int i=0;i<3;i++){
            clients[i]=h.create(NULL);
            if(!clients[i])continue;
            NSDictionary *m=@{@"PrimaryUsagePage":@(i==0?65280:65288),@"PrimaryUsage":@(usages[i])};
            h.match(clients[i],(__bridge CFDictionaryRef)m);
            services[i]=CFBridgingRelease(h.services(clients[i]));
            printf("HID usage %d: %lu services\n",usages[i],(unsigned long)services[i].count);
        }
    } else puts("HID API unavailable");

    void *lib=dlopen("/usr/lib/libIOReport.dylib",RTLD_LAZY);
    Report r={0};
    if(lib) r=(Report){dlsym(lib,"IOReportCopyChannelsInGroup"),
        dlsym(lib,"IOReportCreateSubscription"),dlsym(lib,"IOReportCreateSamples"),
        dlsym(lib,"IOReportCreateSamplesDelta"),dlsym(lib,"IOReportSimpleGetIntegerValue"),
        dlsym(lib,"IOReportStateGetCount"),dlsym(lib,"IOReportStateGetResidency"),
        dlsym(lib,"IOReportChannelGetUnitLabel"),
        dlsym(lib,"IOReportHistogramGetBucketCount"),dlsym(lib,"IOReportHistogramGetBucketHits"),
        dlsym(lib,"IOReportChannelGetFormat")};
    NSArray *groups=@[@"Energy Model",@"CPU Stats",@"GPU Stats"];
    CFTypeRef subs[3]={0};
    CFMutableDictionaryRef active[3]={0};
    NSDictionary *last[3]={nil};
    double times[3]={0};
    if(r.list && r.subscribe && r.sample && r.delta){
        for(int i=0;i<3;i++){
            NSMutableDictionary *d=[CFBridgingRelease(r.list((__bridge CFStringRef)groups[i],NULL,0,0,0)) mutableCopy];
            if(d)subs[i]=r.subscribe(NULL,(__bridge CFMutableDictionaryRef)d,&active[i],0,NULL);
            printf("%s: %lu listed, %s\n",[groups[i] UTF8String],
                   (unsigned long)[d[@"IOReportChannels"] count],subs[i]&&active[i]?"subscribed":"unavailable");
        }
    } else puts("IOReport API unavailable");
    fflush(stdout);
    for(unsigned step=0;step<=rounds;step++) @autoreleasepool {
        if(step) {
            struct timespec pause={.tv_sec=ms/1000,.tv_nsec=(ms%1000)*1000000L};
            while(nanosleep(&pause,&pause)==-1 && errno==EINTR) {}
        }
        for(int i=0;i<3;i++){
            if(!subs[i] || !active[i])continue;
            // About 2% of energy reads repeat the value of the previous read, however old it is.
            // Two extra reads keep that value recent, so a repeat costs milliseconds, not seconds.
            for(int extra=0;i==0 && extra<2;extra++){
                CFTypeRef unused=r.sample(subs[i],active[i],NULL);
                if(unused)CFRelease(unused);
                usleep(10000);
            }
            NSDictionary *now=CFBridgingRelease(r.sample(subs[i],active[i],NULL));
            double t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1e9;
            if(last[i] && now){
                NSDictionary *delta=CFBridgingRelease(r.delta((__bridge CFDictionaryRef)last[i],
                    (__bridge CFDictionaryRef)now,NULL));
                parseRows(o,r,groups[i],delta,t-times[i]);
            }
            last[i]=now;
            times[i]=t;
        }
        if(!step)continue;
        readKeys(o,port,keys);
        for(int i=0;i<3;i++)readHid(o,h,services[i],usages[i]);
        emit(o,@"end",@"round",@"",0);
    }
    for(int i=0;i<3;i++){
        if(subs[i])CFRelease(subs[i]);
        if(active[i])CFRelease(active[i]);
        services[i]=nil;
        if(clients[i])CFRelease(clients[i]);
    }
    if(lib)dlclose(lib);
    if(port)IOServiceClose(port);
 }
}
