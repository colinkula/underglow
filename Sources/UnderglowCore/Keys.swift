// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Key names people can use, by macOS key code (US layout).
public enum Keys {
    public static let names: [UInt16: String] = [
        53: "esc", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0", 27: "-", 24: "=", 51: "backspace",
        48: "tab", 12: "q", 13: "w", 14: "e", 15: "r", 17: "t", 16: "y", 32: "u", 34: "i", 31: "o", 35: "p", 33: "[", 30: "]", 42: "\\",
        57: "caps", 0: "a", 1: "s", 2: "d", 3: "f", 5: "g", 4: "h", 38: "j", 40: "k", 37: "l", 41: ";", 39: "'", 36: "enter",
        56: "shift", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 45: "n", 46: "m", 43: ",", 47: ".", 44: "/", 60: "right-shift",
        59: "control", 58: "option", 55: "command", 49: "space", 54: "right-command", 61: "right-option", 62: "right-control", 63: "fn",
        123: "left", 124: "right", 125: "down", 126: "up", 117: "delete", 114: "insert", 115: "home", 119: "end", 116: "page-up", 121: "page-down",
        50: "`", 110: "menu",
    ]
}

/// Where each key's light is: its name, and its place counting along the rows.
public struct KeyMap: Codable, Equatable, Sendable {
    public var places: [String: Int]
    public init(_ places: [String: Int] = [:]) { self.places = places.filter { (0..<Command.rows * Command.columns).contains($0.value) } }
}

/// Learning where the keys are: one light at a time, and the person presses the key under it.
public struct KeyExercise: Equatable, Sendable {
    public private(set) var place = 0
    private var found: [Int: String] = [:]
    public static let total = Command.rows * Command.columns

    public init() {}
    public var isDone: Bool { place >= Self.total }
    public var count: Int { found.count }
    public var map: KeyMap { KeyMap(Dictionary(uniqueKeysWithValues: found.map { ($1, $0) })) }

    /// False if that key was already pressed for another light.
    public mutating func press(_ name: String) -> Bool {
        guard !isDone, !found.values.contains(name) else { return false }
        found[place] = name
        place += 1
        return true
    }
    /// No key is lit here.
    public mutating func skip() { if !isDone { place += 1 } }
    public mutating func back() {
        guard place > 0 else { return }
        place -= 1
        found[place] = nil
    }
    public var picture: [Command] {
        Command.picture { row, column in row * Command.columns + column == place ? RGB(255, 255, 255) : RGB(0, 0, 0) }
    }
}
