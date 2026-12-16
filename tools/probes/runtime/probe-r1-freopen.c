#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

static atomic_int stop = 0;
static atomic_int hold = 0;
static atomic_int paused = 0;
static atomic_long writes_ok = 0;
static atomic_long writes_ebadf = 0;
static atomic_long writes_other = 0;
static atomic_long sockets_taken = 0;
static atomic_long rounds_stream_moved = 0;
static atomic_long rounds_fd2_log = 0;
static atomic_long rounds_fd2_closed = 0;
static atomic_long rounds_fd2_socket = 0;
static atomic_long rounds_fd2_other = 0;

static void *stderr_writer(void *unused) {
    (void)unused;
    while (!atomic_load(&stop)) {
        ssize_t count = write(2, "x", 1);
        if (count == 1) {
            atomic_fetch_add(&writes_ok, 1);
        } else if (count < 0 && errno == EBADF) {
            atomic_fetch_add(&writes_ebadf, 1);
        } else {
            atomic_fetch_add(&writes_other, 1);
        }
    }
    return NULL;
}

static void *fd_taker(void *unused) {
    (void)unused;
    while (!atomic_load(&stop)) {
        if (atomic_load(&hold)) {
            atomic_store(&paused, 1);
            continue;
        }
        atomic_store(&paused, 0);
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) continue;
        atomic_fetch_add(&sockets_taken, 1);
        close(fd);
    }
    return NULL;
}

static const char *kind_of_descriptor2(const char *path) {
    struct stat info, loginfo;
    if (fcntl(2, F_GETFD) < 0) return "closed";
    if (fstat(2, &info) != 0) return "other";
    if (S_ISSOCK(info.st_mode)) return "socket";
    if (stat(path, &loginfo) == 0 && info.st_ino == loginfo.st_ino && info.st_dev == loginfo.st_dev) {
        return "log";
    }
    return "other";
}

int main(int argc, char **argv) {
    if (argc != 4 && argc != 5) {
        fprintf(stdout, "usage: probe-r1-freopen PATH ROUNDS writer|taker|both [-fixed]\n");
        return 2;
    }
    const char *path = argv[1];
    int rounds = atoi(argv[2]);
    if (rounds <= 0) return 2;
    int use_writer = strcmp(argv[3], "writer") == 0 || strcmp(argv[3], "both") == 0;
    int use_taker = strcmp(argv[3], "taker") == 0 || strcmp(argv[3], "both") == 0;
    if (!use_writer && !use_taker) return 2;
    int fixed = argc == 5 && strcmp(argv[4], "-fixed") == 0;
    if (argc == 5 && !fixed) return 2;
    if (!freopen(path, fixed ? "a" : "w", stderr)) {
        perror("freopen");
        return 1;
    }
    pthread_t writer, taker;
    if (use_writer) pthread_create(&writer, NULL, stderr_writer, NULL);
    if (use_taker) pthread_create(&taker, NULL, fd_taker, NULL);
    for (int index = 0; index < rounds; index++) {
        if (fixed) {
            if (ftruncate(2, 0) != 0) {
                perror("ftruncate");
                return 1;
            }
        } else if (!freopen(path, "w", stderr)) {
            perror("freopen");
            return 1;
        }
        if (use_taker) {
            atomic_store(&hold, 1);
            while (!atomic_load(&paused)) { }
        }
        if (fileno(stderr) != 2) atomic_fetch_add(&rounds_stream_moved, 1);
        const char *kind = kind_of_descriptor2(path);
        if (strcmp(kind, "log") == 0) {
            atomic_fetch_add(&rounds_fd2_log, 1);
        } else if (strcmp(kind, "closed") == 0) {
            atomic_fetch_add(&rounds_fd2_closed, 1);
        } else if (strcmp(kind, "socket") == 0) {
            atomic_fetch_add(&rounds_fd2_socket, 1);
        } else {
            atomic_fetch_add(&rounds_fd2_other, 1);
        }
        atomic_store(&hold, 0);
    }
    atomic_store(&stop, 1);
    if (use_writer) pthread_join(writer, NULL);
    if (use_taker) pthread_join(taker, NULL);
    fprintf(stdout, "mode=%s rounds=%d write(2) ok=%ld ebadf=%ld other=%ld sockets taken=%ld\n",
        argv[3], rounds, atomic_load(&writes_ok), atomic_load(&writes_ebadf),
        atomic_load(&writes_other), atomic_load(&sockets_taken));
    fprintf(stdout, "right after each %s returned: stderr on another number in %ld rounds; "
        "descriptor 2 was the log in %ld, closed in %ld, the other thread's socket in %ld, something else in %ld\n",
        fixed ? "ftruncate" : "freopen",
        atomic_load(&rounds_stream_moved), atomic_load(&rounds_fd2_log),
        atomic_load(&rounds_fd2_closed), atomic_load(&rounds_fd2_socket),
        atomic_load(&rounds_fd2_other));
    return (atomic_load(&writes_ebadf) > 0 || atomic_load(&rounds_stream_moved) > 0
        || atomic_load(&rounds_fd2_closed) > 0 || atomic_load(&rounds_fd2_socket) > 0
        || atomic_load(&rounds_fd2_other) > 0) ? 3 : 0;
}
