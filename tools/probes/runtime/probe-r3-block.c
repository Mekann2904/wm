#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static double now_ms(void) {
    struct timespec moment;
    clock_gettime(CLOCK_MONOTONIC, &moment);
    return moment.tv_sec * 1e3 + moment.tv_nsec / 1e6;
}

int main(void) {
    const size_t sizes[] = {4096, 8192, 8193, 16384, 32768, 65536, 1 << 20};
    size_t largest = sizes[sizeof(sizes) / sizeof(sizes[0]) - 1];
    char *buffer = malloc(largest);
    if (!buffer) return 1;
    memset(buffer, '{', largest);
    for (size_t index = 0; index < sizeof(sizes) / sizeof(sizes[0]); index++) {
        int pair[2] = {-1, -1};
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return 1;
        struct timeval timeout = {2, 0};
        int enabled = 1;
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof enabled);
        setsockopt(pair[0], SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
        double start = now_ms();
        ssize_t count = write(pair[0], buffer, sizes[index]);
        double elapsed = now_ms() - start;
        fprintf(stdout, "response of %7zu bytes to a client that does not read: write() returned %zd after %4.0f ms%s%s\n",
            sizes[index], count, elapsed, count < 0 ? " errno=" : "", count < 0 ? strerror(errno) : "");
        close(pair[0]);
        close(pair[1]);
    }
    int pair[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return 1;
    struct timeval timeout = {2, 0};
    setsockopt(pair[0], SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
    size_t total = 65536;
    size_t offset = 0;
    double start = now_ms();
    while (offset < total) {
        ssize_t count = write(pair[0], buffer + offset, total - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += count;
    }
    fprintf(stdout, "the writeAll loop of Ipc.swift with a %zu byte response: %zu bytes sent, writeAll returned %s after %.0f ms\n",
        total, offset, offset == total ? "true" : "false", now_ms() - start);
    free(buffer);
    return 0;
}
