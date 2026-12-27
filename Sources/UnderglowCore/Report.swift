// SPDX-License-Identifier: GPL-3.0-or-later
// The 90-byte Razer report, as documented by OpenRazer (GPL-2.0-or-later).
import Foundation

public struct Reply: Equatable {
    public enum Status: UInt8 { case new = 0, busy = 1, ok = 2, failed = 3, timeout = 4, unsupported = 5 }
    public let status: Status
    public let commandClass: UInt8
    public let commandID: UInt8
    public let arguments: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == Wire.size, let status = Status(rawValue: bytes[0]) else { return nil }
        // A finished reply with a bad checksum can't be trusted.
        if status == .ok, bytes[88] != Wire.checksum(bytes) { return nil }
        self.status = status
        commandClass = bytes[6]
        commandID = bytes[7]
        arguments = Array(bytes[8..<88])
    }
}

public enum Wire {
    public static let size = 90
    public static func checksum(_ bytes: [UInt8]) -> UInt8 { bytes[2..<88].reduce(0, ^) }
}

/// Something Underglow may send. The initializer is private, so the list below is the complete
/// allowlist: nothing else in the app, and nothing through the API, can build another command.
public struct Command: Equatable {
    public let commandClass: UInt8
    public let commandID: UInt8
    public let size: UInt8
    public let arguments: [UInt8]

    private init(_ commandClass: UInt8, _ commandID: UInt8, size: UInt8, _ arguments: [UInt8] = []) {
        self.commandClass = commandClass
        self.commandID = commandID
        self.size = size
        self.arguments = arguments
    }

    public var isRead: Bool { commandID & 0x80 != 0 }

    public func bytes(transactionID: UInt8) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Wire.size)
        out[1] = transactionID
        out[5] = size
        out[6] = commandClass
        out[7] = commandID
        out.replaceSubrange(8..<(8 + arguments.count), with: arguments)
        out[88] = Wire.checksum(out)
        return out
    }

    // Lighting storage: 0 is temporary memory. 1 is saved on the keyboard and is only ever read.
    private static let temporary: UInt8 = 0
    private static let saved: UInt8 = 1
    private static let backlight: UInt8 = 5

    // Reads
    public static let firmware = Command(0x00, 0x81, size: 2)
    public static let battery = Command(0x07, 0x80, size: 2)
    public static let charging = Command(0x07, 0x84, size: 2)
    public static let savedEffect = Command(0x0F, 0x82, size: 12, [saved, backlight])
    public static let savedBrightness = Command(0x0F, 0x84, size: 3, [saved, backlight])

    // Writes, temporary memory only
    public static func brightness(percent: Int) -> Command {
        let value = UInt8((Double(min(max(percent, 0), 100)) * 2.55).rounded())
        return Command(0x0F, 0x04, size: 3, [temporary, backlight, value])
    }

    public static func effect(_ effect: Effect, color: RGB, speed: Double = Look.standardSpeed) -> Command {
        let rgb = color.forLEDs
        let head = [temporary, backlight]
        switch effect {
        case .solid: return Command(0x0F, 0x02, size: 9, head + [1, 0, 0, 1] + rgb)
        case .breathe: return Command(0x0F, 0x02, size: 9, head + [2, 1, 0, 1] + rgb)
        case .spectrum: return Command(0x0F, 0x02, size: 6, head + [3, 0, 0, 0])
        case .wave: return Command(0x0F, 0x02, size: 6, head + [4, 1, WaveSpeed.byte(speed), 0])
        case .off: return Command(0x0F, 0x02, size: 6, head + [0, 0, 0, 0])
        }
    }
}

public enum Effect: String, Codable, CaseIterable, Sendable {
    case solid, breathe, spectrum, wave, off
    public var usesColor: Bool { self == .solid || self == .breathe }
}

public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var red, green, blue: UInt8
    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) { (self.red, self.green, self.blue) = (red, green, blue) }

    /// LEDs are linear and screens aren't, so without this correction orange looks yellow on the keys.
    public var forLEDs: [UInt8] {
        [red, green, blue].map { UInt8((pow(Double($0) / 255, 2.2) * 255).rounded()) }
    }

    /// The screen color for values read back from the keyboard. The reverse of `forLEDs`.
    public init(fromLEDs values: some Collection<UInt8>) {
        let v = values.map { UInt8((pow(Double($0) / 255, 1 / 2.2) * 255).rounded()) }
        self.init(v[0], v[1], v[2])
    }
}
