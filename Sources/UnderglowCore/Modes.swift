// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A named set of lights, and when it turns on by itself.
public struct Mode: Codable, Equatable, Identifiable, Sendable {
    public enum Trigger: Codable, Equatable, Sendable {
        case byHand
        /// Minutes after midnight. An end before the start runs past midnight.
        case times(start: Int, end: Int)
        /// Bundle identifiers: on while one of these is in front.
        case apps([String])
    }

    public var id: String
    public var name: String
    public var look: Look
    public var trigger: Trigger

    public init(id: String = UUID().uuidString, name: String, look: Look, trigger: Trigger = .byHand) {
        (self.id, self.name, self.look, self.trigger) = (id, name, look, trigger)
    }

    public static let everydayID = "everyday"
    public var isEveryday: Bool { id == Self.everydayID }

    public static func starting(with look: Look) -> [Mode] {
        [Mode(id: everydayID, name: "Everyday", look: look),
         Mode(id: "night", name: "Night", look: Look(effect: .solid, color: RGB(255, 140, 40), brightness: 20), trigger: .times(start: 22 * 60, end: 7 * 60))]
    }

    static func isWithin(_ minute: Int, _ start: Int, _ end: Int) -> Bool {
        start <= end ? (start..<end).contains(minute) : minute >= start || minute < end
    }

    /// What Auto picks: a mode for the app in front, then one for the time, then Everyday.
    public static func automatic(_ modes: [Mode], app: String?, minute: Int) -> Mode? {
        modes.first { if case .apps(let apps) = $0.trigger, let app { return apps.contains(app) }; return false }
            ?? modes.first { if case .times(let start, let end) = $0.trigger { return isWithin(minute, start, end) }; return false }
            ?? modes.first(where: \.isEveryday)
    }

    /// Minutes until a timed mode next starts or ends, or nil if none has times.
    public static func untilNextChange(_ modes: [Mode], minute: Int) -> Int? {
        modes.flatMap { mode -> [Int] in if case .times(let start, let end) = mode.trigger { return [start, end] }; return [] }
            .map { edge in let wait = (edge - minute + 1440) % 1440; return wait == 0 ? 1440 : wait }
            .min()
    }
}
