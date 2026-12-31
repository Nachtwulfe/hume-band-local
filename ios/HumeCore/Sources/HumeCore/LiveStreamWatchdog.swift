import Foundation

/// Pure policy for keeping the band's `0x28` live stream alive.
///
/// The Hume firmware stops the optical measurement on its own timer and whenever
/// another opcode (a history sweep, a version/battery read) is issued. A client
/// that arms `0x28` once gets a short burst and then goes silent while the BLE
/// link still reports "connected". This type decides when to re-arm, and when a
/// silent link is really gone and needs a reconnect. It has no CoreBluetooth
/// dependency so it can be unit-tested with compressed timers.
public struct LiveStreamWatchdog: Sendable {
    public enum Action: String, Sendable, Equatable {
        case none
        case rearm
        case reconnect
    }

    /// Silence after which the measurement command should be sent again.
    public let idleThreshold: TimeInterval
    /// Silence after which repeated re-arms have failed and the link is suspect.
    public let reconnectThreshold: TimeInterval
    /// How often the owning loop should call `evaluate`.
    public var pollInterval: TimeInterval { max(0.05, min(1.0, idleThreshold / 4)) }

    public private(set) var restarts = 0
    public private(set) var reconnects = 0
    private var lastFrame: Date?
    private var lastRearm: Date?

    public init(idleThreshold: TimeInterval = 6, reconnectThreshold: TimeInterval? = nil) {
        self.idleThreshold = max(0.1, idleThreshold)
        self.reconnectThreshold = max(self.idleThreshold * 2, reconnectThreshold ?? self.idleThreshold * 6)
    }

    /// Age of the newest `0x28` notification, regardless of whether it decoded
    /// into a plausible reading. Zero/off-wrist frames still prove the link.
    public func frameAge(at now: Date) -> TimeInterval? {
        lastFrame.map { max(0, now.timeIntervalSince($0)) }
    }

    /// Call for *every* notification whose first byte is `0x28`, including
    /// rejections and off-wrist zeros. Distinct from the last stored sample.
    public mutating func noteFrame(at date: Date) {
        lastFrame = date
    }

    /// A fresh connection gets a full grace window before the first re-arm.
    public mutating func noteConnected(at date: Date) {
        lastFrame = date
        lastRearm = nil
    }

    public mutating func noteDisconnected() {
        lastRearm = nil
    }

    /// A history sweep always steals the measurement channel. Resume the live
    /// stream unconditionally when the sweep ends, even if `isLive` was cleared
    /// while the sweep was running (a resume behind a cleared flag is dead code).
    public mutating func sweepFinished(at now: Date, connected: Bool) -> Action {
        guard connected else { return .none }
        restarts += 1
        lastRearm = now
        lastFrame = now
        return .rearm
    }

    /// A history sweep owns the measurement channel, but a long sweep must not
    /// leave the collector dark for minutes. Re-arm at a much slower cadence
    /// during a sweep, and only when no frames have arrived in that window.
    public mutating func evaluateDuringSweep(now: Date, connected: Bool,
                                             paused: Bool = false,
                                             threshold: TimeInterval = 20) -> Action {
        guard connected, !paused, let frame = lastFrame,
              now.timeIntervalSince(frame) >= threshold,
              lastRearm.map({ now.timeIntervalSince($0) >= threshold }) ?? true else { return .none }
        restarts += 1
        lastRearm = now
        return .rearm
    }

    /// - Parameters:
    ///   - connected: the peripheral is currently connected.
    ///   - syncing: a history sweep is in progress; never re-arm during one.
    ///   - paused: the user explicitly paused live readings.
    public mutating func evaluate(now: Date, connected: Bool, syncing: Bool, paused: Bool = false) -> Action {
        guard connected, !syncing, !paused else { return .none }
        guard let frame = lastFrame else {
            restarts += 1
            lastRearm = now
            lastFrame = now
            return .rearm
        }
        let age = max(0, now.timeIntervalSince(frame))
        if age >= reconnectThreshold, restarts >= 2 {
            reconnects += 1
            lastRearm = now
            lastFrame = now
            return .reconnect
        }
        guard age >= idleThreshold,
              lastRearm.map({ now.timeIntervalSince($0) >= idleThreshold }) ?? true else {
            return .none
        }
        restarts += 1
        lastRearm = now
        return .rearm
    }
}

/// Timing constants shared by the on-iPhone collector and its tests.
public enum CollectorTiming {
    /// Full history sweep cadence while connected (matches the Mac bridge's
    /// `--history-sync` default). The band keeps ~4-5 days; repeated sweeps let
    /// the phone archive anything the band later drops.
    public static let historySweepInterval: TimeInterval = 1800
    /// Delay after characteristics are ready before the first sweep.
    public static let firstSweepDelay: TimeInterval = 1.2

    public static func sweepDue(now: Date, lastSweep: Date?) -> Bool {
        guard let lastSweep else { return true }
        return now.timeIntervalSince(lastSweep) >= historySweepInterval
    }
}
