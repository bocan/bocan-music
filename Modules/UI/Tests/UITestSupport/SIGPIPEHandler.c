#include "UITestSupport.h"

#include <errno.h>
#include <signal.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>

static atomic_ulong caught_count = 0;

static void bocan_test_sigpipe_handler(int signal_number) {
    (void)signal_number;
    int saved_errno = errno;
    unsigned long count = atomic_fetch_add_explicit(&caught_count, 1, memory_order_relaxed) + 1;
    static const char message[] =
        "UITestSupport: caught SIGPIPE from a closed pipe or socket; continuing\n";
    if (count <= 20) {
        ssize_t ignored = write(STDERR_FILENO, message, sizeof(message) - 1);
        (void)ignored;
    }
    errno = saved_errno;
}

void bocan_install_test_sigpipe_handler(void) {
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = bocan_test_sigpipe_handler;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_RESTART;
    sigaction(SIGPIPE, &action, NULL);
}

int bocan_test_sigpipe_handler_is_installed(void) {
    struct sigaction current;
    if (sigaction(SIGPIPE, NULL, &current) != 0) {
        return 0;
    }
    return current.sa_handler == bocan_test_sigpipe_handler
        && (current.sa_flags & SA_RESTART) != 0;
}

__attribute__((constructor))
static void bocan_test_install_sigpipe_handler_at_load(void) {
    bocan_install_test_sigpipe_handler();
}
