import XCTest
@testable import HumeCore

final class LiveStreamWatchdogTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // Compressed timers: a 0.4s idle threshold keeps the test window short, and
    // pollInterval must scale with it so a loop never sleeps past the threshold.
    private func compressed() -> LiveStreamWatchdog {
        LiveStreamWatchdog(idleThreshold: 0.4, reconnectThreshold: 2.0)
    }

    func testFreshConnectionDoesNotRearmImmediately() {
        var w = compressed()
        w.noteConnected(at: t0)
        XCTAssertEqual(w.evaluate(now: t0 + 0.1, connected: true, syncing: false), .none)
        XCTAssertEqual(w.restarts, 0)
    }

    func testRearmsAfterIdleThreshold() {
        var w = compressed()
        w.noteConnected(at: t0)
        XCTAssertEqual(w.evaluate(now: t0 + 0.5, connected: true, syncing: false), .rearm)
        XCTAssertEqual(w.restarts, 1)
    }

    func testFramesResetSilenceAndThrottleRearms() {
        var w = compressed()
        w.noteConnected(at: t0)
        w.noteFrame(at: t0 + 0.3)
        XCTAssertEqual(w.evaluate(now: t0 + 0.5, connected: true, syncing: false), .none)
        XCTAssertEqual(w.evaluate(now: t0 + 0.8, connected: true, syncing: false), .rearm)
        XCTAssertEqual(w.evaluate(now: t0 + 0.9, connected: true, syncing: false), .none)
        w.noteFrame(at: t0 + 1.0)
        XCTAssertEqual(w.evaluate(now: t0 + 1.5, connected: true, syncing: false), .rearm)
        XCTAssertEqual(w.restarts, 2)
    }

    func testOffWristZeroFramesStillCountAsLinkAlive() {
        var w = compressed()
        w.noteConnected(at: t0)
        // A well-formed 0x28 frame with HR=0 (off wrist) must be recorded by the
        // caller via noteFrame even though no sample gets stored.
        w.noteFrame(at: t0 + 0.3)
        w.noteFrame(at: t0 + 0.7)
        XCTAssertEqual(w.frameAge(at: t0 + 0.9) ?? -1, 0.2, accuracy: 0.001)
        XCTAssertEqual(w.evaluate(now: t0 + 0.9, connected: true, syncing: false), .none)
    }

    func testNoRearmDuringHistorySweepOrUserPause() {
        var w = compressed()
        w.noteConnected(at: t0)
        XCTAssertEqual(w.evaluate(now: t0 + 3, connected: true, syncing: true), .none)
        XCTAssertEqual(w.evaluate(now: t0 + 3, connected: true, syncing: false, paused: true), .none)
        XCTAssertEqual(w.evaluate(now: t0 + 3, connected: false, syncing: false), .none)
        XCTAssertEqual(w.restarts, 0)
    }

    func testSweepFinishedAlwaysResumesWhenConnected() {
        var w = compressed()
        w.noteConnected(at: t0)
        // Independent of isLive-style flags that the sweep may have cleared.
        XCTAssertEqual(w.sweepFinished(at: t0 + 2, connected: true), .rearm)
        XCTAssertEqual(w.restarts, 1)
        XCTAssertEqual(w.frameAge(at: t0 + 2.1) ?? -1, 0.1, accuracy: 0.001)
        XCTAssertEqual(w.sweepFinished(at: t0 + 2, connected: false), .none)
        XCTAssertEqual(w.restarts, 1)
    }

    func testPersistentSilenceRequestsReconnect() {
        var w = compressed()
        w.noteConnected(at: t0)
        for step in stride(from: 0.5, through: 1.6, by: 0.45) {
            _ = w.evaluate(now: t0 + step, connected: true, syncing: false)
        }
        XCTAssertGreaterThanOrEqual(w.restarts, 2)
        XCTAssertEqual(w.evaluate(now: t0 + 2.1, connected: true, syncing: false), .reconnect)
        XCTAssertEqual(w.reconnects, 1)
    }

    func testReconnectDoesNotRepeatEveryPoll() {
        var w = compressed()
        w.noteConnected(at: t0)
        for step in stride(from: 0.5, through: 1.6, by: 0.45) {
            _ = w.evaluate(now: t0 + step, connected: true, syncing: false)
        }
        XCTAssertEqual(w.evaluate(now: t0 + 2.1, connected: true, syncing: false), .reconnect)
        XCTAssertEqual(w.evaluate(now: t0 + 2.2, connected: true, syncing: false), .none)
        XCTAssertEqual(w.reconnects, 1)
    }

    func testMissingFrameTimestampRearmsOnce() {
        var w = compressed()
        XCTAssertEqual(w.frameAge(at: t0), nil)
        XCTAssertEqual(w.evaluate(now: t0, connected: true, syncing: false), .rearm)
        XCTAssertEqual(w.restarts, 1)
        XCTAssertEqual(w.evaluate(now: t0 + 0.1, connected: true, syncing: false), .none)
    }

    func testPollIntervalScalesWithIdleThreshold() {
        let w = LiveStreamWatchdog(idleThreshold: 0.2)
        XCTAssertLessThanOrEqual(w.pollInterval, 0.05)
        let normal = LiveStreamWatchdog()
        XCTAssertLessThanOrEqual(normal.pollInterval, normal.idleThreshold)
        XCTAssertEqual(normal.idleThreshold, 6)
    }

    func testSweepKeepsALongSilenceFromGoingFullyDark() {
        var w = compressed()
        w.noteConnected(at: t0)
        // A 20s sweep threshold applies even with a compressed idle threshold.
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 10, connected: true, threshold: 20), .none)
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 21, connected: true, threshold: 20), .rearm)
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 22, connected: true, threshold: 20), .none)
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 42, connected: true, threshold: 20), .rearm)
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 42, connected: false, threshold: 20), .none)
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 42, connected: true, paused: true, threshold: 20), .none)
        XCTAssertEqual(w.restarts, 2)
        w.noteFrame(at: t0 + 50)
        XCTAssertEqual(w.evaluateDuringSweep(now: t0 + 55, connected: true, threshold: 20), .none)
    }

    func testHistorySweepCadence() {
        XCTAssertTrue(CollectorTiming.sweepDue(now: t0, lastSweep: nil))
        XCTAssertFalse(CollectorTiming.sweepDue(now: t0 + 60, lastSweep: t0))
        XCTAssertTrue(CollectorTiming.sweepDue(now: t0 + CollectorTiming.historySweepInterval,
                                               lastSweep: t0))
        XCTAssertEqual(CollectorTiming.historySweepInterval, 1800)
    }
}
