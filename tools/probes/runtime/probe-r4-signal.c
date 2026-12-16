#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/signal.h>
#include <sys/wait.h>
#include <unistd.h>

static volatile sig_atomic_t child_pid = -1;
static volatile sig_atomic_t terminating = 0;
static volatile sig_atomic_t handler_kills = 0;
static int clobber_errno = 0;

static void handle_signal(int sig) {
    terminating = 1;
    if (child_pid > 0) kill((pid_t)child_pid, sig);
    handler_kills++;
    if (clobber_errno) errno = ESRCH;
}

static void *interrupt_main(void *argument) {
    pthread_t main_thread = *(pthread_t *)argument;
    usleep(300 * 1000);
    pthread_kill(main_thread, SIGINT);
    return NULL;
}

static void flags_of(const char *how) {
    struct sigaction current;
    sigaction(SIGINT, NULL, &current);
    fprintf(stdout, "%s: sa_flags has SA_RESTART: %s\n", how,
        (current.sa_flags & SA_RESTART) ? "yes" : "no");
}

static void wait_case(const char *how, int restart, int clobber) {
    clobber_errno = clobber;
    struct sigaction setup;
    memset(&setup, 0, sizeof setup);
    setup.sa_handler = handle_signal;
    setup.sa_flags = restart ? SA_RESTART : 0;
    sigemptyset(&setup.sa_mask);
    sigaction(SIGINT, &setup, NULL);
    pid_t pid = fork();
    if (pid == 0) {
        usleep(1200 * 1000);
        _exit(7);
    }
    child_pid = pid;
    terminating = 0;
    handler_kills = 0;
    pthread_t main_thread = pthread_self(), helper;
    pthread_create(&helper, NULL, interrupt_main, &main_thread);
    int status = 0, rounds = 0, interrupted = 0;
    pid_t waited;
    do {
        errno = 0;
        waited = waitpid(pid, &status, 0);
        rounds++;
        if (waited < 0 && errno == EINTR) interrupted++;
    } while (waited < 0 && errno == EINTR);
    pthread_join(helper, NULL);
    child_pid = -1;
    fprintf(stdout, "%s: handler ran %d time%s, waitpid calls %d, %d of them returned EINTR, last returned %s, child exit %d\n",
        how, (int)handler_kills, handler_kills == 1 ? "" : "s", rounds, interrupted,
        waited == pid ? "the pid" : strerror(errno), WIFEXITED(status) ? WEXITSTATUS(status) : -1);
}

int main(void) {
    signal(SIGINT, handle_signal);
    flags_of("signal(SIGINT, handler), the host's call");
    wait_case("handler from signal()", 1, 0);
    wait_case("handler without SA_RESTART", 0, 0);
    wait_case("handler from signal(), handler ends with errno = ESRCH", 1, 1);
    wait_case("handler without SA_RESTART, handler ends with errno = ESRCH", 0, 1);

    pid_t pid = fork();
    if (pid == 0) _exit(0);
    usleep(200 * 1000);
    errno = 0;
    int probe = kill(pid, 0);
    fprintf(stdout, "kill() on the zombie child: returned %d errno=%d (%s)\n", probe, errno, strerror(errno));
    errno = 0;
    probe = kill(pid, SIGTERM);
    fprintf(stdout, "kill(zombie, SIGTERM): returned %d errno=%d (%s)\n", probe, errno, strerror(errno));
    int status = 0;
    waitpid(pid, &status, 0);
    return 0;
}
