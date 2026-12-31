import Testing
import UITestSupport

// MARK: - TestHostProcessDefaultsTests

@Suite("Test host process defaults")
struct TestHostProcessDefaultsTests {
    @Test("the UI test host catches SIGPIPE with SA_RESTART")
    func sigpipeHandlerIsInstalled() {
        #expect(bocan_test_sigpipe_handler_is_installed() == 1)
    }
}
