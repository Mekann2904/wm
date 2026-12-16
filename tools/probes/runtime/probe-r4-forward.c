#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static volatile sig_atomic_t child_pid = -1;
static volatile sig_atomic_t terminating = 0;
static char marker[1024];

static void handle_signal(int sig) {
    terminating = 1;
    if (child_pid > 0) kill((pid_t)child_pid, sig);
}

static void shut_down(int sig) {
    (void)sig;
    FILE *file = fopen(marker, "w");
    if (file) {
        fputs("windows restored\n", file);
        fclose(file);
    }
    _exit(0);
}

int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) return 2;
    int fixed = argc == 4 && strcmp(argv[3], "-fixed") == 0;
    if (argc == 4 && !fixed) return 2;
    snprintf(marker, sizeof marker, "%s", argv[2]);
    if (strcmp(argv[1], "child") == 0 || strcmp(argv[1], "child-fixed") == 0) {
        signal(SIGTERM, shut_down);
        signal(SIGHUP, shut_down);
        if (strcmp(argv[1], "child-fixed") == 0) signal(SIGINT, shut_down);
        for (;;) pause();
    }
    unlink(marker);
    signal(SIGTERM, handle_signal);
    signal(SIGHUP, handle_signal);
    signal(SIGINT, handle_signal);
    pid_t pid = -1;
    char *args[] = { argv[0], fixed ? "child-fixed" : "child", argv[2], NULL };
    if (posix_spawn(&pid, argv[0], NULL, NULL, args, environ) != 0) return 1;
    child_pid = pid;
    usleep(300 * 1000);
    int sig = strcmp(argv[1], "SIGINT") == 0 ? SIGINT : SIGTERM;
    kill(getpid(), sig);
    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(pid, &status, 0);
    } while (waited < 0 && errno == EINTR);
    child_pid = -1;
    int code = 0;
    if (terminating) code = 0;
    else if (WIFEXITED(status)) code = WEXITSTATUS(status);
    else if (WIFSIGNALED(status)) code = 128 + WTERMSIG(status);
    FILE *file = fopen(marker, "r");
    printf("%s to the host: the child %s; the shutdown marker is %s; the host exits %d\n",
        argv[1],
        WIFEXITED(status) ? "ran its shutdown and exited 0" : "died from its default disposition, no shutdown ran",
        file ? "present" : "absent", code);
    if (file) fclose(file);
    return code;
}
