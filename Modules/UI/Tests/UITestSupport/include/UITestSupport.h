#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// Installs the UI test host's SIGPIPE handler. Idempotent; the constructor in
/// SIGPIPEHandler.c calls it when the test bundle loads.
void bocan_install_test_sigpipe_handler(void);

/// Returns 1 when the UI test host's SIGPIPE handler is installed with
/// SA_RESTART, 0 otherwise.
int bocan_test_sigpipe_handler_is_installed(void);

#ifdef __cplusplus
}
#endif
