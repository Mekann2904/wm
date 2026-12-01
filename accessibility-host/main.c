#include <ApplicationServices/ApplicationServices.h>
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static volatile sig_atomic_t child_pid = -1;
static volatile sig_atomic_t terminating = 0;

static void handle_signal(int sig) {
    terminating = 1;
    if (child_pid > 0) kill((pid_t)child_pid, sig);
}

static bool trusted(bool prompt) {
    const void *keys[] = { kAXTrustedCheckOptionPrompt };
    const void *values[] = { prompt ? kCFBooleanTrue : kCFBooleanFalse };
    CFDictionaryRef options = CFDictionaryCreate(
        kCFAllocatorDefault,
        keys,
        values,
        1,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    bool result = AXIsProcessTrustedWithOptions(options);
    CFRelease(options);
    return result;
}

static int run_child(const char *path, char *const args[], int clean_when_signalled) {
    sigset_t blocked_signals;
    sigset_t previous_mask;
    sigemptyset(&blocked_signals);
    sigaddset(&blocked_signals, SIGTERM);
    sigaddset(&blocked_signals, SIGHUP);
    sigaddset(&blocked_signals, SIGINT);
    if (sigprocmask(SIG_BLOCK, &blocked_signals, &previous_mask) != 0) return 1;
    if (terminating) {
        sigprocmask(SIG_SETMASK, &previous_mask, NULL);
        return 0;
    }

    posix_spawnattr_t attributes;
    if (posix_spawnattr_init(&attributes) != 0) {
        sigprocmask(SIG_SETMASK, &previous_mask, NULL);
        return 1;
    }
    short flags = POSIX_SPAWN_SETSIGMASK;
    int attribute_error = posix_spawnattr_setflags(&attributes, flags);
    if (attribute_error == 0) {
        attribute_error = posix_spawnattr_setsigmask(&attributes, &previous_mask);
    }

    pid_t pid = -1;
    int spawn_error = attribute_error == 0
        ? posix_spawn(&pid, path, NULL, &attributes, args, environ)
        : attribute_error;
    posix_spawnattr_destroy(&attributes);
    if (spawn_error != 0) {
        sigprocmask(SIG_SETMASK, &previous_mask, NULL);
        return 1;
    }

    child_pid = pid;
    sigprocmask(SIG_SETMASK, &previous_mask, NULL);
    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(pid, &status, 0);
    } while (waited < 0 && errno == EINTR);
    child_pid = -1;
    if (waited < 0) return 1;
    if (terminating && clean_when_signalled) return 0;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}

int main(int argc, char **argv) {
    if (argc >= 3 && strcmp(argv[1], "run") == 0) {
        signal(SIGTERM, handle_signal);
        signal(SIGHUP, handle_signal);
        signal(SIGINT, handle_signal);
        return run_child(argv[2], argv + 2, 0);
    }
    if (argc != 2) return 2;
    signal(SIGTERM, handle_signal);
    signal(SIGHUP, handle_signal);
    signal(SIGINT, handle_signal);

    if (!trusted(true)) return 77;

    char *args[] = { argv[1], "daemon", NULL };
    return run_child(argv[1], args, 1);
}
