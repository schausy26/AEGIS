#include "bridge.h"
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/acl.h>
#include <membership.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>

#ifndef TEST_ONLY
#define HOST 502
#define VIEWER 501
#define ROOT "/private/tmp/com.aegis.status.502"
#else
#define HOST getuid()
#define VIEWER getuid()
#define ROOT "fixture"
#endif

static int directory(void) {
    int dir = open(ROOT, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (dir >= 0 && !fstat(dir, &st) && st.st_uid == HOST &&
        (st.st_mode & 0777) == 0700) return dir;
    if (dir >= 0) close(dir);
    return -1;
}

// Replace access rules only on our own private directory. The viewer can
// traverse to a known filename, but cannot enumerate or change the directory.
static int allow_search(int dir, uid_t viewer) {
    uuid_t uuid;
    acl_t acl = acl_init(1);
    acl_entry_t entry;
    acl_permset_t perms;
    int ok = acl && !mbr_uid_to_uuid(viewer, uuid) &&
        !acl_create_entry(&acl, &entry) &&
        !acl_set_tag_type(entry, ACL_EXTENDED_ALLOW) &&
        !acl_set_qualifier(entry, uuid) &&
        !acl_get_permset(entry, &perms) &&
        !acl_add_perm(perms, ACL_SEARCH) &&
        !acl_set_permset(entry, perms) &&
        !acl_set_fd_np(dir, acl, ACL_TYPE_EXTENDED);
    if (acl) acl_free(acl);
    return ok;
}

int start_status(void) {
    if (geteuid() != HOST || (mkdir(ROOT, 0700) && errno != EEXIST)) return -1;
    int dir = directory();
    if (dir < 0) return -1;
    if (!flock(dir, LOCK_EX | LOCK_NB) && allow_search(dir, VIEWER)) return dir;
    close(dir);
    return -1;
}

int publish_status(int dir, unsigned char flags) {
    if (geteuid() != HOST || flags > 7) return -1;
    char name[32];
    snprintf(name, sizeof name, "next-%08x", arc4random());
    int fd = openat(dir, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0600);
    if (fd < 0) return -1;
    unsigned char frame = 0xA0 | flags;
    int ok = write(fd, &frame, 1) == 1 && !fchmod(fd, 0644);
    if (close(fd) || !ok || renameat(dir, name, dir, "snapshot")) {
        unlinkat(dir, name, 0);
        return -1;
    }
    return 0;
}

static int decode(unsigned char frame, time_t modified, time_t now) {
    if (modified > now || modified < now - 15 || (frame & 0xF8) != 0xA0) return -1;
    return frame & 7;
}

int read_status(void) {
    if (geteuid() != VIEWER) return -1;
    // Only traversal permission is granted. Check both the directory and
    // the opened file. /private/tmp is sticky and the directory is host-owned.
    struct stat st;
    if (lstat(ROOT, &st) || !S_ISDIR(st.st_mode) || st.st_uid != HOST ||
        (st.st_mode & 0777) != 0700) return -1;
    int fd = open(ROOT "/snapshot", O_RDONLY | O_NONBLOCK | O_NOFOLLOW);
    if (fd < 0) return -1;
    unsigned char frame;
    int result = -1;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == HOST &&
        !(st.st_mode & 0022) && st.st_size == 1 && st.st_nlink == 1 &&
        read(fd, &frame, 1) == 1)
        result = decode(frame, st.st_mtime, time(NULL));
    close(fd);
    return result;
}
