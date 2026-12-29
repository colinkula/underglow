// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How the keyboard is lit.
public struct Look: Codable, Equatable, Sendable {
    public var effect: Effect
    public var color: RGB
    public var brightness: Int
    /// 0 is slowest, 1 is fastest. The keyboard can change Wave's; see `DrawnEffect` for the others.
    public var speed: Double

    public static let standardSpeed = 0.5

    public init(effect: Effect = .solid, color: RGB = RGB(255, 255, 255), brightness: Int = 100, speed: Double = Look.standardSpeed) {
        (self.effect, self.color, self.brightness, self.speed) = (effect, color, brightness, speed)
    }

    /// Fills in anything an older version didn't save, so an update never loses someone's lights.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(effect: try c.decodeIfPresent(Effect.self, forKey: .effect) ?? .solid,
                  color: try c.decodeIfPresent(RGB.self, forKey: .color) ?? RGB(255, 255, 255),
                  brightness: try c.decodeIfPresent(Int.self, forKey: .brightness) ?? 100,
                  speed: try c.decodeIfPresent(Double.self, forKey: .speed) ?? Look.standardSpeed)
    }

    /// For the log.
    public var label: String {
        let color = effect.usesColor ? String(format: " #%02X%02X%02X", color.red, color.green, color.blue) : ""
        let speed = effect == .solid || effect == .off ? "" : " speed \(Int((speed * 100).rounded()))%"
        return "\(effect.rawValue)\(color) brightness \(brightness)%\(speed)"
    }

    public var effectCommand: Command { .effect(effect, color: color, speed: speed) }
    public var brightnessCommand: Command { .brightness(percent: brightness) }
}

/// The keyboard's wave speed is a delay, so lower is faster. The range is MacRazer's, spaced so
/// each part of the slider feels like an equal change; the middle is Razer's own default.
public enum WaveSpeed {
    static let slowest = 200.0, fastest = 8.0
    public static func byte(_ speed: Double) -> UInt8 {
        UInt8((slowest * pow(fastest / slowest, min(max(speed, 0), 1))).rounded())
    }
    public static func speed(fromByte byte: UInt8) -> Double {
        min(max(log(Double(max(byte, 1)) / slowest) / log(fastest / slowest), 0), 1)
    }
}
