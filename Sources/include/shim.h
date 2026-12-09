#ifndef MONITOR_SHIM_H
#define MONITOR_SHIM_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <net/if.h>
#include <net/if_mib.h>
#include <net/if_types.h>
#include <sys/sysctl.h>
#include <stdlib.h>

// ---------------------------------------------------------------------------
// All IOReport entry points take/return opaque void* (= CF object pointers)
// or plain C strings, so Swift never has to fight the CF importer.
// Real symbol signatures validated against jarpex/siligpu and vladkens/macmon
// (tested on real Apple Silicon hardware, macOS 11..27).
// ---------------------------------------------------------------------------

// Private declarations of the real IOReport API (used only inside this header).
CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup,
                                            unsigned long long flags,
                                            unsigned long long a,
                                            unsigned long long b);
void *IOReportCreateSubscription(void *allocator, CFDictionaryRef channels,
                                 CFDictionaryRef *out, unsigned long long flags,
                                 void *unknown);
CFDictionaryRef IOReportCreateSamples(void *subscription, CFDictionaryRef channels,
                                       void *unknown);
CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef s1, CFDictionaryRef s2,
                                            void *unknown);
CFStringRef IOReportChannelGetGroup(void *item);
CFStringRef IOReportChannelGetSubGroup(void *item);
CFStringRef IOReportChannelGetChannelName(void *item);
CFStringRef IOReportChannelGetUnitLabel(void *item);
long long IOReportSimpleGetIntegerValue(void *item, int index);
int IOReportStateGetCount(void *item);
CFStringRef IOReportStateGetNameForIndex(void *item, int index);
long long IOReportStateGetResidency(void *item, int index);
void *IOReportCopyAllChannels(unsigned long long a, unsigned long long b);

// --- thin C wrappers -------------------------------------------------------

static inline void *MRChannelsInGroup(const char *group, const char *subgroup) {
    CFStringRef g = CFStringCreateWithCString(kCFAllocatorDefault, group, kCFStringEncodingUTF8);
    CFStringRef s = CFStringCreateWithCString(kCFAllocatorDefault, subgroup, kCFStringEncodingUTF8);
    void *r = (void *)IOReportCopyChannelsInGroup(g, s, 0, 0, 0);
    CFRelease(g);
    CFRelease(s);
    return r;
}

static inline void *MRCreateSubscription(void *channels) {
    CFDictionaryRef out = NULL;
    void *sub = IOReportCreateSubscription(NULL, (CFDictionaryRef)channels, &out, 0, NULL);
    if (out) CFRelease(out);
    return sub;
}

static inline void *MRCreateSamples(void *subscription, void *channels) {
    return (void *)IOReportCreateSamples(subscription, (CFDictionaryRef)channels, NULL);
}

static inline void *MRCreateSamplesDelta(void *s1, void *s2) {
    return (void *)IOReportCreateSamplesDelta((CFDictionaryRef)s1, (CFDictionaryRef)s2, NULL);
}

static inline void *MRAccessDeltaChannels(void *delta) {
    if (!delta) return NULL;
    return (void *)CFDictionaryGetValue((const CFDictionaryRef)delta, CFSTR("IOReportChannels"));
}

static inline long MRAccessArrayCount(void *arr) {
    return arr ? (long)CFArrayGetCount((const CFArrayRef)arr) : 0;
}

static inline void *MRAccessArrayItem(void *arr, long idx) {
    if (!arr) return NULL;
    return (void *)CFArrayGetValueAtIndex((const CFArrayRef)arr, idx);
}

static inline int MRCStringCopy(void *cfstr, char *buf, int bufSize) {
    if (!cfstr || !buf || bufSize <= 0) return 0;
    Boolean ok = CFStringGetCString((const CFStringRef)cfstr, buf, bufSize, kCFStringEncodingUTF8);
    return ok ? 1 : 0;
}

static inline void *MRCopyAllChannels(void) { return (void *)IOReportCopyAllChannels(0, 0); }

static inline void *MRChannelGroup(void *item) { return (void *)IOReportChannelGetGroup(item); }
static inline void *MRChannelSubGroup(void *item) { return (void *)IOReportChannelGetSubGroup(item); }
static inline void *MRChannelName(void *item) { return (void *)IOReportChannelGetChannelName(item); }
static inline void *MRChannelUnit(void *item) { return (void *)IOReportChannelGetUnitLabel(item); }
static inline long long MRSimpleValue(void *item, int index) { return IOReportSimpleGetIntegerValue(item, index); }
static inline int MRStateCount(void *item) { return IOReportStateGetCount(item); }
static inline void *MRStateName(void *item, int index) { return (void *)IOReportStateGetNameForIndex(item, index); }
static inline long long MRStateResidency(void *item, int index) { return IOReportStateGetResidency(item, index); }

// Subscribe to every channel of `group` (subgroup NULL = any subgroup).
// Returns the subscription handle, or NULL. *outChannels (optional) receives
// the subscribed channel dictionary (+1 retained; keep alive for sampling,
// MRRelease when done) — this mirrors macmon's cfio_get_chan/cfio_get_subs.
static inline void *MRSubscribeGroup(const char *group, const char *subgroup, void **outChannels) {
    if (outChannels) *outChannels = NULL;
    void *all = (void *)IOReportCopyAllChannels(0, 0);
    if (!all) return NULL;
    void *arr = (void *)CFDictionaryGetValue((const CFDictionaryRef)all, CFSTR("IOReportChannels"));
    if (!arr) { CFRelease(all); return NULL; }
    CFMutableArrayRef sel = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    CFStringRef gFilter = CFStringCreateWithCString(kCFAllocatorDefault, group, kCFStringEncodingUTF8);
    CFStringRef sFilter = subgroup ? CFStringCreateWithCString(kCFAllocatorDefault, subgroup, kCFStringEncodingUTF8) : NULL;
    long n = CFArrayGetCount((const CFArrayRef)arr);
    for (long i = 0; i < n; i++) {
        void *item = (void *)CFArrayGetValueAtIndex((const CFArrayRef)arr, i);
        CFStringRef g = IOReportChannelGetGroup(item);
        int match = g && CFEqual(g, gFilter);
        if (match && sFilter) {
            CFStringRef s = IOReportChannelGetSubGroup(item);
            match = s && CFEqual(s, sFilter);
        }
        if (match) CFArrayAppendValue(sel, item);
    }
    CFRelease(gFilter);
    if (sFilter) CFRelease(sFilter);
    if (CFArrayGetCount(sel) == 0) { CFRelease(sel); CFRelease(all); return NULL; }
    CFMutableDictionaryRef chan = (CFMutableDictionaryRef)CFDictionaryCreateMutableCopy(
        kCFAllocatorDefault, CFDictionaryGetCount((const CFDictionaryRef)all),
        (const CFDictionaryRef)all);
    CFDictionarySetValue(chan, CFSTR("IOReportChannels"), sel);
    CFRelease(sel);
    CFRelease(all);
    CFDictionaryRef subscribed = NULL;
    void *sub = IOReportCreateSubscription(NULL, chan, &subscribed, 0, NULL);
    CFRelease(chan);
    if (!sub) { if (subscribed) CFRelease(subscribed); return NULL; }
    if (outChannels) *outChannels = subscribed; // +1, caller keeps for sampling
    else if (subscribed) CFRelease(subscribed);
    return sub;
}

// Like MRCopyAllChannels but returns the "IOReportChannels" ARRAY (+1).
static inline void *MRCopyAllChannelsArray(void) {
    void *all = (void *)IOReportCopyAllChannels(0, 0);
    if (!all) return NULL;
    void *arr = (void *)CFDictionaryGetValue((const CFDictionaryRef)all, CFSTR("IOReportChannels"));
    if (arr) CFRetain(arr);
    CFRelease(all);
    return arr;
}

// --- lifetime + CF-dictionary helpers --------------------------------------

// Release a +1 reference handed out by any MR* function (no-op on NULL).
static inline void MRRelease(void *obj) {
    if (obj) CFRelease(obj);
}

// Read an integer property from a CF dictionary (CFString keys, CFNumber
// values — e.g. AGXAccelerator "PerformanceStatistics"). 1 on success.
static inline int MRDictGetU64(void *dict, const char *key, unsigned long long *out) {
    if (!dict || !key || !out) return 0;
    CFStringRef k = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
    void *v = CFDictionaryGetValue((const CFDictionaryRef)dict, k);
    CFRelease(k);
    if (!v) return 0;
    if (CFGetTypeID(v) == CFNumberGetTypeID()) {
        long long lv = 0;
        if (CFNumberGetValue((const CFNumberRef)v, kCFNumberSInt64Type, &lv)) {
            *out = (unsigned long long)lv;
            return 1;
        }
    }
    return 0;
}

// --- network ----------------------------------------------------------------

// Bytes received/sent since boot, summed over physical Ethernet/Wi-Fi
// interfaces. From IFMIB_IFDATA (matches `netstat -ib`; 64-bit counters,
// unlike getifaddrs which truncates on recent macOS). Port of macmon's
// net_bytes(): IFT_ETHER links, vmenet* excluded (VM bridge double-count).
static inline int MRNetBytes(unsigned long long *rxOut, unsigned long long *txOut) {
    if (!rxOut || !txOut) return 0;
    int mib[] = {CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_SYSTEM, IFMIB_IFCOUNT};
    int count = 0;
    size_t sz = sizeof(count);
    if (sysctl(mib, 5, &count, &sz, NULL, 0) != 0) return 0;
    unsigned long long rx = 0, tx = 0;
    for (int i = 1; i <= count; i++) {
        int mib2[] = {CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, i, IFDATA_GENERAL};
        struct ifmibdata d;
        sz = sizeof(d);
        if (sysctl(mib2, 6, &d, &sz, NULL, 0) != 0) continue;
        const char *n = d.ifmd_name;
        int vmenet = n[0] == 'v' && n[1] == 'm' && n[2] == 'e' && n[3] == 'n' &&
                     n[4] == 'e' && n[5] == 't';
        if (d.ifmd_data.ifi_type == IFT_ETHER && !vmenet) {
            rx += d.ifmd_data.ifi_ibytes;
            tx += d.ifmd_data.ifi_obytes;
        }
    }
    *rxOut = rx;
    *txOut = tx;
    return 1;
}

// --- storage ----------------------------------------------------------------

// Bytes read/written by all IOBlockStorageDriver instances since they came
// up (port of macmon's disk_bytes(); disk-image drivers skipped later).
static inline int MRDiskBytes(unsigned long long *rOut, unsigned long long *wOut) {
    if (!rOut || !wOut) return 0;
    io_iterator_t it = MACH_PORT_NULL;
    if (IOServiceGetMatchingServices(0, IOServiceMatching("IOBlockStorageDriver"), &it) != KERN_SUCCESS)
        return 0;
    unsigned long long r = 0, w = 0;
    int found = 0;
    io_service_t svc;
    while ((svc = IOIteratorNext(it)) != MACH_PORT_NULL) {
        CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, "Statistics", kCFStringEncodingUTF8);
        void *stats = IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0);
        CFRelease(key);
        if (stats) {
            unsigned long long br = 0, bw = 0;
            if (MRDictGetU64(stats, "Bytes (Read)", &br) && MRDictGetU64(stats, "Bytes (Write)", &bw)) {
                r += br;
                w += bw;
                found = 1;
            }
            CFRelease(stats);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
    if (!found) return 0;
    *rOut = r;
    *wOut = w;
    return 1;
}

// --- GPU --------------------------------------------------------------------

// System memory the GPU has allocated / has in use, plus (optionally) the
// GPU busy percentage, from the "PerformanceStatistics" of the last
// AGXAccelerator (what nvtop shows; port of macmon's gpu_memory()).
// Key names are configurable so the app adapts to other GPU drivers;
// NULL/empty falls back to the Apple defaults. utilKey/utilOut/utilSeen are
// optional: pass utilKey = NULL (or "") and utilOut = NULL to skip utilization;
// *utilSeen is set to 1 only when the utilization key was actually read.
// 1 on success.
static inline int MRGPUBytes(unsigned long long *allocOut, unsigned long long *usedOut,
                             const char *allocKey, const char *usedKey,
                             const char *utilKey, unsigned long long *utilOut, int *utilSeen) {
    if (!allocOut || !usedOut) return 0;
    const char *ak = (allocKey && allocKey[0]) ? allocKey : "Alloc system memory";
    const char *uk = (usedKey && usedKey[0]) ? usedKey : "In use system memory";
    io_iterator_t it = MACH_PORT_NULL;
    if (IOServiceGetMatchingServices(0, IOServiceMatching("AGXAccelerator"), &it) != KERN_SUCCESS)
        return 0;
    int ok = 0;
    io_service_t svc;
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, "PerformanceStatistics", kCFStringEncodingUTF8);
    while ((svc = IOIteratorNext(it)) != MACH_PORT_NULL) {
        void *stats = IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0);
        IOObjectRelease(svc);
        if (!stats) continue;
        unsigned long long a = 0, u = 0;
        if (MRDictGetU64(stats, ak, &a) && MRDictGetU64(stats, uk, &u)) {
            *allocOut = a;
            *usedOut = u;
            ok = 1; // keep last successful, like macmon's filter_map().last()
            if (utilOut && utilKey && utilKey[0]) {
                unsigned long long uv = 0;
                if (MRDictGetU64(stats, utilKey, &uv)) {
                    *utilOut = uv;
                    if (utilSeen) *utilSeen = 1;
                }
            }
        }
        CFRelease(stats);
    }
    CFRelease(key);
    IOObjectRelease(it);
    return ok;
}

#endif /* MONITOR_SHIM_H */
