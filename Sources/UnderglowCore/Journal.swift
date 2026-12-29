// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Underglow's own record of what happened, so odd behaviour can be looked up afterwards. One plain
/// text file a day in ~/Library/Logs/Underglow, readable only by this user. It holds events, never
/// which keys were pressed or what was typed. Writing happens in the background.
public final class Journal: @unchecked Sendable {
    public enum Area: String, CaseIterable, Sendable { case app, keyboard, mouse, lights, api, settings, mark }

    public static let daysKept = 14
    public static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Underglow", isDirectory: true)

    private let folder: URL
    private let largestDay: Int
    private let queue = DispatchQueue(label: "underglow.journal", qos: .utility)

    // Queue only
    private var file: FileHandle?
    private var day = ""
    private var size = 0
    private var limits: [Area: Limit] = [:]
    private lazy var clock = Self.formatter("yyyy-MM-dd HH:mm:ss.SSS")

    public init(folder: URL = Journal.folder, largestDay: Int = 2_000_000) { (self.folder, self.largestDay) = (folder, largestDay) }

    public func write(_ area: Area, _ message: String, at date: Date = Date()) {
        queue.async { self.add(area, message, date) }
    }

    /// Waits until everything so far is written.
    public func flush() { queue.sync {} }

    /// Whether the newest file ends without the line a normal quit leaves. False if there's no file.
    public func endedAbruptly() -> Bool {
        queue.sync {
            guard let last = Self.days(in: folder).last, let text = try? String(contentsOf: last, encoding: .utf8),
                  let line = text.split(separator: "\n").last else { return false }
            return !line.hasSuffix(Self.goodbye)
        }
    }
    public static let goodbye = "[app] quit"

    // MARK: Queue only

    /// At most 30 lines in 10 seconds for each area, so nothing that repeats can flood the file.
    struct Limit {
        private var start = Date.distantPast
        private var count = 0
        private(set) var skipped = 0
        /// Whether to write this one, and how many were left out before it.
        mutating func allows(_ now: Date) -> (Bool, Int) {
            var left = 0
            if abs(now.timeIntervalSince(start)) >= 10 { (left, start, count, skipped) = (skipped, now, 0, 0) }
            count += 1
            if count > 30 { skipped += 1; return (false, 0) }
            return (true, left)
        }
    }

    private func add(_ area: Area, _ message: String, _ date: Date) {
        let (allowed, left) = limits[area, default: Limit()].allows(date)
        // Moments the person marked, and starts and quits, always go in.
        guard allowed || area == .mark || area == .app else { return }
        let stamp = clock.string(from: date)
        if left > 0 { put("\(stamp) [\(area.rawValue)] (\(left) more like these left out)") }
        put("\(stamp) [\(area.rawValue)] \(Self.oneLine(message))", always: area == .mark || area == .app)
    }

    private func put(_ line: String, always: Bool = false) {
        let today = String(line.prefix(10))
        if today != day { open(today) }
        guard let file else { return }
        let data = Data((line + "\n").utf8)
        if size + data.count > largestDay, !always {
            guard size < largestDay else { return }
            size = largestDay
            try? file.write(contentsOf: Data("\(line.prefix(23)) [app] today's log is full\n".utf8))
            return
        }
        size += data.count
        // A full disk or a deleted folder must never disturb the app.
        do { try file.write(contentsOf: data) } catch { self.file = nil; day = "" }
    }

    private func open(_ today: String) {
        try? file?.close()
        file = nil
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent("\(today).log")
        let descriptor = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        size = ((try? files.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
        day = today
        for old in Self.days(in: folder).dropLast(Self.daysKept) { try? files.removeItem(at: old) }
    }

    /// Names can come from other programs, so they can't be allowed to fake a line.
    static func oneLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029 ? " " : $0 }).prefix(400))
    }

    // MARK: Reading

    /// The day files, oldest first. Ignores anything else in the folder.
    static func days(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}\.log$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func lines(from start: Date, to end: Date, area: Area? = nil, in folder: URL = Journal.folder) -> [String] {
        let clock = formatter("yyyy-MM-dd HH:mm:ss.SSS")
        // Lines start with the time, so comparing text compares times.
        let (first, last) = (clock.string(from: start), clock.string(from: end))
        return days(in: folder)
            .filter { (first.prefix(10)...last.prefix(10)).contains($0.lastPathComponent.prefix(10)) }
            .flatMap { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
            .filter { $0.prefix(23) >= first && $0.prefix(23) <= last && (area == nil || $0.dropFirst(24).hasPrefix("[\(area!.rawValue)]")) }
    }

    /// Understands "15:04", "3:04pm", "3pm" (the most recent one) and "2026-12-29 15:04".
    public static func moment(_ text: String, now: Date = Date()) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            if let date = formatter(format).date(from: text) { return date }
        }
        let calendar = Calendar.current
        for format in ["HH:mm:ss", "HH:mm", "h:mma", "h:mm a", "ha", "h a"] {
            guard let time = formatter(format).date(from: text.uppercased()) else { continue }
            let c = calendar.dateComponents([.hour, .minute, .second], from: time)
            guard let today = calendar.date(bySettingHour: c.hour!, minute: c.minute!, second: c.second!, of: now) else { return nil }
            return today <= now ? today : calendar.date(byAdding: .day, value: -1, to: today)
        }
        return nil
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.isLenient = false
        f.dateFormat = format
        return f
    }
}
