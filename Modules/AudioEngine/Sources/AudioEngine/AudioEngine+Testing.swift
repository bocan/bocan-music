#if DEBUG
    extension AudioEngine {
        /// Installs the `performLoad` test seam for concurrency tests.
        func setLoadTestHookForTesting(_ hook: (@Sendable () async -> Void)?) {
            self.loadTestHook = hook
        }
    }
#endif
