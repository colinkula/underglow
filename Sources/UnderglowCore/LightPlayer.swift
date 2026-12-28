// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One thing the keyboard can show.
public struct Scene: Equatable, Sendable {
    public var commands: [Command]
    public var brightness: Int
    /// The color, if every key holds one steady color.
    public var steady: RGB?
    /// Set when Underglow has to draw the movement itself.
    public var drawn: Look?

    public init(commands: [Command], brightness: Int, steady: RGB? = nil) { (self.commands, self.brightness, self.steady) = (commands, brightness, steady) }

    public init(_ look: Look) {
        commands = [look.effectCommand]
        brightness = look.brightness
        steady = look.effect == .solid ? look.color : nil
        if DrawnEffect.isNeeded(look) {
            drawn = look
            drawn?.brightness = 0 // so that brightness alone doesn't make it a different drawing
        }
    }
    var isPicture: Bool { commands.count > 1 }
}

/// Moves from one scene to the next without a jump. It only works out what to send; the app has
/// the clock. Two steady colors blend. Anything moving can't be blended, because the keyboard
/// doesn't say where in its movement it is, so those dip to dark and come back.
public struct LightPlayer: Sendable {
    public struct Output: Equatable, Sendable {
        public var effect: [Command]?
        public var brightness: Double?
    }
    private enum Fade: Sendable {
        case blend(from: RGB, brightness: Double, start: Date, seconds: Double)
        case dip(brightness: Double, start: Date, seconds: Double)
        case clear(start: Date, rise: Double)
        case settle(start: Date, rise: Double)
        case rise(start: Date, seconds: Double)
        /// Going dark, with the next effect not sent yet.
        var isDark: Bool { switch self { case .dip, .clear: return true; default: return false } }
    }

    static let clearing = 0.1, settling = 0.25
    static let black = Command.picture { _, _ in RGB(0, 0, 0) }

    public private(set) var scene: Scene?
    private var fade: Fade?
    private var phase = 0.0
    private var last = Date.distantPast
    /// What the keys show at this moment, for starting the next change from there.
    private var level = 0.0
    private var color: RGB?

    public init() {}
    /// Needs `tick` called about 30 times a second.
    public var isMoving: Bool { fade != nil || scene?.drawn != nil }

    /// `seconds` 0 changes at once, for following a slider.
    public mutating func show(_ next: Scene, seconds: Double = 0, now: Date = Date()) -> Output {
        let old = scene
        if old == next { return fade == nil ? settled(now) : Output() }
        scene = next
        let sameLights = old?.commands == next.commands && old?.drawn == next.drawn
        // Progress bars and pictures that change step by step shouldn't dip at every step.
        guard let old, seconds > 0, !sameLights, !(old.isPicture && next.isPicture) else {
            if fade?.isDark == true, sameLights { return Output() } // the dip ends at the new brightness anyway
            fade = nil
            return settled(now)
        }
        if let from = color, next.steady != nil {
            fade = .blend(from: from, brightness: level, start: now, seconds: seconds)
        } else if fade?.isDark == true {
            // Already on the way down: it will come back up as the new scene.
        } else if case .settle = fade {
            fade = .clear(start: now, rise: seconds * 0.55) // dark already, but the last effect was just sent
        } else {
            fade = .dip(brightness: level, start: now, seconds: seconds * 0.4)
        }
        return tick(now)
    }

    public mutating func tick(_ now: Date = Date()) -> Output {
        guard let scene else { return Output() }
        func part(_ start: Date, _ seconds: Double) -> Double {
            let t = min(max(now.timeIntervalSince(start) / max(seconds, 0.001), 0), 1)
            return t * t * (3 - 2 * t) // eases in and out
        }
        func mix(_ a: UInt8, _ b: UInt8, _ t: Double) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * t).rounded()) }
        let target = Double(scene.brightness)
        switch fade {
        case .blend(let from, let brightness, let start, let seconds):
            let t = part(start, seconds), to = scene.steady ?? from
            if t >= 1 { fade = nil; return settled(now) }
            let mixed = RGB(mix(from.red, to.red, t), mix(from.green, to.green, t), mix(from.blue, to.blue, t))
            color = mixed
            level = brightness + (target - brightness) * t
            return Output(effect: Command.picture { _, _ in mixed }, brightness: level)
        case .dip(let brightness, let start, let seconds):
            let t = part(start, seconds)
            // Squared, because eyes notice steps far more in dim light than in bright.
            level = brightness * (1 - t) * (1 - t)
            color = nil
            guard t >= 1 else { return Output(brightness: level) }
            fade = .clear(start: now, rise: seconds * 1.3)
            return Output(effect: Self.black, brightness: 0)
        case .clear(let start, let rise):
            guard now.timeIntervalSince(start) >= Self.clearing else { return Output() }
            fade = .settle(start: now, rise: rise)
            phase = 0
            return Output(effect: moving(now), brightness: 0)
        case .settle(let start, let rise):
            // The keyboard takes a moment to change effects. Coming up sooner shows the old one.
            if now.timeIntervalSince(start) >= Self.settling { fade = .rise(start: now, seconds: rise) }
            return Output(effect: scene.drawn == nil ? nil : moving(now))
        case .rise(let start, let seconds):
            let t = part(start, seconds)
            if t >= 1 { fade = nil; return settled(now) }
            level = target * t * t
            return Output(effect: scene.drawn == nil ? nil : moving(now), brightness: level)
        case nil:
            return Output(effect: scene.drawn == nil ? nil : moving(now))
        }
    }

    private mutating func settled(_ now: Date) -> Output {
        guard let scene else { return Output() }
        (level, color) = (Double(scene.brightness), scene.steady)
        return Output(effect: moving(now), brightness: level)
    }

    private mutating func moving(_ now: Date) -> [Command] {
        guard let scene else { return [] }
        guard let look = scene.drawn else { last = now; return scene.commands }
        phase += min(max(now.timeIntervalSince(last), 0), 0.25) / DrawnEffect.period(look)
        last = now
        return DrawnEffect.frame(look, phase: phase)
    }
}
