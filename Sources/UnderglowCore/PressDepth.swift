// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One key as the keyboard stores it: how far to press, and what the key does. Only the first can
/// be changed here; what it does is sent back exactly as read.
public struct KeySetting: Equatable, Sendable {
    public let id: UInt8
    public var press: UInt8
    public var release: UInt8
    let action: [UInt8]

    /// From the reply to `Command.readKey`.
    public init?(reply: [UInt8], id: UInt8) {
        guard reply.count == 80, reply[0] == 0, reply[1] == id, reply[2] == 0, 7 + Int(reply[6]) <= 80, reply[3] > reply[4] else { return nil }
        self.id = id
        (press, release) = (reply[3], reply[4])
        action = Array(reply[5..<(7 + Int(reply[6]))])
    }

    public func pressing(_ depth: UInt8) -> KeySetting {
        var next = self
        next.press = PressDepth.clamp(depth)
        next.release = next.press - PressDepth.gap
        return next
    }
}

/// The keyboard's own units: more is deeper. How they relate to millimetres on this keyboard isn't
/// known for sure, so the app only says "light" and "firm".
public enum PressDepth {
    /// What every key had when this keyboard was new.
    public static let standard: UInt8 = 76
    /// Kept well inside what the keyboard takes, so no choice makes typing impossible.
    public static let lightest: UInt8 = 30, firmest: UInt8 = 180
    static let gap: UInt8 = 6
    static func clamp(_ depth: UInt8) -> UInt8 { min(max(depth, lightest), firmest) }

    /// The keyboard's number for each key, by the names in `Keys`. Checked against what each key types.
    /// Fn isn't here: the keyboard handles it itself.
    public static let ids: [String: UInt8] = [
        "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11, "-": 12, "=": 13, "backspace": 15,
        "tab": 16, "q": 17, "w": 18, "e": 19, "r": 20, "t": 21, "y": 22, "u": 23, "i": 24, "o": 25, "p": 26, "[": 27, "]": 28, "\\": 29,
        "caps": 30, "a": 31, "s": 32, "d": 33, "f": 34, "g": 35, "h": 36, "j": 37, "k": 38, "l": 39, ";": 40, "'": 41, "enter": 43,
        "shift": 44, "z": 46, "x": 47, "c": 48, "v": 49, "b": 50, "n": 51, "m": 52, ",": 53, ".": 54, "/": 55, "right-shift": 57,
        "control": 58, "option": 60, "space": 61, "right-option": 62, "right-control": 64, "command": 127,
        "delete": 76, "left": 79, "up": 83, "down": 84, "page-up": 85, "page-down": 86, "right": 89, "esc": 110,
    ]
}

/// The chosen depths: one for the whole keyboard, and any keys that differ.
public struct KeyDepths: Codable, Equatable, Sendable {
    public var all: UInt8 = PressDepth.standard
    public var keys: [String: UInt8] = [:]
    public init() {}

    public var isStandard: Bool { all == PressDepth.standard && keys.isEmpty }
    public func depth(of name: String) -> UInt8 { PressDepth.clamp(keys[name] ?? all) }

    /// An empty selection means the whole keyboard, which also clears single keys.
    public mutating func set(_ depth: UInt8, for selection: Set<String>) {
        let depth = PressDepth.clamp(depth)
        if selection.isEmpty { all = depth; keys = [:]; return }
        for name in selection where PressDepth.ids[name] != nil { keys[name] = depth == all ? nil : depth }
    }

    public var byID: [UInt8: UInt8] { Dictionary(uniqueKeysWithValues: PressDepth.ids.map { ($1, depth(of: $0)) }) }
}
