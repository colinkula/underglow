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
        public var brightness: Int?
    }
    private enum Fade: Sendable {
        case blend(from: RGB, brightness: Int, start: Date, seconds: Double)
        case dip(brightness: Int, start: Date, seconds: Double)
        case rise(start: Date, seconds: Double)
    }

    public private(set) var scene: Scene?
    private var fade: Fade?
    private var phase = 0.0
    private var last = Date.distantPast
    /// What the keys show at this moment, for starting the next change from there.
    private var level = 0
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
            if case .dip = fade, sameLights { return Output() } // the dip ends at the new brightness anyway
            fade = nil
            return settled(now)
        }
        if let from = color, next.steady != nil {
            fade = .blend(from: from, brightness: level, start: now, seconds: seconds)
        } else if case .dip = fade {
            // Already on the way down: it will come back up as the new scene.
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
        func between(_ a: Int, _ b: Int, _ t: Double) -> Int { Int((Double(a) + Double(b - a) * t).rounded()) }
        switch fade {
        case .blend(let from, let brightness, let start, let seconds):
            let t = part(start, seconds), to = scene.steady ?? from
            if t >= 1 { fade = nil; return settled(now) }
            func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8(between(Int(a), Int(b), t)) }
            let mixed = RGB(mix(from.red, to.red), mix(from.green, to.green), mix(from.blue, to.blue))
            color = mixed
            level = between(brightness, scene.brightness, t)
            return Output(effect: Command.picture { _, _ in mixed }, brightness: level)
        case .dip(let brightness, let start, let seconds):
            let t = part(start, seconds)
            level = between(brightness, 0, t)
            color = nil
            guard t >= 1 else { return Output(brightness: level) }
            fade = .rise(start: now, seconds: seconds * 1.5)
            phase = 0
            return Output(effect: moving(now), brightness: 0)
        case .rise(let start, let seconds):
            let t = part(start, seconds)
            if t >= 1 { fade = nil; return settled(now) }
            level = between(0, scene.brightness, t)
            return Output(effect: scene.drawn == nil ? nil : moving(now), brightness: level)
        case nil:
            return Output(effect: scene.drawn == nil ? nil : moving(now))
        }
    }

    private mutating func settled(_ now: Date) -> Output {
        guard let scene else { return Output() }
        (level, color) = (scene.brightness, scene.steady)
        return Output(effect: moving(now), brightness: scene.brightness)
    }

    private mutating func moving(_ now: Date) -> [Command] {
        guard let scene else { return [] }
        guard let look = scene.drawn else { last = now; return scene.commands }
        phase += min(max(now.timeIntervalSince(last), 0), 0.25) / DrawnEffect.period(look)
        last = now
        return DrawnEffect.frame(look, phase: phase)
    }
}
