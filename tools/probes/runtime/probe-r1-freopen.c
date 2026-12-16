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
static atomic_long writes_ok = 0;
static atomic_long writes_ebadf = 0;
static atomic_long writes_other = 0;
static atomic_long sockets_taken = 0;
static atomic_long rounds_stream_left_fd2 = 0;
static atomic_long rounds_fd2_closed = 0;
static atomic_long rounds_fd2_socket = 0;
static atomic_long rounds_fd2_log = 0;

static const char *kind_of(int fd) {
    struct stat info;
    if (fcntl(fd, F_GETFD) < 0) return "closed";
    if (fstat(fd, &info) != 0) return "unknown";
    if (S_ISSOCK(info.st_mode)) return "socket";
    if (S_ISFIFO(info.st_mode)) return "fifo";
    return "file";
}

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
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) continue;
        atomic_fetch_add(&sockets_taken, 1);
        close(fd);
    }
    return NULL;
}

int main(int argc, char **argv) {
    if (argc != 4) {
        fprintf(stdout, "usage: probe-r1-freopen PATH ROUNDS writer|taker|both\n");
        return 2;
    }
    const char *path = argv[1];
    int rounds = atoi(argv[2]);
    if (rounds <= 0) return 2;
    int use_writer = strcmp(argv[3], "writer") == 0 || strcmp(argv[3], "both") == 0;
    int use_taker = strcmp(argv[3], "taker") == 0 || strcmp(argv[3], "both") == 0;
    if (!use_writer && !use_taker) return 2;
    if (!freopen(path, "w", stderr)) {
        perror("freopen");
        return 1;
    }
    pthread_t writer, taker;
    if (use_writer) pthread_create(&writer, NULL, stderr_writer, NULL);
    if (use_taker) pthread_create(&taker, NULL, fd_taker, NULL);
    for (int index = 0; index < rounds; index++) {
        if (!freopen(path, "w", stderr)) {
            perror("freopen");
            return 1;
        }
        if (fileno(stderr) != 2) atomic_fetch_add(&rounds_stream_left_fd2, 1);
        const char *kind = kind_of(2);
        if (strcmp(kind, "closed") == 0) {
            atomic_fetch_add(&rounds_fd2_closed, 1);
        } else if (strcmp(kind, "socket") == 0) {
            atomic_fetch_add(&rounds_fd2_socket, 1);
        } else {
            atomic_fetch_add(&rounds_fd2_log, 1);
        }
    }
    atomic_store(&stop, 1);
    if (use_writer) pthread_join(writer, NULL);
    if (use_taker) pthread_join(taker, NULL);
    fprintf(stdout, "mode=%s rounds=%d write(2) ok=%ld ebadf=%ld other=%ld sockets taken=%ld\n",
        argv[3], rounds, atomic_load(&writes_ok), atomic_load(&writes_ebadf),
        atomic_load(&writes_other), atomic_load(&sockets_taken));
    fprintf(stdout, "right after each freopen returned: stderr off descriptor 2 in %ld rounds; "
        "descriptor 2 closed in %ld, a socket in %ld, the log in %ld\n",
        atomic_load(&rounds_stream_left_fd2), atomic_load(&rounds_fd2_closed),
        atomic_load(&rounds_fd2_socket), atomic_load(&rounds_fd2_log));
    fprintf(stdout, "end of run: fileno(stderr)=%d, descriptor 2 is %s\n", fileno(stderr), kind_of(2));
    return (atomic_load(&writes_ebadf) > 0 || atomic_load(&rounds_stream_left_fd2) > 0
        || atomic_load(&rounds_fd2_closed) > 0 || atomic_load(&rounds_fd2_socket) > 0) ? 3 : 0;
}
