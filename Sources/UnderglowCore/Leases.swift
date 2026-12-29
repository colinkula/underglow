// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What another program asks the lights to show. Every request ends by itself.
public struct LightRequest: Codable, Equatable, Sendable {
    public var color: String?
    public var effect: Effect?
    /// 0-100: a bar across the keyboard, instead of an effect.
    public var progress: Int?
    /// Single keys, by name, over `color` for the rest (off if it's left out).
    public var keys: [String: String]?
    /// Something needs the person's attention. Goes ahead of ordinary requests.
    public var alert: Bool?
    public var seconds: Double?

    public init(color: String? = nil, effect: Effect? = nil, progress: Int? = nil, keys: [String: String]? = nil, alert: Bool? = nil, seconds: Double? = nil) {
        (self.color, self.effect, self.progress, self.keys, self.alert, self.seconds) = (color, effect, progress, keys, alert, seconds)
    }
}

extension LightRequest {
    /// Leaves out what changes many times a second, so an animation is one line in the log.
    var label: String {
        let what = keys != nil ? "single keys" : progress != nil ? "progress bar" : "\((effect ?? .solid).rawValue) \(color ?? "white")"
        return alert == true ? "alert, " + what : what
    }
}

public struct APIError: Error, Equatable {
    public let status: Int
    public let message: String
    public init(_ status: Int, _ message: String) { (self.status, self.message) = (status, message) }
}

extension RGB {
    static let named: [String: RGB] = [
        "white": RGB(255, 255, 255), "red": RGB(255, 59, 48), "orange": RGB(255, 136, 0), "amber": RGB(255, 160, 0),
        "yellow": RGB(255, 204, 0), "green": RGB(52, 199, 89), "blue": RGB(0, 122, 255), "purple": RGB(175, 82, 222), "pink": RGB(255, 45, 85),
    ]
    /// A name from the list above, or #RRGGBB.
    public init?(_ text: String) {
        if let match = Self.named[text.lowercased()] { self = match; return }
        let hex = text.hasPrefix("#") ? text.dropFirst() : text[...]
        guard hex.utf8.count == 6, hex.allSatisfy(\.isHexDigit), let value = UInt32(hex, radix: 16) else { return nil }
        self.init(UInt8(value >> 16), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF))
    }
}

/// Lights lent to other programs. Alerts first, then the newest request. When none is left, the
/// person's own lighting comes back.
public struct Leases {
    public struct Lease: Equatable, Sendable {
        public let app: String
        public let session: String
        public let commands: [Command]
        /// The color, if it's one steady color on every key.
        public let steady: RGB?
        public let isAlert: Bool
        /// What was asked for, for the log.
        public let label: String
        public let ends: Date
        let order: Int
    }

    public static let maximum = 32
    public static let longest: Double = 3600

    private var leases: [Lease] = []
    private var count = 0
    public init() {}

    public static func isValidName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.utf8.allSatisfy { ($0 | 0x20) >= 97 && ($0 | 0x20) <= 122 || $0 >= 48 && $0 <= 57 || [45, 46, 95].contains($0) }
    }

    public mutating func put(_ request: LightRequest, app: String, session: String, map: KeyMap = KeyMap(), now: Date = Date()) throws {
        guard Self.isValidName(app), Self.isValidName(session) else { throw APIError(400, "Names use letters, numbers, dots, dashes and underscores, up to 64.") }
        let seconds = request.seconds ?? 30
        guard seconds >= 0.5, seconds <= Self.longest else { throw APIError(400, "seconds must be 0.5 to 3600.") }
        guard let color = RGB(request.color ?? "white") else { throw APIError(400, "color must be #RRGGBB or one of: \(RGB.named.keys.sorted().joined(separator: ", ")).") }
        let commands: [Command]
        if let keys = request.keys {
            guard !map.places.isEmpty else { throw APIError(409, "Underglow doesn't know where the keys are yet. Open its settings, then Keyboard.") }
            guard keys.count <= map.places.count else { throw APIError(400, "That's more keys than the keyboard has.") }
            var lit: [Int: RGB] = [:]
            for (name, text) in keys {
                guard let place = map.places[name.lowercased()] else { throw APIError(400, "There's no key called \(name.prefix(20)). Keys: \(map.places.keys.sorted().joined(separator: " ")).") }
                guard let rgb = RGB(text) else { throw APIError(400, "\(text.prefix(20)) isn't a color.") }
                lit[place] = rgb
            }
            let rest = request.color == nil ? RGB(0, 0, 0) : color
            commands = Command.picture { row, column in lit[row * Command.columns + column] ?? rest }
        } else if let progress = request.progress {
            guard (0...100).contains(progress) else { throw APIError(400, "progress must be 0 to 100.") }
            commands = Command.progress(progress, color: color)
        } else {
            commands = [.effect(request.effect ?? .solid, color: color)]
        }
        expire(now: now)
        let old = leases.first { $0.app == app && $0.session == session }
        guard old != nil || leases.count < Self.maximum else { throw APIError(429, "Too many requests are active.") }
        leases.removeAll { $0.app == app && $0.session == session }
        // Renewing or updating keeps its place, so two busy programs don't make the lights flicker.
        let isAlert = request.alert ?? false
        if old == nil || old!.isAlert != isAlert { count += 1 }
        leases.append(Lease(app: app, session: session, commands: commands,
                            steady: request.keys == nil && request.progress == nil && (request.effect ?? .solid) == .solid ? color : nil, isAlert: isAlert, label: request.label, ends: now.addingTimeInterval(seconds),
                            order: old != nil && old!.isAlert == isAlert ? old!.order : count))
    }

    public func label(app: String, session: String) -> String? { leases.first { $0.app == app && $0.session == session }?.label }

    public mutating func remove(app: String, session: String) { leases.removeAll { $0.app == app && $0.session == session } }
    public mutating func removeAll(app: String) { leases.removeAll { $0.app == app } }
    public mutating func expire(now: Date = Date()) { leases.removeAll { $0.ends <= now } }

    public var nextEnd: Date? { leases.map(\.ends).min() }
    public var top: Lease? { leases.max { ($0.isAlert ? 1 : 0, $0.order) < ($1.isAlert ? 1 : 0, $1.order) } }
}

/// Turns a Claude Code hook event into lights. Uses only the event's name and kind, never the
/// prompt, the tool's input or its output.
public enum ClaudeCode {
    public static let app = "claude-code"
    public enum Action: Equatable { case show(LightRequest), clear, ignore }

    public static func action(for event: [String: Any]) -> Action {
        // A helper agent finishing a step says nothing about whether the main one is waiting.
        if event["agent_id"] != nil { return .ignore }
        let working = Action.show(LightRequest(color: "blue", effect: .breathe, seconds: 300))
        let needsYou = Action.show(LightRequest(color: "amber", effect: .breathe, alert: true, seconds: 1800))
        switch event["hook_event_name"] as? String {
        case "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "PermissionDenied": return working
        case "PreToolUse":
            return ["AskUserQuestion", "ExitPlanMode"].contains(event["tool_name"] as? String) ? needsYou : working
        case "PermissionRequest", "StopFailure": return needsYou
        case "Notification":
            return ["permission_prompt", "elicitation_dialog"].contains(event["notification_type"] as? String) ? needsYou : .ignore
        case "Stop": return .show(LightRequest(color: "green", effect: .solid, seconds: 4))
        case "Interrupt", "SessionEnd": return .clear
        default: return .ignore
        }
    }
}
