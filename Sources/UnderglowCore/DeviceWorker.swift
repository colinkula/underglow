// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One open connection to a device. Only ever used from its worker's queue.
public protocol DeviceLink: AnyObject {
    /// Sends 90 bytes and returns the matching finished reply, or nil if none came.
    func exchange(_ request: [UInt8]) -> Reply?
    func close()
}

public enum OpenResult {
    case links([DeviceLink])
    case missing
    case needsPermission
}

public struct Battery: Equatable, Sendable {
    public var percent: Int
    public var isCharging: Bool
    public init(percent: Int, isCharging: Bool) { (self.percent, self.isCharging) = (percent, isCharging) }

    /// The device reports 0-255, and 0 when it doesn't know yet.
    public init?(raw: UInt8, charging: Bool) {
        guard raw > 0 else { return nil }
        self.init(percent: Int((Double(raw) / 2.55).rounded()), isCharging: charging)
    }

    /// Around charging, the keyboard sometimes claims 100% when it's far from full. No battery
    /// gains more than about 2% a minute, so a faster rise isn't believed.
    public func canFollow(_ last: Battery, after seconds: Double) -> Bool {
        Double(percent - last.percent) <= 5 + max(0, seconds) / 60 * 2
    }
}

public enum Connection: Equatable, Sendable {
    case missing          // nothing plugged in
    case needsPermission  // macOS blocks it until Input Monitoring is allowed
    case asleep           // the dongle is there, the device isn't answering
    case ready
}

public struct DeviceState: Equatable, Sendable {
    public var connection: Connection
    /// The last known level. Kept while the device sleeps or is unplugged.
    public var battery: Battery?
    public init(connection: Connection = .missing, battery: Battery? = nil) {
        (self.connection, self.battery) = (connection, battery)
    }
}

/// What a write changes. At most one write per slot waits at a time: the newest wins.
public enum Slot: Hashable, Sendable { case effect, brightness, dpi, dpiSteps, sleepTime }

public struct PendingWrites {
    private var order: [Slot] = []
    private var commands: [Slot: [Command]] = [:]
    public init() {}
    public var isEmpty: Bool { order.isEmpty }
    public mutating func put(_ new: [Command], in slot: Slot) {
        if commands.updateValue(new, forKey: slot) == nil { order.append(slot) }
    }
    public mutating func next() -> (Slot, [Command])? {
        guard !order.isEmpty else { return nil }
        let slot = order.removeFirst()
        return (slot, commands.removeValue(forKey: slot)!)
    }
}

/// Owns one device. All traffic goes through one serial queue, and writes go ahead of reads.
/// Callbacks arrive on the main queue.
public final class DeviceWorker: @unchecked Sendable {
    public var onState: ((DeviceState) -> Void)?
    /// A write finished: whether the device took it, and how long it took from request to reply.
    public var onWrite: ((Slot, Bool, Double) -> Void)?

    /// Something worth recording that changes nothing on screen.
    public var onNote: ((String) -> Void)?

    private let queue: DispatchQueue
    private let open: () -> OpenResult
    private let transactionIDs: [UInt8]

    private let lock = NSLock()
    private var pending = PendingWrites()
    private var requestedAt: [Slot: DispatchTime] = [:]
    private var depthTicket = 0

    // Queue only
    private var link: DeviceLink?
    private var transactionID: UInt8 = 0
    private var state = DeviceState()
    private var published: DeviceState?
    private var batteryReadAt = Date.distantPast
    private var ignored: Battery?
    private var confirmed: [Slot: [Command]] = [:]

    public init(label: String, transactionIDs: [UInt8], open: @escaping () -> OpenResult) {
        queue = DispatchQueue(label: "underglow.\(label)", qos: .userInitiated)
        self.transactionIDs = transactionIDs
        self.open = open
    }

    public func write(_ command: Command, in slot: Slot) { write([command], in: slot) }

    /// Several commands that make one change, such as a picture's rows. Sent together, in order.
    public func write(_ commands: [Command], in slot: Slot) {
        lock.withLock {
            pending.put(commands, in: slot)
            requestedAt[slot] = .now()
        }
        queue.async { self.drainWrites() }
    }

    public func refreshBattery() {
        queue.async { self.readBattery() }
    }

    /// Notices a charging cable quickly: one small question, and the level only if the answer changed.
    public func checkCharging() {
        queue.async {
            guard self.link != nil, self.state.connection == .ready, let last = self.state.battery else { return }
            guard let reply = self.send(.charging) else { return self.publish() }
            if reply.status == .ok, (reply.arguments[1] != 0) != last.isCharging { self.readBattery() }
        }
    }

    /// Drops the old connection and opens the device again: after a plug, unplug or wake.
    /// `completion` runs on the main queue with whether the device answers.
    public func reconnect(completion: ((Bool) -> Void)? = nil) {
        queue.async {
            self.disconnect()
            let ready = self.connect()
            if ready { self.readBattery() }
            self.publish()
            if let completion { DispatchQueue.main.async { completion(ready) } }
        }
    }

    /// Asks only whether the device is awake, for noticing sleep and waking quickly.
    /// `completion` runs on the main queue.
    public func checkAwake(completion: @escaping () -> Void) {
        queue.async {
            if self.connect() { _ = self.send(.firmware) }
            self.publish()
            DispatchQueue.main.async(execute: completion)
        }
    }

    /// A one-off read, for showing what the device already has.
    public func read(_ command: Command, completion: @escaping ([UInt8]?) -> Void) {
        precondition(command.isRead)
        queue.async {
            let reply = self.connect() ? self.send(command) : nil
            DispatchQueue.main.async { completion(reply?.status == .ok ? reply?.arguments : nil) }
        }
    }

    /// Makes the keys match `depths` (by key number), changing only the ones that differ. Lights go
    /// first between keys, so they stay quick. `completion` gets how many changed and how many
    /// wouldn't, or nil if the keyboard didn't answer. A newer call replaces one still running.
    public func setDepths(_ depths: [UInt8: UInt8], completion: @escaping ((changed: Int, refused: Int)?) -> Void) {
        let ticket = lock.withLock { depthTicket += 1; return depthTicket }
        queue.async {
            var changed = 0, refused = 0
            for (id, depth) in depths.sorted(by: { $0.key < $1.key }) {
                if self.lock.withLock({ self.depthTicket != ticket }) { return }
                if !self.lock.withLock({ self.pending.isEmpty }) { self.drainWrites() }
                guard self.connect(), let reply = self.send(.readKey(id)) else {
                    self.publish()
                    return DispatchQueue.main.async { completion(nil) }
                }
                guard reply.status == .ok, let now = KeySetting(reply: reply.arguments, id: id) else { refused += 1; continue }
                let wanted = now.pressing(depth)
                if now == wanted { continue }
                let took = self.send(.setKey(wanted))?.status == .ok
                    && self.send(.readKey(id)).flatMap({ KeySetting(reply: $0.arguments, id: id) }) == wanted
                if took { changed += 1 } else { refused += 1 }
            }
            self.publish()
            DispatchQueue.main.async { completion((changed, refused)) }
        }
    }

    /// Waits for everything queued so far. For tests.
    public func waitUntilIdle() { queue.sync {} }

    // MARK: Queue only

    private func connect() -> Bool {
        if let link {
            if state.connection == .ready { return true }
            // Asleep on a connection that's still open: one quick question is enough. If it was
            // unplugged instead, the USB monitor calls reconnect().
            guard link.exchange(Command.firmware.bytes(transactionID: transactionID))?.status == .ok else { return false }
            state.connection = .ready
            confirmed = [:]
            return true
        }
        switch open() {
        case .missing:
            state.connection = .missing // the level is kept, for when it's plugged back in
        case .needsPermission:
            state.connection = .needsPermission
        case .links(let links):
            // On its cable a device may show up twice, and which ID it answers to varies by
            // connection, so use the first combination that answers.
            for candidate in links {
                for id in transactionIDs where candidate.exchange(Command.firmware.bytes(transactionID: id))?.status == .ok {
                    links.filter { $0 !== candidate }.forEach { $0.close() }
                    link = candidate
                    transactionID = id
                    state.connection = .ready
                    confirmed = [:]
                    return true
                }
            }
            links.forEach { $0.close() }
            state.connection = .asleep
        }
        return false
    }

    private func disconnect() {
        link?.close()
        link = nil
        confirmed = [:]
    }

    /// One retry, then the device counts as asleep.
    private func send(_ command: Command) -> Reply? {
        guard let link else { return nil }
        let request = command.bytes(transactionID: transactionID)
        for _ in 0..<2 {
            if let reply = link.exchange(request), reply.status != .timeout { return reply }
        }
        confirmed = [:]
        state.connection = .asleep
        return nil
    }

    private func drainWrites() {
        while let (slot, commands, since) = lock.withLock({ () -> (Slot, [Command], DispatchTime)? in
            guard let (slot, commands) = pending.next() else { return nil }
            return (slot, commands, requestedAt[slot] ?? .now())
        }) {
            if confirmed[slot] == commands { finish(slot, true, since); continue }
            let ok = connect() && changes(from: confirmed[slot], to: commands).allSatisfy { send($0)?.status == .ok }
            confirmed[slot] = ok ? commands : nil
            finish(slot, ok, since)
        }
        publish()
    }

    /// While one picture follows another, the keyboard only needs the rows that differ. It's
    /// already showing pictures, so the command that starts that isn't needed again either.
    private func changes(from old: [Command]?, to new: [Command]) -> [Command] {
        guard let old, new.count > 1, old.count == new.count, old.last == new.last else { return new }
        return zip(old, new).filter { $0 != $1 }.map(\.1)
    }

    private func finish(_ slot: Slot, _ ok: Bool, _ since: DispatchTime) {
        let ms = Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e6
        DispatchQueue.main.async { self.onWrite?(slot, ok, ms) }
    }

    private func readBattery() {
        defer { publish() }
        guard connect() else { return }
        guard let level = send(.battery), level.status == .ok else { return }
        // Someone may be dragging a slider: let that through between the two reads.
        if !lock.withLock({ pending.isEmpty }) { drainWrites() }
        guard let charging = send(.charging), charging.status == .ok else { return }
        guard let battery = Battery(raw: level.arguments[1], charging: charging.arguments[1] != 0) else { return }
        let now = Date()
        if let last = state.battery, !battery.canFollow(last, after: now.timeIntervalSince(batteryReadAt)) {
            let note = "ignored an impossible battery reading: \(battery.percent)% charging=\(battery.isCharging), was \(last.percent)%"
            if ignored != battery { DispatchQueue.main.async { self.onNote?(note) } }
            ignored = battery
            return
        }
        ignored = nil
        state.battery = battery
        batteryReadAt = now
    }

    private func publish() {
        guard published != state else { return }
        published = state
        let state = state
        DispatchQueue.main.async { self.onState?(state) }
    }
}
