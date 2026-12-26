#define TEST_ONLY
#include "bridge.c"
#include <assert.h>
int main(void) {
    char path[] = "/private/tmp/aegis-test.XXXXXX";
    assert(mkdtemp(path) && !chdir(path));
    assert(read_status() == -1);
    assert(!symlink(".", ROOT) && start_status() == -1 && !unlink(ROOT));
    int fd = start_status();
    if (fd < 0) perror("start");
    assert(fd >= 0 && start_status() == -1);
    for (int i=0; i<8; i++) assert(!publish_status(fd,i) && read_status()==i);
    assert(publish_status(fd,8)==-1);
    assert(decode(0xA1, 1, 17)==-1 && decode(0xA0, 3, 2)==-1);
    assert(decode(0xB1, 1, 2)==-1);
    assert(!chmod(ROOT "/snapshot",0666) && read_status()==-1);
    assert(!unlink(ROOT "/snapshot") && !symlink(".",ROOT "/snapshot"));
    assert(read_status()==-1);
    unlink(ROOT "/snapshot");
    close(fd);
    rmdir(ROOT);
    chdir("/");
    rmdir(path);
    puts("PASS");
}
