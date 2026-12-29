#include "Probe.h"
#include <time.h>
#include <unistd.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <mach/mach_time.h>

double lilt_uptime_s(void) {
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

double lilt_wall_s(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

// Reads macOS thermal pressure level without requiring Objective-C ProcessInfo.
// Maps Darwin thermal notification level (0=nominal, 1=fair, 2=serious, 3=critical).
int lilt_thermal_state(void) {
    int level = 0;
    size_t len = sizeof(level);
    if (sysctlbyname("machdep.xcpm.cpu_thermal_level", &level, &len, NULL, 0) == 0) {
        if (level <= 0) return 0;
        if (level < 50) return 1;
        if (level < 80) return 2;
        return 3;
    }
    return 0;
}

int lilt_processor_count(void) {
    int n = 1;
    size_t len = sizeof(n);
    sysctlbyname("hw.logicalcpu", &n, &len, NULL, 0);
    return n > 0 ? n : 1;
}

uint64_t lilt_self_phys_footprint(void) {
    struct rusage_info_v4 r;
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r) == 0) {
        return r.ri_phys_footprint;
    }
    return 0;
}

int lilt_self_pid(void) {
    return (int)getpid();
}
