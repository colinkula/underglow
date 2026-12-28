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

extension Keys {
    /// The same names by USB keyboard usage, which is what the keyboard itself sends.
    public static let usages: [UInt32: String] = {
        var out: [UInt32: String] = [
            0x27: "0", 0x28: "enter", 0x29: "esc", 0x2A: "backspace", 0x2B: "tab", 0x2C: "space", 0x2D: "-", 0x2E: "=", 0x2F: "[", 0x30: "]", 0x31: "\\",
            0x33: ";", 0x34: "'", 0x35: "`", 0x36: ",", 0x37: ".", 0x38: "/", 0x39: "caps", 0x4B: "page-up", 0x4C: "delete", 0x4E: "page-down",
            0x4F: "right", 0x50: "left", 0x51: "down", 0x52: "up", 0xE0: "control", 0xE1: "shift", 0xE2: "option", 0xE3: "command",
            0xE4: "right-control", 0xE5: "right-shift", 0xE6: "right-option", 0xE7: "right-command",
        ]
        for (i, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() { out[UInt32(4 + i)] = String(letter) }
        for digit in 1...9 { out[UInt32(0x1D + digit)] = String(digit) }
        return out
    }()
}

/// Where each key's light is: its name, and its place counting along the rows.
public struct KeyMap: Codable, Equatable, Sendable {
    public var places: [String: Int]
    /// Read off a real Reclusa Mini 65% (US) with the exercise. \\ really is wired in the row below its key.
    public static let reclusaMini65 = KeyMap([
        "esc": 0, "1": 1, "2": 2, "3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9, "0": 10, "-": 11, "=": 12, "backspace": 14,
        "tab": 16, "q": 17, "w": 18, "e": 19, "r": 20, "t": 21, "y": 22, "u": 23, "i": 24, "o": 25, "p": 26, "[": 27, "]": 28, "delete": 31,
        "caps": 32, "a": 34, "s": 35, "d": 36, "f": 37, "g": 38, "h": 39, "j": 40, "k": 41, "l": 42, ";": 43, "'": 44, "\\": 45, "enter": 46, "page-up": 47,
        "shift": 48, "z": 50, "x": 51, "c": 52, "v": 53, "b": 54, "n": 55, "m": 56, ",": 57, ".": 58, "/": 59, "right-shift": 61, "up": 62, "page-down": 63,
        "control": 64, "command": 65, "option": 66, "space": 70, "right-option": 74, "fn": 75, "right-control": 76, "left": 77, "down": 78, "right": 79,
    ])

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
