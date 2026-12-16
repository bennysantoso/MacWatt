#!/bin/sh
set -eu
if [ "$(id -u)" = 0 ]; then echo "Run as a normal user, without sudo."; exit 1; fi
umask 077
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
/usr/bin/clang -fobjc-arc -framework Foundation -framework IOKit -x objective-c -o "$dir/check" - <<'SOURCE'
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <math.h>
#include <unistd.h>

// AppleSMC user client. Only key metadata (9) and read bytes (5).
typedef struct {
    uint32_t key;
    uint8_t reserved[24];
    uint32_t size, type;
    uint8_t attr, pad[3], result, status, op;
    uint32_t index;
    uint8_t data[32];
} Message;
_Static_assert(sizeof(Message)==80 && offsetof(Message,data)==48,"unexpected ABI");

static void smc(void) {
    io_service_t service=IOServiceGetMatchingService(0,IOServiceMatching("AppleSMC"));
    if(!service){puts("AppleSMC: no service");return;}
    io_connect_t port=0;
    kern_return_t kr=IOServiceOpen(service,mach_task_self(),0,&port);
    IOObjectRelease(service);
    if(kr){printf("AppleSMC: open failed 0x%08x\n",kr);return;}
    puts("AppleSMC: open OK");
    const uint32_t keys[]={0x234b4559,0x42304156,0x50535452};
    const char *names[]={"#KEY","B0AV","PSTR"};
    for(int i=0;i<3;i++){
        Message in={.key=keys[i],.op=9},out={0};
        size_t n=sizeof(out);
        kr=IOConnectCallStructMethod(port,2,&in,sizeof(in),&out,&n);
        if(kr||n!=sizeof(out)||out.result||!out.size||out.size>32){
            printf("  %s metadata unavailable (0x%x, result %u)\n",names[i],kr,out.result);
            continue;
        }
        in.size=out.size; in.op=5; out=(Message){0}; n=sizeof(out);
        kr=IOConnectCallStructMethod(port,2,&in,sizeof(in),&out,&n);
        if(kr||n!=sizeof(out)||out.result){
            printf("  %s read failed (0x%x, result %u)\n",names[i],kr,out.result);
            continue;
        }
        int nonzero=0;
        for(unsigned j=0;j<in.size;j++)nonzero|=out.data[j];
        printf("  %s read OK (%u bytes, %s)\n",names[i],in.size,nonzero?"nonzero":"zero");
    }
    IOServiceClose(port);
}

static void report(void){
    void *h=dlopen("/usr/lib/libIOReport.dylib",RTLD_LAZY);
    if(!h){puts("IOReport: library unavailable");return;}
    CFMutableDictionaryRef (*list)(CFStringRef,CFStringRef,uint64_t,uint64_t,uint64_t)=dlsym(h,"IOReportCopyChannelsInGroup");
    CFTypeRef (*subscribe)(void*,CFMutableDictionaryRef,CFMutableDictionaryRef*,uint64_t,void*)=dlsym(h,"IOReportCreateSubscription");
    CFDictionaryRef (*sample)(CFTypeRef,CFMutableDictionaryRef,void*)=dlsym(h,"IOReportCreateSamples");
    if(!list||!subscribe||!sample){puts("IOReport: missing API");return;}
    for(NSString *g in @[@"Energy Model",@"CPU Stats",@"GPU Stats"]){
        NSMutableDictionary *d=[CFBridgingRelease(list((__bridge CFStringRef)g,NULL,0,0,0)) mutableCopy];
        NSArray *a=d[@"IOReportChannels"];
        printf("IOReport %s: %lu listed",g.UTF8String,(unsigned long)a.count);
        if(!a.count){puts("");continue;}
        CFMutableDictionaryRef active=NULL;
        CFTypeRef sub=subscribe(NULL,(__bridge CFMutableDictionaryRef)d,&active,0,NULL);
        if(sub&&active){
            for(int i=0;i<2;i++){
                if(i)usleep(500000);
                NSDictionary *s=CFBridgingRelease(sample(sub,active,NULL));
                NSArray *rows=s[@"IOReportChannels"];
                printf(", sample %d = %lu channels",i+1,(unsigned long)rows.count);
            }
            puts("");
        }else puts(", subscription failed");
        if(sub)CFRelease(sub);
        if(active)CFRelease(active);
    }
}

extern CFTypeRef IOHIDEventSystemClientCreate(CFAllocatorRef);
extern int IOHIDEventSystemClientSetMatching(CFTypeRef,CFDictionaryRef);
extern CFArrayRef IOHIDEventSystemClientCopyServices(CFTypeRef);
extern CFTypeRef IOHIDServiceClientCopyEvent(CFTypeRef,int64_t,int32_t,int64_t);
extern double IOHIDEventGetFloatValue(CFTypeRef,int32_t);
static void hid(int usage,const char *label){
    CFTypeRef client=IOHIDEventSystemClientCreate(NULL);
    if(!client){printf("IOHID %s: client unavailable\n",label);return;}
    NSDictionary *match=@{@"PrimaryUsagePage":@(usage==5?0xff00:0xff08),@"PrimaryUsage":@(usage)};
    IOHIDEventSystemClientSetMatching(client,(__bridge CFDictionaryRef)match);
    NSArray *services=CFBridgingRelease(IOHIDEventSystemClientCopyServices(client));
    int type=usage==5?15:25,finiteCount=0,nonzero=0;
    for(id s in services){
        CFTypeRef e=IOHIDServiceClientCopyEvent((__bridge CFTypeRef)s,type,0,0);
        if(!e)continue;
        double v=IOHIDEventGetFloatValue(e,type<<16);
        if(isfinite(v)){finiteCount++;if(v!=0)nonzero++;}
        CFRelease(e);
    }
    printf("IOHID %s: %lu services, %d finite, %d nonzero\n",label,(unsigned long)services.count,finiteCount,nonzero);
    CFRelease(client);
}
int main(void){@autoreleasepool{
    setbuf(stdout,NULL);
    puts("MacWatt read-only probe (non-root)");
    smc(); report(); hid(5,"temperature"); hid(3,"voltage"); hid(2,"current");
}}
SOURCE
"$dir/check"
