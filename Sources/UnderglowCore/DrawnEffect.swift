// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Breathe and Spectrum at speeds the keyboard has no setting for: Underglow works out the color
/// and sends it many times a second. At the standard speed the keyboard's own versions are used,
/// which cost nothing to run.
public enum DrawnEffect {
    /// Close enough to the middle of the slider to count as the standard speed.
    public static func snap(_ speed: Double) -> Double { abs(speed - Look.standardSpeed) < 0.05 ? Look.standardSpeed : speed }

    public static func isNeeded(_ look: Look) -> Bool {
        (look.effect == .breathe || look.effect == .spectrum) && snap(look.speed) != Look.standardSpeed
    }

    /// Seconds for one full round. Never faster than once a second, so it can't strobe.
    public static func period(_ look: Look) -> Double {
        let middle = look.effect == .breathe ? 4.0 : 12.0
        return middle * pow(4, 1 - 2 * min(max(look.speed, 0), 1))
    }

    /// The color at a point in the round, from 0 to 1.
    public static func color(_ look: Look, phase: Double) -> RGB {
        let p = phase - phase.rounded(.down)
        if look.effect == .breathe {
            let level = (1 - cos(2 * .pi * p)) / 2
            func dim(_ v: UInt8) -> UInt8 { UInt8((Double(v) * level).rounded()) }
            return RGB(dim(look.color.red), dim(look.color.green), dim(look.color.blue))
        }
        func channel(_ offset: Double) -> UInt8 {
            let h = (p + offset) - (p + offset).rounded(.down)
            return UInt8((min(max(abs(h * 6 - 3) - 1, 0), 1) * 255).rounded())
        }
        return RGB(channel(0), channel(2.0 / 3), channel(1.0 / 3))
    }
}
