// Phase 5.3 least-privilege management socket ACL helpers.
// They replace the extended ACL with one allow entry for UID 501:
// - directory: search only (no list, no write)
// - socket: write only (enough to connect to a Unix-domain socket)
#include <fcntl.h>
#include <membership.h>
#include <sys/acl.h>
#include <sys/stat.h>
#include <unistd.h>

static acl_t service_single_allow(uid_t viewer, acl_perm_t perm) {
    uuid_t uuid;
    acl_entry_t entry;
    acl_permset_t perms;
    acl_t acl = acl_init(1);
    if (!acl) return NULL;
    if (mbr_uid_to_uuid(viewer, uuid) != 0 ||
        acl_create_entry(&acl, &entry) != 0 ||
        acl_set_tag_type(entry, ACL_EXTENDED_ALLOW) != 0 ||
        acl_set_qualifier(entry, uuid) != 0 ||
        acl_get_permset(entry, &perms) != 0 ||
        acl_add_perm(perms, perm) != 0 ||
        acl_set_permset(entry, perms) != 0) {
        acl_free(acl);
        return NULL;
    }
    return acl;
}

int service_allow_directory_search(const char *path, uid_t viewer) {
    if (!path || viewer == 0) return -1;
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    acl_t acl = service_single_allow(viewer, ACL_SEARCH);
    int result = acl ? acl_set_fd_np(fd, acl, ACL_TYPE_EXTENDED) : -1;
    if (acl) acl_free(acl);
    close(fd);
    return result;
}

int service_allow_socket_write(const char *path, uid_t viewer) {
    if (!path || viewer == 0) return -1;
    // Refuse symlinks and every object that is not this account's owner-only
    // socket. acl_set_link_np never follows a symbolic link.
    struct stat info;
    if (lstat(path, &info) != 0 ||
        (info.st_mode & S_IFMT) != S_IFSOCK ||
        info.st_uid != geteuid() ||
        (info.st_mode & 0777) != 0600) {
        return -1;
    }
    acl_t acl = service_single_allow(viewer, ACL_WRITE_DATA);
    if (!acl) return -1;
    int result = acl_set_link_np(path, ACL_TYPE_EXTENDED, acl);
    acl_free(acl);
    return result;
}
