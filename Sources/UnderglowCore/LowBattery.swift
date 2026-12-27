// SPDX-License-Identifier: GPL-3.0-or-later

/// Decides when to warn about a battery: once per discharge, not every time it's read.
public struct LowBatteryAlert {
    private var warned = false
    public init() {}

    /// `threshold` 0 turns warnings off.
    public mutating func shouldWarn(_ battery: Battery, threshold: Int) -> Bool {
        if battery.isCharging || battery.percent > threshold + 5 { warned = false }
        guard threshold > 0, !battery.isCharging, battery.percent <= threshold, !warned else { return false }
        warned = true
        return true
    }
}
