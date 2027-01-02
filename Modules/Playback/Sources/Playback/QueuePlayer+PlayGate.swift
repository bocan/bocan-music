// MARK: - QueuePlayer + Play request ordering

/// Internal marker for a play request that a newer request has replaced.
/// Public operations catch it and return quietly; helper stages throw it so
/// they can stop after an await without threading an optional return value
/// through every call.
struct PlayRequestSuperseded: Error {}

extension QueuePlayer {
    /// Starts a fresh play request and returns its generation token.
    func beginPlayRequest() -> UInt64 {
        self.playGeneration &+= 1
        return self.playGeneration
    }

    /// Returns `true` when `token` still names the newest play request.
    func isCurrentPlayRequest(_ token: UInt64) -> Bool {
        token == self.playGeneration
    }

    /// Throws ``PlayRequestSuperseded`` once a newer request has begun.
    func requireCurrentPlayRequest(_ token: UInt64) throws {
        guard self.isCurrentPlayRequest(token) else {
            throw PlayRequestSuperseded()
        }
    }

    /// Waits until no other queue-replacing play operation is running.
    func acquirePlayGate() async {
        while self.playGateBusy {
            await withCheckedContinuation { self.playGateWaiters.append($0) }
        }
        self.playGateBusy = true
    }

    /// Releases the play gate and wakes the next waiting operation.
    func releasePlayGate() {
        self.playGateBusy = false
        guard !self.playGateWaiters.isEmpty else { return }
        self.playGateWaiters.removeFirst().resume()
    }

    /// Runs a play operation behind the play gate with a new generation token.
    ///
    /// A request that has already been superseded returns without running its
    /// body. ``PlayRequestSuperseded`` is swallowed so older requests end
    /// quietly; every other error propagates to the caller.
    func withPlayRequest(_ body: (UInt64) async throws -> Void) async throws {
        let token = self.beginPlayRequest()
        await self.acquirePlayGate()
        defer { self.releasePlayGate() }
        guard self.isCurrentPlayRequest(token) else { return }
        self.activeReplaceCount += 1
        defer { self.activeReplaceCount -= 1 }
        do {
            try await body(token)
        } catch is PlayRequestSuperseded {
            return
        }
    }
}
