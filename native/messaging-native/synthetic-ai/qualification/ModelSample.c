#include <libproc.h>
#include <stdint.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/socket.h>

int32_t phase23_model_sample(int32_t pid, uint64_t *peak) {
    struct rusage_info_v4 usage = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage) == 0) {
        *peak = usage.ri_lifetime_max_phys_footprint;
    }

    struct proc_fdinfo entries[1024];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, entries, sizeof(entries));
    if (bytes <= 0 || (size_t)bytes >= sizeof(entries) || bytes % sizeof(entries[0]) != 0) {
        return -1;
    }

    for (size_t i = 0; i < (size_t)bytes / sizeof(entries[0]); i++) {
        if (entries[i].proc_fdtype != PROX_FDTYPE_SOCKET) {
            continue;
        }
        struct socket_fdinfo socket = {0};
        int count = proc_pidfdinfo(pid, entries[i].proc_fd, PROC_PIDFDSOCKETINFO, &socket, sizeof(socket));
        if (count != sizeof(socket)) {
            return -1;
        }
        if (socket.psi.soi_family == AF_INET || socket.psi.soi_family == AF_INET6) {
            return 1;
        }
    }
    return 0;
}
