import Foundation

public struct HistoryFeedResult: Sendable, Equatable {
    /// Records decoded from the packets in this call.
    public var records: [HistoryRecord] = []
    /// Continue frames the caller should write to the notify characteristic.
    public var continueFrames: [Data] = []
    public var completed: Bool = false
}

/// Reassembles a J2208 history download from raw notifications.
///
/// Behaviour mirrors the vendored collector:
/// - ignores packets not belonging to `opcode`;
/// - strips a trailing `<opcode> FF` pair (standalone or appended to the last
///   data packet) and marks the download complete;
/// - prompts `mode=2` every `continueEvery` data packets (50 by default) and
///   whenever the stream has been idle for `idleTimeout` via `idleCheck`.
///
/// `feed` is mutating because the accumulator keeps state; the app can hold it
/// in a class property or a view model. It is a value type and Sendable.
public struct HistoryAccumulator: Sendable {
    public let opcode: UInt8
    public let continueEvery: Int
    public let idleTimeout: TimeInterval

    public private(set) var packetCount: Int = 0
    public private(set) var records: [HistoryRecord] = []
    public private(set) var isComplete: Bool = false
    public private(set) var continuesSent: Int = 0
    public private(set) var droppedPacketCount: Int = 0

    private var lastReceipt: Date?

    public init(opcode: UInt8, continueEvery: Int = 50, idleTimeout: TimeInterval = 1.5) {
        self.opcode = opcode
        self.continueEvery = max(1, continueEvery)
        self.idleTimeout = max(0, idleTimeout)
    }

    public mutating func feed(_ packet: Data, now: Date = Date()) -> HistoryFeedResult {
        var result = HistoryFeedResult()
        guard !isComplete else { return result }
        guard packet.first.map({ $0 == opcode }) == true else {
            droppedPacketCount += 1
            return result
        }

        lastReceipt = now
        let (payload, completed) = HistoryTerminator.split(packet, opcode: opcode)

        if completed {
            isComplete = true
            if !payload.isEmpty {
                let decoded = HistoryRecordDecoder.records(payload, opcode: opcode)
                records.append(contentsOf: decoded)
                result.records = decoded
            }
            result.completed = true
            return result
        }

        guard !payload.isEmpty else { return result }

        let decoded = HistoryRecordDecoder.records(payload, opcode: opcode)
        records.append(contentsOf: decoded)
        result.records = decoded
        packetCount += 1

        if packetCount % continueEvery == 0 {
            continuesSent += 1
            result.continueFrames = [HistoryFrame.continueFrame(opcode)]
        }
        return result
    }

    /// Prompts for more data when the stream has been quiet for `idleTimeout`.
    /// Returns the continue frame to send, or nil when not idle/complete.
    public mutating func idleCheck(now: Date = Date()) -> Data? {
        guard !isComplete, let last = lastReceipt else { return nil }
        guard now.timeIntervalSince(last) >= idleTimeout else { return nil }
        continuesSent += 1
        lastReceipt = now
        return HistoryFrame.continueFrame(opcode)
    }

    public mutating func reset() {
        packetCount = 0
        records = []
        isComplete = false
        continuesSent = 0
        droppedPacketCount = 0
        lastReceipt = nil
    }
}

public struct HistoryDownload: Sendable {
    public let records: [HistoryRecord]
    public let dataPackets: Int
    public let continuesSent: Int
    public let completed: Bool
}

/// Convenience: decode an array of notifications (already captured, no timers).
public enum HistoryDownloader {
    public static func decode(packets: [Data],
                             opcode: UInt8,
                             continueEvery: Int = 50,
                             idleTimeout: TimeInterval = 1.5) -> HistoryDownload {
        var accumulator = HistoryAccumulator(opcode: opcode,
                                            continueEvery: continueEvery,
                                            idleTimeout: idleTimeout)
        for packet in packets {
            _ = accumulator.feed(packet)
        }
        return HistoryDownload(records: accumulator.records,
                               dataPackets: accumulator.packetCount,
                               continuesSent: accumulator.continuesSent,
                               completed: accumulator.isComplete)
    }
}