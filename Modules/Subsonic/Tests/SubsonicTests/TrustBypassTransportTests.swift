import Foundation
import Testing
@testable import Subsonic

@Suite("TrustBypassTransport")
struct TrustBypassTransportTests {
    @Test("releasing the transport invalidates its URL session")
    func deinitInvalidatesSession() async {
        let (invalidated, continuation) = AsyncStream.makeStream(of: Void.self)
        var transport: TrustBypassTransport? = TrustBypassTransport(
            host: "example.com",
            delegate: HostTrustDelegate(host: "example.com") {
                continuation.yield(())
            }
        )
        weak var weakTransport = transport
        transport = nil
        #expect(weakTransport == nil)

        let observed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = invalidated.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                continuation.finish()
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
        #expect(observed)
    }
}
