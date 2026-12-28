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
public struct Command: Equatable, Sendable {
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

    // Storage: 0 is temporary memory, 1 is saved on the device. The keyboard's saved memory is only
    // ever read. The mouse keeps its own speed settings, as it does with Razer's software.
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
    public static func brightness(percent: Int) -> Command { brightness(percent: Double(percent)) }
    /// The keyboard has 256 levels, so fades can use steps finer than one percent.
    public static func brightness(percent: Double) -> Command {
        let value = UInt8((min(max(percent, 0), 100) * 2.55).rounded())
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

    // Key depth. Profile 0 is the temporary copy the keyboard is using; the saved profiles are 1 to 5.
    public static func readKey(_ id: UInt8) -> Command { Command(0x02, 0x92, size: 80, [temporary, id, 0]) }
    public static func setKey(_ key: KeySetting) -> Command {
        Command(0x02, 0x12, size: 80, [temporary, key.id, 0, key.press, key.release] + key.action)
    }

    // Mouse
    public static let dpi = Command(0x04, 0x85, size: 7, [temporary])
    public static let dpiSteps = Command(0x04, 0x86, size: 0x26, [saved])
    public static let sleepTime = Command(0x07, 0x83, size: 2)

    /// `keep` saves it on the mouse. Without it the change is temporary, for while a slider moves.
    public static func setDPI(_ value: Int, keep: Bool) -> Command {
        let v = min(max(value, DPISteps.range.lowerBound), DPISteps.range.upperBound), high = UInt8(v >> 8), low = UInt8(v & 0xFF)
        return Command(0x04, 0x05, size: 7, [keep ? saved : temporary, high, low, high, low, 0, 0])
    }

    public static func setDPISteps(_ steps: DPISteps) -> Command {
        let each = zip(steps.numbers, steps.values).prefix(DPISteps.most).flatMap { number, value -> [UInt8] in
            let v = min(max(value, DPISteps.range.lowerBound), DPISteps.range.upperBound), high = UInt8(v >> 8), low = UInt8(v & 0xFF)
            return [number, high, low, high, low, 0, 0]
        }
        return Command(0x04, 0x06, size: 0x26, [saved, steps.active, UInt8(each.count / 7)] + each)
    }

    /// OpenRazer stops at 15 minutes. The keyboard took and kept up to an hour when tried; the mouse hasn't been tried past 15.
    public static func setSleepTime(seconds: Int, most: Int = 900) -> Command {
        let s = min(max(seconds, 60), min(most, 3600))
        return Command(0x07, 0x03, size: 2, [UInt8(s >> 8), UInt8(s & 0xFF)])
    }

    public static let rows = 5, columns = 16

    /// A picture for the keys, row by row. Held in temporary memory only: the keyboard can't save one.
    public static func picture(_ color: (_ row: Int, _ column: Int) -> RGB) -> [Command] {
        let rows = (0..<rows).map { row in
            Command(0x0F, 0x03, size: 0x47, [temporary, 0, UInt8(row), 0, UInt8(columns - 1)] + (0..<columns).flatMap { color(row, $0).forLEDs })
        }
        return rows + [Command(0x0F, 0x02, size: 12, [temporary, 0, 8])]
    }

    /// A bar that fills the keyboard from left to right.
    public static func progress(_ percent: Int, color: RGB) -> [Command] {
        let filled = Double(min(max(percent, 0), 100)) / 100 * Double(columns)
        return picture { _, column in
            // The leading column brightens gradually, so small steps still show. The rest glows faintly.
            let amount = min(max(filled - Double(column), 0), 1)
            func mix(_ value: UInt8) -> UInt8 { UInt8(Double(value) * (0.2 + 0.8 * amount)) }
            return RGB(mix(color.red), mix(color.green), mix(color.blue))
        }
    }
}

public enum Effect: String, Codable, CaseIterable, Sendable {
    case solid, breathe, spectrum, wave, off
    public var usesColor: Bool { self == .solid || self == .breathe }
    public var moves: Bool { self == .breathe || self == .spectrum || self == .wave }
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
