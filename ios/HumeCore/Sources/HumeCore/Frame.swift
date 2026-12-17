import Foundation

/// 16-byte J2208 command framing.
///
/// ```
/// byte[0]      opcode
/// bytes[1..14] arguments (zero padded)
/// byte[15]     checksum = sum(bytes 0..14) & 0xFF
/// ```
///
/// This is a truncated additive checksum, not a real CRC. Notifications are
/// variable length and are *not* checksummed; only commands use this framing.
public enum Frame {
    public static let length = 16

    /// Builds a 16-byte command packet with the trailing checksum.
    public static func packet(opcode: UInt8, _ args: UInt8...) -> Data {
        packet(opcode: opcode, args)
    }

    /// Array overload used internally when argument lists are built dynamically.
    static func packet(opcode: UInt8, _ args: [UInt8]) -> Data {
        precondition(args.count <= 14, "A J2208 command carries at most 14 argument bytes")
        var packet = Data(count: Frame.length)
        packet[0] = opcode
        for (index, arg) in args.prefix(14).enumerated() {
            packet[index + 1] = arg
        }
        packet[15] = checksum(packet)
        return packet
    }

    /// Additive checksum over every byte except the last.
    public static func checksum(_ packet: Data) -> UInt8 {
        guard !packet.isEmpty else { return 0 }
        var sum: UInt8 = 0
        for byte in packet.dropLast() {
            sum = sum &+ byte
        }
        return sum
    }

    public static func isValid(_ packet: Data) -> Bool {
        guard packet.count == Frame.length else { return false }
        return packet[packet.count - 1] == checksum(packet)
    }

    /// Reads one argument byte, or nil when the packet is too short.
    public static func argument(_ packet: Data, _ index: Int) -> UInt8? {
        guard packet.indices.contains(index) else { return nil }
        return packet[index]
    }
}

/// History download control frames: start / continue / delete and the terminator.
public enum HistoryFrame {
    public static let modeStart: UInt8 = 0
    public static let modeContinue: UInt8 = 2
    public static let modeDelete: UInt8 = 0x99

    /// Builds a 16-byte history request:
    /// `[op, mode, 0, 0, BCD yy mm dd (HH MM SS)]`.
    ///
    /// An all-zero date/time means "everything you have". For `0x51` (daily
    /// totals) the date is date-only at `+2..+4` and carries no time; pass
    /// `includeTime: false`.
    public static func request(opcode: UInt8,
                               mode: UInt8 = modeStart,
                               since: Date? = nil,
                               includeTime: Bool = true,
                               calendar: Calendar = HumeDate.calendar) -> Data {
        var args: [UInt8] = [mode, 0, 0]
        if let since = since {
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                     from: since)
            guard let year = components.year, let month = components.month, let day = components.day else {
                return request(opcode: opcode, mode: mode, includeTime: includeTime, calendar: calendar)
            }
            args.append(BCD.encode(year % 100))
            args.append(BCD.encode(month))
            args.append(BCD.encode(day))
            if includeTime {
                args.append(BCD.encode(components.hour ?? 0))
                args.append(BCD.encode(components.minute ?? 0))
                args.append(BCD.encode(components.second ?? 0))
            }
        } else if includeTime {
            args += [0, 0, 0, 0, 0, 0]
        } else {
            args += [0, 0, 0]
        }
        return Frame.packet(opcode: opcode, args)
    }

    /// mode 0: start from the beginning / everything stored.
    public static func start(_ opcode: UInt8) -> Data {
        request(opcode: opcode, mode: modeStart)
    }

    /// mode 2: continue after the last packet the band has sent.
    public static func continueFrame(_ opcode: UInt8) -> Data {
        request(opcode: opcode, mode: modeContinue)
    }

    /// mode 0x99: delete the stored range (writes to the band; use carefully).
    public static func delete(_ opcode: UInt8) -> Data {
        request(opcode: opcode, mode: modeDelete)
    }

    /// The end-of-data pair `<opcode> FF` as a 2-byte packet.
    public static func terminator(_ opcode: UInt8) -> Data {
        Data([opcode, 0xFF])
    }
}

/// End-of-data handling: `<opcode> FF`.
///
/// Usually a standalone 2-byte packet, but `0x51` appends the pair to the final
/// data packet. Matching only "last byte is 0xFF" would false-positive, so the
/// pair must be `<op>, 0xFF`.
public enum HistoryTerminator {
    public static func isTerminator(_ packet: Data, opcode: UInt8) -> Bool {
        packet.count == 2 && packet[0] == opcode && packet[1] == 0xFF
    }

    /// Splits a notification into `(payload, completed)`.
    /// When completed, `payload` is the data packet with the terminator pair
    /// removed (empty for a standalone terminator).
    public static func split(_ packet: Data, opcode: UInt8) -> (payload: Data, completed: Bool) {
        let terminator = Data([opcode, 0xFF])
        if packet == terminator {
            return (Data(), true)
        }
        if packet.count > 2, packet.suffix(2) == terminator {
            return (Data(packet.dropLast(2)), true)
        }
        return (packet, false)
    }
}