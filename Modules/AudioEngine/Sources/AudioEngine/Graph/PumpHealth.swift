import AudioEngineKernels
import Foundation

// MARK: - PumpHealth

/// What a pump measured about keeping its player node fed (#739).
///
/// A gap in playback that a replay does not repeat has two causes, and each
/// counter here names one of them:
///
/// - The pump fed the node too late. `starved` counts the times the node
///   played its last queued buffer with nothing behind it; `slowReads` and
///   `lateCallbacks` say where the time went (in the decoder, or between the
///   node reporting a buffer done and the pump hearing about it).
/// - The device missed a render deadline although the node had audio.
///   `overloads` counts the IO cycles Core Audio reported as overloaded
///   while this pump played (`BocanOverloadCount`, which `EngineGraph`
///   watches on the output device).
///
/// Each event logs a warning as it happens, so it reaches the log export in
/// Settings, and the pump logs the totals when it stops.
struct PumpHealth {
    /// A read or a completion hop slower than this is logged. Half a buffer:
    /// the window has 0.8 s, so one such delay does not starve the node, but
    /// several together do.
    static let slowThreshold: Duration = .milliseconds(100)

    var starved = 0
    var slowReads = 0
    var lateCallbacks = 0
    var overloads: UInt64 = 0

    /// When the node last ran dry, until the next buffer reaches it.
    var starvedSince: ContinuousClock.Instant?

    /// The process-wide overload count already reported.
    var overloadBaseline: UInt64 = BocanOverloadCount()

    /// Whether nothing went wrong.
    var isClean: Bool {
        self.starved == 0 && self.slowReads == 0 && self.lateCallbacks == 0 && self.overloads == 0
    }

    /// The totals, as log fields.
    var fields: [String: Any] {
        [
            "starved": self.starved,
            "slowReads": self.slowReads,
            "lateCallbacks": self.lateCallbacks,
            "overloads": self.overloads,
        ]
    }

    /// Whole milliseconds in `duration`.
    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }
}

// MARK: - BufferPump + health

extension BufferPump {
    /// A completion reached the pump: log a slow hop and any new overloads.
    func noteCompletion(firedAt: ContinuousClock.Instant) {
        let hop = firedAt.duration(to: .now)
        if hop > PumpHealth.slowThreshold {
            self.health.lateCallbacks += 1
            self.log.warning("pump.callback.late", ["id": self.id, "ms": PumpHealth.milliseconds(hop)])
        }
        let overloads = BocanOverloadCount()
        if overloads > self.health.overloadBaseline {
            let new = overloads - self.health.overloadBaseline
            self.health.overloads += new
            self.health.overloadBaseline = overloads
            self.log.warning("audio.device.overload", ["id": self.id, "cycles": new])
        }
    }

    /// The node played its last queued buffer and nothing follows it.
    func noteStarved() {
        self.health.starved += 1
        self.health.starvedSince = .now
        self.log.warning("pump.starved", [
            "id": self.id,
            "scheduled": self.scheduledCount,
            "count": self.health.starved,
        ])
    }

    /// A buffer reached the node. Ends a dry spell, and logs how long it was.
    func noteScheduled() {
        guard let since = self.health.starvedSince else { return }
        self.health.starvedSince = nil
        self.log.warning("pump.starved.recovered", [
            "id": self.id,
            "dryMs": PumpHealth.milliseconds(since.duration(to: .now)),
        ])
    }

    /// A decoder read took `duration`.
    func noteRead(took duration: Duration) {
        guard duration > PumpHealth.slowThreshold else { return }
        self.health.slowReads += 1
        self.log.warning("pump.read.slow", ["id": self.id, "ms": PumpHealth.milliseconds(duration)])
    }

    /// Log the totals when anything went wrong in this pump's life.
    func reportHealth() {
        guard !self.health.isClean else { return }
        var fields = self.health.fields
        fields["id"] = self.id
        self.log.notice("pump.health", fields)
    }
}
