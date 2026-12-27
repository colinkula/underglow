// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The speeds the mouse's DPI button steps through, as the mouse stores them.
public struct DPISteps: Equatable, Sendable {
    public static let most = 5
    public static let range = 100...26000
    public var active: UInt8
    /// The mouse numbers its steps itself, so the numbers are kept as read.
    public var numbers: [UInt8]
    public var values: [Int]

    public init?(reply: [UInt8]) {
        guard reply.count >= 3 + 7 * Self.most else { return nil }
        let count = Int(reply[2])
        guard (1...Self.most).contains(count) else { return nil }
        active = reply[1]
        numbers = (0..<count).map { reply[3 + $0 * 7] }
        values = (0..<count).map { Int(reply[4 + $0 * 7]) << 8 | Int(reply[5 + $0 * 7]) }
        guard values.allSatisfy(Self.range.contains), Set(numbers).count == count else { return nil }
    }

    public mutating func add() {
        guard values.count < Self.most, let last = values.last, let number = numbers.max() else { return }
        numbers.append(number + 1)
        values.append(min(last * 2, Self.range.upperBound))
    }

    public mutating func removeLast() {
        guard values.count > 1 else { return }
        if active == numbers.last { active = numbers[0] }
        numbers.removeLast()
        values.removeLast()
    }
}
