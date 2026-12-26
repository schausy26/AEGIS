#ifndef AEGIS_BRIDGE_ACL_H
#define AEGIS_BRIDGE_ACL_H

#include <sys/types.h>

// Replace the extended ACL on an owner-validated directory with one entry:
// allow the viewer UID search only. Never grants listing or write.
int bridge_allow_directory_search(const char *path, uid_t viewer);

// Replace the extended ACL on an owner-validated socket path with one entry:
// allow the viewer UID write only (enough to connect to a Unix socket).
int bridge_allow_socket_write(const char *path, uid_t viewer);

#endif
