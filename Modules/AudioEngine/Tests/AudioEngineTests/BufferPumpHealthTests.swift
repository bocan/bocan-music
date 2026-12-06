import AudioEngineKernels
@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import AudioEngine

// MARK: - BufferPumpHealthTests

/// #739: a gap in playback that a replay does not repeat logged nothing. The
/// pump now counts the times the node runs dry, and the device's overloads,
/// so the next report carries evidence.
@Suite("BufferPump health")
struct BufferPumpHealthTests {
    /// One 0.2 s buffer at 44.1 kHz, and the four the window holds.
    private static let bufferFrames = 8820
    private static let windowFrames = 4 * bufferFrames

    @Test("a node that plays its last queued buffer counts as starved, and the next buffer ends it")
    func starvesWhenReadsStall() async throws {
        let harness = try OfflineRenderHarness()
        let decoder = ScriptedDecoder(format: harness.format, frames: nil, signal: .constant(0.25))
        decoder.holdReads(after: 4)
        let pump = try harness.makePump(decoder)
        await pump.start {}
        try await harness.waitForScheduled(Self.windowFrames, pump: pump)

        // Play the whole window and some silence past it: the decoder holds
        // the fifth read, so nothing follows the fourth buffer.
        try await harness.renderPastScheduled(Self.windowFrames + 1024, from: pump)
        try await Self.waitUntil { await pump.health.starved == 1 }
        #expect(await pump.health.starvedSince != nil)

        decoder.releaseReads()
        try await Self.waitUntil { await pump.health.starvedSince == nil }
        await pump.stop()
        #expect(await pump.health.starved == 1)
    }

    /// The engine stops the node before it stops the pump (a track change, a
    /// stop, a reconnect). The node then reports every queued buffer done,
    /// which must not read as a node that ran dry.
    @Test("stopping the node with buffers queued is not starvation")
    func stoppedNodeIsNotStarved() async throws {
        let harness = try OfflineRenderHarness()
        let decoder = ScriptedDecoder(format: harness.format, frames: nil, signal: .constant(0.25))
        decoder.holdReads(after: 4)
        let pump = try harness.makePump(decoder)
        await pump.start {}
        try await harness.waitForScheduled(Self.windowFrames, pump: pump)

        let node = harness.node
        await pump.runOnExecutor { node.stop() }
        try await Self.waitUntil {
            await pump.lastCompletedSequence == pump.scheduledBufferCount
        }
        await pump.stop()
        #expect(await pump.health.starved == 0)
    }

    @Test("a track played to its end without a stall is not starved")
    func cleanPlayIsNotStarved() async throws {
        let harness = try OfflineRenderHarness()
        let decoder = ScriptedDecoder(format: harness.format, frames: 2 * 44100, signal: .constant(0.25))
        let pump = try harness.makePump(decoder)
        await pump.start {}
        try await harness.renderToEnd(from: pump)
        // The last completion has reached the pump, so its check has run.
        try await Self.waitUntil {
            await pump.lastCompletedSequence == pump.scheduledBufferCount
        }
        await pump.stop()
        #expect(await pump.health.starved == 0)
        #expect(await pump.health.starvedSince == nil)
    }

    @Test("the overload watch refuses an unknown device and leaves the count alone")
    func overloadWatchRefusesUnknownDevice() {
        let before = BocanOverloadCount()
        #expect(BocanOverloadWatchStart(AudioObjectID(kAudioObjectUnknown)) != noErr)
        #expect(BocanOverloadCount() == before)
    }

    @Test("durations convert to whole milliseconds")
    func milliseconds() {
        #expect(PumpHealth.milliseconds(.milliseconds(1234)) == 1234)
        #expect(PumpHealth.milliseconds(.seconds(2)) == 2000)
        #expect(PumpHealth.milliseconds(.microseconds(999)) == 0)
    }

    @Test("a fresh pump health is clean")
    func freshHealthIsClean() {
        var health = PumpHealth()
        #expect(health.isClean)
        health.slowReads = 1
        #expect(!health.isClean)
    }

    /// Wait until `condition` holds, failing after 10 s.
    private static func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("the condition never held")
    }
}
