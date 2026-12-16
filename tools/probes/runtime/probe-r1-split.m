#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static atomic_int hold = 0;
static atomic_int paused = 0;
static atomic_int stop = 0;

static void taker(void *unused) {
    (void)unused;
    while (!atomic_load(&stop)) {
        if (atomic_load(&hold)) {
            atomic_store(&paused, 1);
            continue;
        }
        atomic_store(&paused, 0);
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) continue;
        close(fd);
    }
}

static int contains(const char *path, const char *needle) {
    FILE *file = fopen(path, "r");
    if (!file) return 0;
    char buffer[4096];
    size_t count = fread(buffer, 1, sizeof buffer - 1, file);
    fclose(file);
    buffer[count] = 0;
    return strstr(buffer, needle) != NULL;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) {
            printf("usage: probe-r1-split LOG OTHER\n");
            return 2;
        }
        const char *log = argv[1];
        const char *other = argv[2];
        unlink(other);
        if (!freopen(log, "w", stderr)) return 1;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ taker(NULL); });
        int round = 0, moved = 0;
        for (round = 0; round < 20000 && !moved; round++) {
            if (!freopen(log, "w", stderr)) return 1;
            atomic_store(&hold, 1);
            while (!atomic_load(&paused)) { }
            moved = fileno(stderr) != 2 && fcntl(2, F_GETFD) < 0;
            atomic_store(&hold, 0);
        }
        atomic_store(&stop, 1);
        if (!moved) {
            printf("no stolen descriptor in %d rounds\n", round);
            return 1;
        }
        int taken = open(other, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        printf("round %d left stderr on descriptor %d with descriptor 2 closed; the next open() got descriptor %d\n",
            round - 1, fileno(stderr), taken);
        NSFileHandle *handle = [NSFileHandle fileHandleWithStandardError];
        [handle writeData:[NSData dataWithBytes:"from FileHandle.standardError\n" length:31]];
        fprintf(stderr, "from the stderr stream\n");
        fflush(stderr);
        close(taken);
        printf("the line of FileHandle.standardError landed in the other file: %s, in the log: %s\n",
            contains(other, "from FileHandle.standardError") ? "yes" : "no",
            contains(log, "from FileHandle.standardError") ? "yes" : "no");
        printf("the line of the stderr stream landed in the other file: %s, in the log: %s\n",
            contains(other, "from the stderr stream") ? "yes" : "no",
            contains(log, "from the stderr stream") ? "yes" : "no");
        return 0;
    }
}
