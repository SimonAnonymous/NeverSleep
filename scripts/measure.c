// macOS: sample process CPU time, physical footprint and interrupt wakeups.
// Accept explicit PIDs. Fail rather than treating a disappeared process as zero.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "用法：measure 主进程PID [其他进程PID ...]\n");
        return 2;
    }
    mach_timebase_info_data_t scale;
    if (mach_timebase_info(&scale) != KERN_SUCCESS) return 1;
    puts("index,pid,elapsed_seconds,cpu_seconds,physical_mib,interrupt_wakeups");
    const uint64_t begin = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    for (int i = 0; i <= 60; i++) {
        for (int j = 1; j < argc; j++) {
            char *end = NULL;
            long pid = strtol(argv[j], &end, 10);
            if (*end || pid <= 0 || pid > INT32_MAX) return 2;
            struct rusage_info_v2 usage = {0};
            if (proc_pid_rusage((int)pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage)) {
                perror("proc_pid_rusage");
                return 1;
            }
            double cpu = (usage.ri_user_time + usage.ri_system_time) *
                         (double)scale.numer / scale.denom / 1e9;
            printf("%d,%ld,%.6f,%.8f,%.3f,%llu\n", i, pid,
                   (clock_gettime_nsec_np(CLOCK_MONOTONIC) - begin) / 1e9,
                   cpu, usage.ri_phys_footprint / 1048576., usage.ri_interrupt_wkups);
        }
        fflush(stdout);
        if (i < 60) sleep(1);
    }
}
