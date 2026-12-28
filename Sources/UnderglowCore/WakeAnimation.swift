// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A bright band that sweeps across the keys and leaves the person's color behind it.
public enum WakeAnimation {
    public static let seconds = 0.7
    static let band = 3.0

    /// `progress` runs from 0 to 1. At 1 every key has its final color.
    public static func frame(_ progress: Double, color: RGB) -> [Command] {
        let front = min(max(progress, 0), 1) * (Double(Command.columns) + band)
        return Command.picture { row, column in
            // Lower rows trail a little, so the band leans.
            let behind = front - Double(column) - Double(row) * 0.25 * (1 - progress)
            if behind <= 0 { return RGB(0, 0, 0) }
            let glow = max(0, 1 - behind / band)
            func mix(_ v: UInt8) -> UInt8 { UInt8(Double(v) + (255 - Double(v)) * glow) }
            return RGB(mix(color.red), mix(color.green), mix(color.blue))
        }
    }
}
