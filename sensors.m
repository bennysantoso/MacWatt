#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#include <stdint.h>
#include <time.h>
#define printLine(...) puts([[NSString stringWithFormat:__VA_ARGS__] UTF8String])
static io_service_t service, pack;
static id prop(NSString *key) {
 return CFBridgingRelease(IORegistryEntryCreateCFProperty(service,(__bridge CFStringRef)key,kCFAllocatorDefault,0));
}
static int64_t num(id n) {
 return [n isKindOfClass:NSNumber.class] ? [n longLongValue] : INT64_MIN;
}
void close_sensor(void){if(service) IOObjectRelease(service);service=0;if(pack) IOObjectRelease(pack);pack=0;}
int sample(int64_t *out, size_t len) {
 if (!out || len != 19) return 0;
 @autoreleasepool {
 if(!service) service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSmartBattery"));
 if(!service)return 0;
 NSDictionary *p=prop(@"PowerTelemetryData");
 if(![p isKindOfClass:NSDictionary.class]){close_sensor();return 0;}
 int i=0;
 for(NSString *key in @[@"SystemVoltageIn",@"SystemCurrentIn",@"SystemPowerIn",@"BatteryPower",@"SystemLoad",@"SystemPowerInAccumulatorCount",@"AdapterEfficiencyLoss",@"PowerTelemetryErrorCount"])
 out[i++]=num(p[key]);
 for(NSString *key in @[@"Voltage",@"InstantAmperage",@"UpdateTime",@"ExternalConnected",@"IsCharging",@"CurrentCapacity",@"CycleCount"])
 out[i++]=num(prop(key));
 if(!pack) pack=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSmartBatteryPack"));
 NSDictionary *b=pack?CFBridgingRelease(IORegistryEntryCreateCFProperty(pack,CFSTR("BatteryData"),0,0)):nil;
 if(![b isKindOfClass:NSDictionary.class])b=nil;
 for(NSString *key in @[@"Temperature",@"DesignCapacity",@"AppleRawMaxCapacity"])out[i++]=num(b[key]);
 out[i++]=num(b[@"LifetimeData"][@"UpdateTime"]);
 return 1;
 }}
static id field(io_service_t s, NSString *key) {
    return CFBridgingRelease(IORegistryEntryCreateCFProperty(s, (__bridge CFStringRef)key, NULL, 0));
}

// Cold path. Never serialize the registry or print entire dictionaries.
static void inspect_nodes(void) {
    const BOOL onAC = num(prop(@"ExternalConnected")) == 1;
    for (NSString *kind in @[@"AppleSmartBatteryBank", @"AppleSmartBatteryCell",
                             @"AppleChargerData", @"IOPortFeaturePowerSource"]) {
        if (!onAC && ([kind isEqual:@"AppleChargerData"] || [kind isEqual:@"IOPortFeaturePowerSource"])) continue;
        io_iterator_t iterator = 0;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching(kind.UTF8String), &iterator) != KERN_SUCCESS) continue;
        io_service_t node;
        int count = 0;
        int64_t low = INT64_MAX, high = 0, sum = 0;
        BOOL valid = YES;
        while ((node = IOIteratorNext(iterator))) {
            if ([kind isEqual:@"AppleSmartBatteryBank"]) {
                id data = field(node, @"BatteryData");
                int64_t mv = num(data[@"CellVoltage"]);
                if (mv > 0 && mv < 10000) {
                    printLine(@"bank %@ voltage %lld mV",field(node, @"BankID"),mv);
                    low = MIN(low,mv);
                    high = MAX(high,mv);
                    sum += mv;
                    count++;
                } else valid = NO;
            } else if ([kind isEqual:@"AppleSmartBatteryCell"]) {
                id cell = field(node, @"CellData");
                printLine(@"bank %@ cell %@ current (candidate mA) %@ disconnect %@",
                    field(node, @"BankID"),field(node, @"CellID"),
                    cell[@"CellCurrent"] ?: @"unavailable",cell[@"CellDisconnect"] ?: @"unavailable");
            } else if ([kind isEqual:@"AppleChargerData"]) {
                id data = field(node, @"ChargerData");
                for (NSString *key in @[@"NotChargingReason", @"SlowChargingReason",
                      @"ChargerInhibitReason", @"ChargerResetCounter", @"ChargingVoltage",
                      @"ChargingCurrent", @"TimeChargingThermallyLimited"])
                    if (data[key]) printLine(@"%@ raw %@",key,data[key]);
            } else {
                id w = field(node, @"WinningPowerSourceOption");
                if (w) printLine(@"winning option %@ mV %@ mA %@ mW",
                    w[@"Voltage (mV)"], w[@"Max Current (mA)"], w[@"Max Power (mW)"]);
            }
            IOObjectRelease(node);
        }
        IOObjectRelease(iterator);
        int64_t packMV = num(prop(@"Voltage"));
        if (valid && count > 1 && packMV > 0 && llabs(sum-packMV) <= 25)
            printf("bank spread %lld mV, sum minus pack %lld mV\n", high-low, sum-packMV);
    }
    NSDictionary *p = prop(@"PowerTelemetryData");
    int64_t dc = num(p[@"SystemEnergyConsumed"]), wall = num(p[@"WallEnergyEstimate"]);
    int64_t loss = num(p[@"AdapterEfficiencyLoss"]), mw = num(p[@"SystemPowerIn"]);
    if (num(prop(@"ExternalConnected")) == 1 && dc > 0 && wall >= dc &&
        wall-dc == loss && mw > 0 && fabs(dc*3.6-mw) <= mw*0.01)
        printf("experimental model efficiency %.2f%%, implied loss %.3f W\n",
               100.0*dc/wall, mw*0.001*loss/dc);
}

void discover(void){
 @autoreleasepool {
 if(!service)return;
 inspect_nodes();
 if(num(prop(@"ExternalConnected"))==1){
 NSDictionary *a=prop(@"AdapterDetails");
 for(NSString *k in @[@"Watts",@"AdapterVoltage",@"Current",@"UsbHvcHvcIndex"]) if(a[k]) printLine(@"%@ %lld",k,num(a[k]));
 int64_t selected=num(a[@"UsbHvcHvcIndex"]), selectedMV=0, selectedMA=0;
 NSArray *menu=a[@"UsbHvcMenu"];
 if([menu isKindOfClass:NSArray.class]) for(NSDictionary *m in menu) {
   if(![m isKindOfClass:NSDictionary.class]) continue;
   int64_t index=num(m[@"Index"]), mv=num(m[@"MaxVoltage"]), ma=num(m[@"MaxCurrent"]);
   if(index<0 || mv<=0 || ma<=0) continue;
   if(index==selected){selectedMV=mv; selectedMA=ma;}
   printf("menu %lld %lld mV %lld mA%s\n",index,mv,ma,index==selected?" [macOS selection]":"");
 }
 for(NSDictionary *c in prop(@"PortControllerInfo")){
 int n=(int)num(c[@"PortControllerNPDOs"]);
 NSArray *words=c[@"PortControllerPortPDO"];
 if(!c[@"PortControllerActiveContractRdo"] || n<0 || n>13 || ![words isKindOfClass:NSArray.class] || n>words.count)continue;
 unsigned r=(unsigned)num(c[@"PortControllerActiveContractRdo"]);
 printf("controller RDO %08x PDO count %d\n",r,n);
 for(int i=0;i<n && i<words.count && i<13;i++){
 unsigned w=(unsigned)num(words[i]);
 if(w && !(w>>30)){
 printf("  fixed #%d %u mV %u mA",i+1,((w>>10)&1023)*50,(w&1023)*10);
 if(r && ((r>>28)&15)==i+1){
   unsigned op=((r>>10)&1023)*10;
   const char *match=selectedMV==0 ? "no selection to compare" :
       (selectedMV==((w>>10)&1023)*50 && selectedMA==op) ?
       "matches macOS selection" : "different from selection; possibly cached";
   printf(" RDO operating %u mA [%s]",op,match);
 }
 puts("");
 }else printf("  unsupported PDO #%d\n",i+1);
 }
 puts("");
 }
 NSDictionary *d=CFBridgingRelease(IOPSCopyExternalPowerAdapterDetails());
 for(NSString *k in @[@"Watts",@"AdapterVoltage",@"Current"]) if(d[k]) printLine(@"IOPS %@ %lld",k,num(d[k]));
 }
 CFTypeRef info=IOPSCopyPowerSourcesInfo();
 if(info){
 NSArray *list=CFBridgingRelease(IOPSCopyPowerSourcesList(info));
 for(id s in list){
 NSDictionary *ps=(__bridge NSDictionary*)IOPSGetPowerSourceDescription(info,(__bridge CFTypeRef)s);
 for(NSString *k in @[@"Current Capacity",@"Is Charging",@"Voltage",@"Current",@"BatteryHealth",@"BatteryHealthCondition",@"Max Capacity"])
 if(ps[k]) printLine(@"IOPS %@ %@",k,ps[k]);
 }
 CFRelease(info);}
 printf("thermalState=%ld\n",(long)NSProcessInfo.processInfo.thermalState);
 fflush(stdout);
 }}
#include <sys/resource.h>
double cpu_seconds(void){
 struct rusage r;
 if(getrusage(RUSAGE_SELF,&r)) return -1;
 return r.ru_utime.tv_sec+r.ru_stime.tv_sec+(r.ru_utime.tv_usec+r.ru_stime.tv_usec)*1e-6;
}

// The selected adapter profile is a ceiling, not a live power reading.
double adapter_limit(double *nominal) {
    *nominal = NAN;
    @autoreleasepool {
        if (!service || num(prop(@"ExternalConnected")) != 1) return NAN;
        NSDictionary *adapter = prop(@"AdapterDetails");
        if (![adapter isKindOfClass:NSDictionary.class]) return NAN;
        int64_t index = num(adapter[@"UsbHvcHvcIndex"]);
        NSArray *menu = adapter[@"UsbHvcMenu"];
        if (index < 0 || index >= 255 || ![menu isKindOfClass:NSArray.class]) return NAN;
        for (NSDictionary *entry in menu) {
            if (![entry isKindOfClass:NSDictionary.class] || num(entry[@"Index"]) != index) continue;
            int64_t mv = num(entry[@"MaxVoltage"]), ma = num(entry[@"MaxCurrent"]);
            if (mv >= 4000 && mv <= 50000 && ma > 0 && ma <= 5000) {
                *nominal = mv / 1000.0;
                return mv * ma / 1e6;
            }
        }
        return NAN;
    }
}

// Lightweight source check for the menu bar between full snapshots.
int external_state(void) {
 @autoreleasepool {
  io_service_t battery=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSmartBattery"));
  if (!battery) return -1;
  int64_t state=num(field(battery, @"ExternalConnected"));
  IOObjectRelease(battery);
  return state==0 || state==1 ? (int)state : -1;
 }
}

// Aggregate process counters for the opt-in benchmark only.
#include <libproc.h>
int mw_usage(double *out) {
    struct rusage_info_v0 info = {0};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V0, (rusage_info_t *)&info)) return 0;
    out[0] = cpu_seconds();
    out[1] = info.ri_resident_size / 1048576.0;
    out[2] = info.ri_phys_footprint / 1048576.0;
    out[3] = info.ri_pkg_idle_wkups;
    out[4] = info.ri_interrupt_wkups;
    return 1;
}
