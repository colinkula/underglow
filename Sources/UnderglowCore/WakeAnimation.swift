// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A bright ring that grows from one key and leaves the person's color behind it.
public enum WakeAnimation {
    public enum Speed: String, CaseIterable, Sendable {
        case slow, normal, fast
        public var seconds: Double { switch self { case .slow: return 1.5; case .normal: return 0.8; case .fast: return 0.45 } }
    }
    static let band = 3.0
    /// The middle of the keyboard, for when the key isn't known.
    public static let middle = 2 * Command.columns + 7

    /// `progress` runs from 0 to 1. At 1 every key has its final color. `place` counts along the rows, as in `KeyMap`.
    public static func frame(_ progress: Double, color: RGB, from place: Int = middle) -> [Command] {
        let p = min(max(progress, 0), 1)
        let row0 = Double(place / Command.columns), column0 = Double(place % Command.columns)
        func distance(_ row: Double, _ column: Double) -> Double { hypot(row - row0, column - column0) }
        let bottom = Double(Command.rows - 1), right = Double(Command.columns - 1)
        let farthest = max(distance(0, 0), distance(0, right), distance(bottom, 0), distance(bottom, right))
        // Starts quickly and eases off, like a ripple.
        let front = (1 - (1 - p) * (1 - p)) * (farthest + band)
        return Command.picture { row, column in
            if p == 1 { return color }
            let behind = front - distance(Double(row), Double(column))
            if behind <= 0 { return RGB(0, 0, 0) }
            let glow = max(0, 1 - behind / band)
            func mix(_ v: UInt8) -> UInt8 { UInt8(Double(v) + (255 - Double(v)) * glow) }
            return RGB(mix(color.red), mix(color.green), mix(color.blue))
        }
    }
}
