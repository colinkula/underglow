import CoreGraphics
import Foundation
import Testing
@testable import UnderglowCore

/// Answers like the real keyboard: right transaction ID only.
final class FakeLink: DeviceLink {
    let id: UInt8
    var silent = false
    var level: UInt8 = 229
    var charging = true
    var sent: [[UInt8]] = []
    var closed = false
    var onExchange: (() -> Void)?
    init(id: UInt8 = 0x80) { self.id = id }
    func exchange(_ request: [UInt8]) -> Reply? {
        sent.append(request)
        onExchange?()
        guard !silent else { return nil }
        var out = request
        out[0] = request[1] == id ? 2 : 4
        if request[6] == 7, request[7] == 0x80 { out[9] = level }
        if request[6] == 7, request[7] == 0x84 { out[9] = charging ? 1 : 0 }
        out[88] = Wire.checksum(out)
        return Reply(bytes: out)
    }
    func close() { closed = true }
    var writes: [[UInt8]] { sent.filter { $0[7] & 0x80 == 0 } }
}

func worker(_ link: FakeLink, ids: [UInt8] = [0x80]) -> DeviceWorker {
    DeviceWorker(label: "test", transactionIDs: ids) { .links([link]) }
}

@Suite struct Reports {
    @Test func batteryRequestMatchesTheOneTheKeyboardAnswered() {
        let bytes = Command.battery.bytes(transactionID: 0x80)
        #expect(bytes.count == 90)
        #expect(Array(bytes[0..<8]) == [0, 0x80, 0, 0, 0, 2, 7, 0x80])
        #expect(bytes[88] == 2 ^ 7 ^ 0x80)
    }

    @Test func everyKeyboardWriteUsesTemporaryMemory() {
        let writes = Effect.allCases.map { Command.effect($0, color: RGB(255, 255, 255)) } + [.brightness(percent: 50)]
        for write in writes {
            #expect(!write.isRead)
            #expect(write.arguments[0] == 0)
        }
    }

    @Test func solidColorLayout() {
        #expect(Command.effect(.solid, color: RGB(255, 0, 0)).arguments == [0, 5, 1, 0, 0, 1, 255, 0, 0])
    }

    @Test func waveSpeed() {
        #expect(WaveSpeed.byte(0) == 200)
        #expect(WaveSpeed.byte(0.5) == 0x28) // Razer's default sits in the middle
        #expect(WaveSpeed.byte(1) == 8)
        #expect(WaveSpeed.byte(7) == 8)
        #expect(abs(WaveSpeed.speed(fromByte: 0x28) - 0.5) < 0.01)
        #expect(Look(effect: .wave, speed: 1).effectCommand.arguments == [0, 5, 4, 1, 8, 0])
    }

    @Test func lightsSavedByTheFirstVersionStillLoad() throws {
        let old = Data(#"{"effect":"breathe","color":{"red":1,"green":2,"blue":3},"brightness":40}"#.utf8)
        #expect(try JSONDecoder().decode(Look.self, from: old) == Look(effect: .breathe, color: RGB(1, 2, 3), brightness: 40))
    }

    @Test func brightnessIsClamped() {
        #expect(Command.brightness(percent: 400).arguments[2] == 255)
        #expect(Command.brightness(percent: -4).arguments[2] == 0)
    }

    @Test func colorsReadBackRoundTrip() {
        for leds in [[0x44, 0xD6, 0x2C], [0, 128, 255], [1, 9, 200]] as [[UInt8]] {
            let again = RGB(fromLEDs: leds).forLEDs
            #expect(zip(leds, again).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        }
    }

    @Test func corruptRepliesAreRejected() {
        var bytes = Command.battery.bytes(transactionID: 0x80)
        bytes[0] = 2
        #expect(Reply(bytes: bytes) != nil)
        bytes[9] = 99
        #expect(Reply(bytes: bytes) == nil)
        #expect(Reply(bytes: [1, 2, 3]) == nil)
    }

    @Test func batteryPercent() {
        #expect(Battery(raw: 224, charging: true)?.percent == 88)
        #expect(Battery(raw: 255, charging: false)?.percent == 100)
        #expect(Battery(raw: 0, charging: false) == nil)
    }

    @Test func impossibleRisesAreNotBelieved() {
        let low = Battery(percent: 28, isCharging: true), full = Battery(percent: 100, isCharging: false)
        #expect(!full.canFollow(low, after: 8 * 60)) // seen on the real keyboard
        #expect(full.canFollow(low, after: 3 * 3600)) // charged while nobody was looking
        #expect(full.canFollow(Battery(percent: 98, isCharging: true), after: 5))
        #expect(low.canFollow(full, after: 0)) // a false 100% is corrected at once
    }
}

@Suite struct Worker {
    @Test func newestWriteWins() {
        let link = FakeLink()
        let w = worker(link)
        // Hold the queue on its first exchange while a slider is dragged.
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var held = false
        link.onExchange = { if !held { held = true; started.signal(); release.wait() } }
        w.reconnect()
        started.wait()
        for percent in 1...100 { w.write(.brightness(percent: percent), in: .brightness) }
        release.signal()
        w.waitUntilIdle()
        #expect(link.writes.count == 1)
        #expect(link.writes.last?[10] == 255)
    }

    @Test func unchangedWritesAreSkipped() {
        let link = FakeLink()
        let w = worker(link)
        for _ in 0..<3 { w.write(.brightness(percent: 40), in: .brightness); w.waitUntilIdle() }
        #expect(link.writes.count == 1)
    }

    @Test func reconnectSendsAgain() {
        let link = FakeLink()
        let w = worker(link)
        w.write(.brightness(percent: 40), in: .brightness)
        w.waitUntilIdle()
        w.reconnect()
        w.write(.brightness(percent: 40), in: .brightness)
        w.waitUntilIdle()
        #expect(link.writes.count == 2)
    }

    @Test func findsTheTransactionIDThatAnswers() {
        let link = FakeLink(id: 0x1F)
        let w = worker(link, ids: [0x80, 0x9F, 0x1F])
        w.write(.brightness(percent: 40), in: .brightness)
        w.waitUntilIdle()
        #expect(link.writes.last?[1] == 0x1F)
    }

    @Test func comesBackAfterTheHubIsReplugged() async {
        let link = FakeLink()
        let plugged = Box(true)
        let w = DeviceWorker(label: "test", transactionIDs: [0x80]) { plugged.value ? .links([link]) : .missing }
        let states = Box<[DeviceState]>([])
        w.onState = { states.value.append($0) }
        w.reconnect()
        w.waitUntilIdle()
        plugged.value = false
        w.reconnect()
        w.waitUntilIdle()
        (plugged.value, link.silent) = (true, true) // the dongle is back before the mouse is
        w.reconnect()
        w.refreshBattery()
        w.waitUntilIdle()
        link.silent = false
        w.refreshBattery()
        w.waitUntilIdle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(states.value.map(\.connection) == [.ready, .missing, .asleep, .ready])
        #expect(states.value.allSatisfy { $0.battery?.percent == 90 }) // never forgets the level
        #expect(Status.Device(states.value[1]).battery == nil)
    }

    @Test func noticesTheCableWithOneQuestion() async {
        let link = FakeLink()
        link.charging = false
        let w = worker(link)
        let states = Box<[DeviceState]>([])
        w.onState = { states.value.append($0) }
        w.refreshBattery()
        w.waitUntilIdle()
        let before = link.sent.count
        w.checkCharging()
        w.waitUntilIdle()
        #expect(link.sent.count - before == 1)
        link.charging = true
        w.checkCharging()
        w.waitUntilIdle()
        // A false 100% on the way doesn't replace what's known.
        (link.level, link.charging) = (102, true)
        w.refreshBattery()
        w.waitUntilIdle()
        (link.level, link.charging) = (255, false)
        w.checkCharging()
        w.waitUntilIdle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(states.value.map(\.battery) == [Battery(percent: 90, isCharging: false), Battery(percent: 90, isCharging: true), Battery(percent: 40, isCharging: true)])
    }

    @Test func keepsTheLastLevelWhileAsleep() async {
        let link = FakeLink()
        let w = worker(link)
        let states = Box<[DeviceState]>([])
        w.onState = { states.value.append($0) }
        w.refreshBattery()
        w.waitUntilIdle()
        link.silent = true
        w.refreshBattery()
        w.waitUntilIdle()
        await MainActor.run {}
        try? await Task.sleep(for: .milliseconds(50))
        #expect(states.value.first == DeviceState(connection: .ready, battery: Battery(percent: 90, isCharging: true)))
        #expect(states.value.last == DeviceState(connection: .asleep, battery: Battery(percent: 90, isCharging: true)))
        #expect(!link.closed) // kept open, so waking is noticed with one question
        link.silent = false
        let before = link.sent.count
        w.checkAwake {}
        w.waitUntilIdle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(states.value.last?.connection == .ready)
        #expect(link.sent.count - before == 2)
    }
}

final class Box<T>: @unchecked Sendable { var value: T; init(_ value: T) { self.value = value } }

@Suite struct Alerts {
    @Test func warnsOncePerDischarge() {
        var alert = LowBatteryAlert()
        func at(_ percent: Int, charging: Bool = false) -> Bool {
            alert.shouldWarn(Battery(percent: percent, isCharging: charging), threshold: 15)
        }
        #expect(!at(16))
        #expect(at(15))
        #expect(!at(14))
        #expect(!at(16)) // jitter around the line doesn't warn twice
        #expect(!at(15))
        #expect(!at(15, charging: true))
        #expect(at(12))
    }

    @Test func zeroMeansOff() {
        var alert = LowBatteryAlert()
        let warned = alert.shouldWarn(Battery(percent: 1, isCharging: false), threshold: 0)
        #expect(!warned)
    }
}

@Suite struct Scrolling {
    func wheel(_ lines: Int32, trackpad: Bool = false) -> CGEvent {
        CGEvent(scrollWheelEvent2Source: nil, units: trackpad ? .pixel : .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!
    }
    func values(_ e: CGEvent) -> [Double] {
        [Double(e.getIntegerValueField(.scrollWheelEventDeltaAxis1)), Double(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)),
         e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)]
    }

    @Test func flipReversesEveryValue() {
        let event = wheel(3), before = values(event)
        ScrollRule(flip: true).apply(to: event)
        #expect(values(event) == before.map { -$0 })
        #expect(before[0] == 3)
    }

    @Test func steadyIgnoresSpeed() {
        for lines in [1, 2, 9, 40] as [Int32] {
            let down = wheel(-lines), up = wheel(lines)
            ScrollRule(linesPerClick: 5).apply(to: down)
            ScrollRule(flip: true, linesPerClick: 5).apply(to: up)
            #expect(values(down) == [-5, -50, -5])
            #expect(values(up) == [-5, -50, -5])
        }
    }

    @Test func trackpadIsUntouched() {
        let event = wheel(37, trackpad: true), before = values(event)
        ScrollRule(flip: true, linesPerClick: 5).apply(to: event)
        #expect(values(event) == before)
    }

    @Test func isFarFasterThanItsTarget() {
        let event = wheel(3), rule = ScrollRule(flip: true, linesPerClick: 5)
        let start = DispatchTime.now()
        for _ in 0..<10_000 { rule.apply(to: event) }
        let each = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 / 10_000
        print("scroll rule: \(each * 1000) microseconds each")
        #expect(each < 0.1) // the target is 1 ms
    }
}

@Suite struct LeaseTests {
    let start = Date(timeIntervalSince1970: 1000)

    @Test func alertsGoFirstThenTheNewest() throws {
        var l = Leases()
        try l.put(LightRequest(color: "blue", seconds: 60), app: "a", session: "1", now: start)
        try l.put(LightRequest(color: "amber", alert: true, seconds: 10), app: "b", session: "1", now: start)
        try l.put(LightRequest(color: "green", seconds: 60), app: "c", session: "1", now: start)
        #expect(l.top?.app == "b")
        l.expire(now: start.addingTimeInterval(11))
        #expect(l.top?.app == "c")
        l.remove(app: "c", session: "1")
        #expect(l.top?.app == "a")
        l.expire(now: start.addingTimeInterval(61))
        #expect(l.top == nil)
    }

    @Test func renewingDoesNotJumpAhead() throws {
        var l = Leases()
        try l.put(LightRequest(color: "blue"), app: "a", session: "1", now: start)
        try l.put(LightRequest(color: "green"), app: "b", session: "1", now: start)
        try l.put(LightRequest(color: "red"), app: "a", session: "1", now: start)
        #expect(l.top?.app == "b")
    }

    @Test func badRequestsAreRefused() {
        var l = Leases()
        func status(_ r: LightRequest, app: String = "a") -> Int? {
            do { try l.put(r, app: app, session: "s", now: start); return nil } catch { return (error as? APIError)?.status }
        }
        #expect(status(LightRequest(color: "#12345")) == 400)
        #expect(status(LightRequest(color: "#+12345")) == 400)
        #expect(status(LightRequest(progress: 101)) == 400)
        #expect(status(LightRequest(seconds: 99999)) == 400)
        #expect(status(LightRequest(seconds: .nan)) == 400)
        #expect(status(LightRequest(), app: "../x") == 400)
        #expect(status(LightRequest(), app: "") == 400)
        for i in 0..<Leases.maximum { #expect(status(LightRequest(), app: "app\(i)") == nil) }
        #expect(status(LightRequest(), app: "one-more") == 429)
    }

    @Test func progressFillsFromTheLeft() {
        let commands = Command.progress(50, color: RGB(255, 255, 255))
        #expect(commands.count == 6)
        #expect(commands.allSatisfy { !$0.isRead && $0.arguments[0] == 0 })
        let row = commands[0].arguments
        #expect(row[5 + 7 * 3] == 255)
        #expect(row[5 + 8 * 3] < 20)
    }
}

@Suite struct ClaudeLights {
    func action(_ name: String, _ more: [String: Any] = [:]) -> ClaudeCode.Action {
        ClaudeCode.action(for: more.merging(["hook_event_name": name]) { $1 })
    }
    func color(_ a: ClaudeCode.Action) -> String? { if case .show(let r) = a { return r.color }; return nil }

    @Test func states() {
        #expect(color(action("UserPromptSubmit")) == "blue")
        #expect(color(action("PermissionRequest")) == "amber")
        #expect(color(action("PreToolUse", ["tool_name": "AskUserQuestion"])) == "amber")
        #expect(color(action("PostToolUse", ["tool_name": "Bash"])) == "blue")
        #expect(color(action("Stop")) == "green")
        #expect(action("SessionEnd") == .clear)
        #expect(action("Interrupt") == .clear)
        #expect(color(action("StopFailure")) == "amber")
    }
    @Test func quietOnes() {
        #expect(action("Notification", ["notification_type": "idle_prompt"]) == .ignore)
        #expect(action("PostToolUse", ["agent_id": "x"]) == .ignore)
        #expect(action("SomethingNew") == .ignore)
    }
}

@Suite struct Server {
    func parse(_ text: String) -> HTTPRequest.Parsed { HTTPRequest.parse(Data(text.utf8)) }
    func status(_ p: HTTPRequest.Parsed) -> Int? { if case .bad(let e) = p { return e.status }; return nil }

    @Test func parsing() {
        #expect(parse("GET /v1/status HTTP/1.1\r\n\r\n") == .ready(HTTPRequest(method: "GET", path: ["v1", "status"], body: Data())))
        #expect(parse("PUT /a HTTP/1.1\r\nContent-Length: 5\r\n\r\nab") == .needsMore)
        #expect(status(parse("GET /v1/status HTTP/1.1\r\nOrigin: https://x.com\r\n\r\n")) == 403)
        #expect(status(parse("PUT /a HTTP/1.1\r\nContent-Length: 999999\r\n\r\n")) == 413)
        #expect(status(parse("PUT /a HTTP/1.1\r\nContent-Length: -1\r\n\r\n")) == 400)
        #expect(status(parse("hello\r\n\r\n")) == 400)
        #expect(status(parse(String(repeating: "x", count: 9000))) == 413)
    }

    @Test func roundTripIsPrivateAndQuick() throws {
        let path = NSTemporaryDirectory() + "ug-\(getpid())/api.sock"
        let server = SocketServer(path: path) { request, reply in reply(Answer(200, ["path": request.path.joined(separator: "/")])) }
        try server.start()
        defer { server.stop() }
        var info = stat()
        #expect(stat(path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(stat((path as NSString).deletingLastPathComponent, &info) == 0 && info.st_mode & 0o777 == 0o700)
        let start = DispatchTime.now()
        for _ in 0..<200 {
            let reply = SocketClient.send("GET", "/v1/x", socketPath: path)
            #expect(reply?.status == 200)
        }
        let each = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 / 200
        print("socket round trip: \(each) ms each")
        #expect(each < 10)
        #expect(SocketClient.send("GET", "/", socketPath: path + "x") == nil)
    }
}

@Suite struct MouseTests {
    let reply: [UInt8] = [1, 2, 3, 1, 1, 0x90, 1, 0x90, 0, 0, 2, 3, 0x20, 3, 0x20, 0, 0, 3, 6, 0x40, 6, 0x40, 0, 0] + [UInt8](repeating: 0, count: 56)

    @Test func stepsRoundTrip() throws {
        let steps = try #require(DPISteps(reply: reply))
        #expect(steps.values == [400, 800, 1600] && steps.active == 2)
        #expect(Command.setDPISteps(steps).arguments == Array(reply.prefix(24)))
    }
    @Test func addingAndRemoving() throws {
        var steps = try #require(DPISteps(reply: reply))
        for _ in 0..<9 { steps.add() }
        #expect(steps.values == [400, 800, 1600, 3200, 6400] && steps.numbers == [1, 2, 3, 4, 5])
        for _ in 0..<9 { steps.removeLast() }
        #expect(steps.values == [400] && steps.active == 1)
    }
    @Test func nonsenseIsRefused() {
        #expect(DPISteps(reply: []) == nil)
        #expect(DPISteps(reply: [UInt8](repeating: 0, count: 80)) == nil)
        #expect(DPISteps(reply: [UInt8](repeating: 255, count: 80)) == nil)
    }
    @Test func limits() {
        #expect(Command.setDPI(0, keep: false).arguments == [0, 0, 100, 0, 100, 0, 0])
        #expect(Command.setDPI(99999, keep: true).arguments == [1, 0x65, 0x90, 0x65, 0x90, 0, 0])
        #expect(Command.setSleepTime(seconds: 5).arguments == [0, 60])
    }
    @Test func onlyChosenButtonsAreTaken() {
        let pressed = Box<[Int64]>([])
        let tap = MouseTap { pressed.value.append($0) }
        func click(_ button: Int64, _ type: CGEventType) -> Bool {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center)!
            e.setIntegerValueField(.mouseEventButtonNumber, value: button)
            return tap.handle(type, e)
        }
        #expect(!click(3, .otherMouseDown))
        #expect(MouseTap.Rules(scroll: ScrollRule(flip: true)).events == 1 << CGEventType.scrollWheel.rawValue)
        #expect(MouseTap.Rules().events == 0)
    }
}

@Suite struct ModeTests {
    let modes = Mode.starting(with: Look()) + [Mode(id: "code", name: "Code", look: Look(), trigger: .apps(["dev.editor"])), Mode(id: "party", name: "Party", look: Look())]
    func auto(_ hour: Int, _ minute: Int = 0, app: String? = "other") -> String? { Mode.automatic(modes, app: app, minute: hour * 60 + minute)?.id }

    @Test func timesRunPastMidnight() {
        #expect(auto(21, 59) == "everyday")
        #expect(auto(22) == "night")
        #expect(auto(3) == "night")
        #expect(auto(6, 59) == "night")
        #expect(auto(7) == "everyday")
    }
    @Test func appsGoBeforeTimes() {
        #expect(auto(23, app: "dev.editor") == "code")
        #expect(auto(12, app: "dev.editor") == "code")
        #expect(auto(12, app: nil) == "everyday")
    }
    @Test func nextChange() {
        #expect(Mode.untilNextChange(modes, minute: 21 * 60) == 60)
        #expect(Mode.untilNextChange(modes, minute: 22 * 60) == 9 * 60)
        #expect(Mode.untilNextChange(modes, minute: 23 * 60) == 8 * 60)
        #expect(Mode.untilNextChange([modes[0]], minute: 0) == nil)
    }
    @Test func savesAndLoads() throws {
        #expect(try JSONDecoder().decode([Mode].self, from: JSONEncoder().encode(modes)) == modes)
    }
}

@Suite struct KeyTests {
    @Test func exercise() {
        var e = KeyExercise()
        e.skip()
        let presses = [e.press("esc"), e.press("esc"), e.press("1")]
        #expect(presses == [true, false, true])
        e.back()
        let again = e.press("2")
        #expect(again)
        #expect(e.map.places == ["esc": 1, "2": 2])
        for _ in 0..<200 { e.skip() }
        let late = e.press("q")
        #expect(e.isDone && e.count == 2 && !late)
    }
    @Test func singleKeys() throws {
        var l = Leases()
        let map = KeyMap(["w": 17, "a": 33, "broken": 999])
        #expect(map.places.count == 2)
        try l.put(LightRequest(keys: ["W": "#FFFFFF"]), app: "a", session: "s", map: map)
        let row = try #require(l.top).commands[1].arguments
        #expect(Array(row[5..<11]) == [0, 0, 0, 255, 255, 255])
        #expect(throws: APIError.self) { try l.put(LightRequest(keys: ["nope": "red"]), app: "a", session: "s", map: map) }
        #expect(throws: APIError.self) { try l.put(LightRequest(keys: ["w": "red"]), app: "a", session: "s") }
    }
    @Test func usbNamesMatchTheKeyboard() {
        #expect(Set(Keys.usages.values).count == Keys.usages.count)
        #expect(Set(KeyMap.reclusaMini65.places.keys).subtracting(Keys.usages.values) == ["fn"])
    }
    @Test func namesAreUnique() { #expect(Set(Keys.names.values).count == Keys.names.count) }
}

/// A keyboard that remembers its keys, with one that refuses changes.
final class FakeKeyboard: DeviceLink {
    var keys: [UInt8: [UInt8]] = [:]
    var stubborn: UInt8 = 0
    var writes: [[UInt8]] = []
    init() { for id in PressDepth.ids.values { keys[id] = [0, id, 0, 76, 70, 2, 2, 0, id] } }
    func exchange(_ request: [UInt8]) -> Reply? {
        var out = request
        out[0] = 2
        if request[6] == 2, request[7] == 0x92 { out.replaceSubrange(8..<17, with: keys[request[9]]!) }
        if request[6] == 2, request[7] == 0x12 {
            writes.append(request)
            if request[9] != stubborn { keys[request[9]] = Array(request[8..<17]) }
        }
        out[88] = Wire.checksum(out)
        return Reply(bytes: out)
    }
    func close() {}
}

@Suite struct Depths {
    @Test func onlyDifferentKeysAreWritten() async {
        let board = FakeKeyboard(), w = DeviceWorker(label: "test", transactionIDs: [0x80]) { .links([board]) }
        var d = KeyDepths()
        d.set(120, for: ["caps", "w"])
        let first = await withCheckedContinuation { c in w.setDepths(d.byID) { c.resume(returning: $0?.changed) } }
        #expect(first == 2)
        #expect(board.keys[30] == [0, 30, 0, 120, 114, 2, 2, 0, 30]) // deeper, and it still types the same thing
        #expect(board.writes.allSatisfy { $0[8] == 0 })               // never a saved profile
        let again = await withCheckedContinuation { c in w.setDepths(d.byID) { c.resume(returning: $0?.changed) } }
        #expect(again == 0)
        let reset = await withCheckedContinuation { c in w.setDepths(KeyDepths().byID) { c.resume(returning: $0?.changed) } }
        #expect(reset == 2 && board.keys[30]?[3] == 76)
    }
    @Test func refusalsAreCounted() async {
        let board = FakeKeyboard(), w = DeviceWorker(label: "test", transactionIDs: [0x80]) { .links([board]) }
        board.stubborn = 30
        var d = KeyDepths()
        d.set(100, for: [])
        let refused = await withCheckedContinuation { c in w.setDepths(d.byID) { c.resume(returning: $0?.refused) } }
        #expect(refused == 1)
    }
    @Test func choosing() {
        var d = KeyDepths()
        d.set(255, for: ["a"])
        #expect(d.depth(of: "a") == PressDepth.firmest && d.depth(of: "b") == 76)
        d.set(76, for: ["a"])
        #expect(d.isStandard)
        d.set(0, for: ["fn"])
        #expect(d.isStandard)
        d.set(50, for: [])
        #expect(d.byID.values.allSatisfy { $0 == 50 })
    }
    @Test func everyKeyIsDifferent() {
        #expect(Set(PressDepth.ids.values).count == PressDepth.ids.count)
        #expect(Set(PressDepth.ids.keys).union(["fn"]) == Set(KeyMap.reclusaMini65.places.keys))
    }
}

@Suite struct Waking {
    @Test func ringGrowsFromTheKey() {
        let color = RGB(255, 136, 0), space = KeyMap.reclusaMini65.places["space"]!
        func lit(_ p: Double, _ place: Int) -> Set<Int> {
            var out = Set<Int>()
            for (r, row) in WakeAnimation.frame(p, color: color, from: place).dropLast().enumerated() {
                for c in 0..<16 where row.arguments[5 + c * 3] > 0 { out.insert(r * 16 + c) }
            }
            return out
        }
        #expect(lit(0, space).isEmpty)
        let early = lit(0.06, space)
        #expect(early.contains(space) && !early.contains(0) && !early.contains(15) && early.count < 20)
        #expect(early.isSubset(of: lit(0.4, space)))
        for place in 0..<KeyExercise.total {
            #expect(WakeAnimation.frame(1, color: color, from: place) == Command.picture { _, _ in color })
            #expect(lit(0.99, place).count == KeyExercise.total)
        }
        #expect(WakeAnimation.frame(0.5, color: color).allSatisfy { $0.arguments[0] == 0 })
    }
    @Test func sleepTimerLimits() {
        #expect(Command.setSleepTime(seconds: 3600).arguments == [3, 0x84])
        #expect(Command.setSleepTime(seconds: 3600, most: 3600).arguments == [0x0E, 0x10])
        #expect(Command.setSleepTime(seconds: 99999, most: 99999).arguments == [0x0E, 0x10])
    }
}

@Suite struct Drawn {
    @Test func theMiddleUsesTheKeyboardsOwn() {
        #expect(!DrawnEffect.isNeeded(Look(effect: .breathe)))
        #expect(!DrawnEffect.isNeeded(Look(effect: .spectrum, speed: 0.53)))
        #expect(DrawnEffect.isNeeded(Look(effect: .breathe, speed: 0.2)))
        #expect(!DrawnEffect.isNeeded(Look(effect: .wave, speed: 0.2)))
        #expect(!DrawnEffect.isNeeded(Look(effect: .solid, speed: 0.2)))
    }
    @Test func fasterIsShorterAndNeverStrobes() {
        for effect in [Effect.breathe, .spectrum] {
            let periods = stride(from: 0.0, through: 1.0, by: 0.1).map { DrawnEffect.period(Look(effect: effect, speed: $0)) }
            #expect(periods == periods.sorted(by: >))
            #expect(periods.last! >= 1)
        }
        #expect(DrawnEffect.period(Look(effect: .breathe, speed: 99)) >= 1)
    }
    @Test func colors() {
        let breathe = Look(effect: .breathe, color: RGB(200, 100, 0), speed: 1)
        #expect(DrawnEffect.color(breathe, phase: 3) == RGB(200, 100, 0))
        #expect(DrawnEffect.color(breathe, phase: 0.5) == RGB(24, 12, 0)) // dimmest, but not off
        #expect(DrawnEffect.frame(breathe, phase: 0).count == Command.rows + 1)
        let spectrum = Look(effect: .spectrum, speed: 1)
        #expect(DrawnEffect.color(spectrum, phase: 0) == RGB(255, 0, 0))
        #expect(DrawnEffect.color(spectrum, phase: 1.0 / 3) == RGB(0, 255, 0))
        #expect(DrawnEffect.color(spectrum, phase: 2.0 / 3) == RGB(0, 0, 255))
    }
}

@Suite struct Player {
    let start = Date(timeIntervalSince1970: 0)
    func at(_ s: Double) -> Date { start.addingTimeInterval(s) }
    func first(_ o: LightPlayer.Output) -> [UInt8]? { o.effect.map { Array($0[0].arguments[5..<8]) } }

    @Test func steadyColorsBlend() {
        var p = LightPlayer()
        _ = p.show(Scene(Look(color: RGB(255, 0, 0), brightness: 100)), now: start)
        let still = p.isMoving
        #expect(!still)
        _ = p.show(Scene(Look(color: RGB(0, 0, 255), brightness: 20)), seconds: 1, now: start)
        let half = p.tick(at(0.5))
        #expect(half.brightness == 60)
        let mid = RGB(128, 0, 128).forLEDs
        #expect(zip(first(half)!, mid).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        let end = p.tick(at(1))
        #expect(end.effect == [Look(color: RGB(0, 0, 255)).effectCommand] && end.brightness == 20)
        #expect(!p.isMoving)
    }
    @Test func movingLightsDip() {
        var p = LightPlayer()
        _ = p.show(Scene(Look(effect: .wave, brightness: 80)), now: start)
        let begin = p.show(Scene(Look(effect: .spectrum, brightness: 50)), seconds: 1, now: start)
        #expect(begin.brightness == 80 && begin.effect == nil)
        var levels = [80.0], sent = [[Command]](), sentAt = 0.0, litAt = 0.0
        for i in 1...60 {
            let time = Double(i) / 40, o = p.tick(at(time))
            if let b = o.brightness { levels.append(b) }
            if let e = o.effect, e != sent.last { sent.append(e); sentAt = time }
            if sent.count == 2, litAt == 0, let b = o.brightness, b > 0 { litAt = time }
        }
        #expect(sent == [LightPlayer.black, [Look(effect: .spectrum).effectCommand]]) // cleared first, so the old one can't flash
        #expect(litAt - sentAt >= 0.25)
        #expect(levels.last == 50 && !p.isMoving)
        #expect(zip(levels, levels.dropFirst()).allSatisfy { abs($0 - $1) <= 13 }) // no jumps
    }
    @Test func changingYourMindWhileDarkShowsOnlyTheLast() {
        var p = LightPlayer()
        _ = p.show(Scene(Look(effect: .wave)), now: start)
        _ = p.show(Scene(Look(effect: .spectrum)), seconds: 1, now: start)
        _ = p.tick(at(0.2))
        _ = p.show(Scene(Look(effect: .breathe)), seconds: 1, now: at(0.2))
        var sent = [[Command]]()
        for i in 9...80 { if let e = p.tick(at(Double(i) / 40)).effect, e != sent.last { sent.append(e) } }
        #expect(sent == [LightPlayer.black, [Look(effect: .breathe).effectCommand]])
        #expect(!p.isMoving)
    }
    @Test func interruptedBlendContinuesFromThere() {
        var p = LightPlayer()
        _ = p.show(Scene(Look(color: RGB(200, 0, 0))), now: start)
        _ = p.show(Scene(Look(color: RGB(0, 0, 0))), seconds: 1, now: start)
        let before = first(p.tick(at(0.5)))
        let after = first(p.show(Scene(Look(color: RGB(0, 200, 0))), seconds: 1, now: at(0.5)))
        #expect(after == before)
    }
    @Test func slidersAndProgressAreImmediate() {
        var p = LightPlayer()
        _ = p.show(Scene(Look(brightness: 100)), now: start)
        let slid = p.show(Scene(Look(brightness: 30)), seconds: 1, now: start)
        #expect(slid.brightness == 30)
        _ = p.show(Scene(commands: Command.progress(10, color: RGB(0, 0, 255)), brightness: 30), now: start)
        let step = p.show(Scene(commands: Command.progress(20, color: RGB(0, 0, 255)), brightness: 30), seconds: 1, now: start)
        #expect(step.effect == Command.progress(20, color: RGB(0, 0, 255)) && !p.isMoving)
    }
    @Test func drawnEffectsKeepTheirPlaceWhenTheSpeedChanges() {
        var p = LightPlayer()
        _ = p.show(Scene(Look(effect: .spectrum, speed: 1)), now: start)
        var before = LightPlayer.Output()
        for i in 1...40 { before = p.tick(at(Double(i) / 40)) }
        let after = p.show(Scene(Look(effect: .spectrum, speed: 0.9)), now: at(1.0))
        #expect(p.isMoving && first(after) == first(before))
    }
    @Test func onlyChangedRowsAreSent() {
        let link = FakeLink(), w = worker(link)
        let red = Command.picture { _, _ in RGB(255, 0, 0) }
        w.write(red, in: .effect); w.waitUntilIdle()
        #expect(link.writes.count == 6)
        w.write(Command.picture { row, _ in row == 2 ? RGB(0, 0, 255) : RGB(255, 0, 0) }, in: .effect); w.waitUntilIdle()
        #expect(link.writes.count == 7 && link.writes.last?[10] == 2)
        w.write(.effect(.solid, color: RGB(1, 2, 3)), in: .effect); w.waitUntilIdle()
        w.write(red, in: .effect); w.waitUntilIdle()
        #expect(link.writes.count == 14) // after another effect, everything again
    }
}

/// Throws broken and random input at everything another program can reach. Passing means no crash
/// and nothing stored that breaks the limits.
@Suite struct Fuzz {
    @Test func apiSurvivesJunk() throws {
        var random = SystemRandomNumberGenerator()
        let body = ##"{"color":"#FF8800","seconds":3,"alert":true}"##
        let start = Array("PUT /v1/lights/a/b HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        var leases = Leases(), accepted = 0
        for _ in 0..<20_000 {
            var bytes = start
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                switch Int.random(in: 0...2, using: &random) {
                case 0: bytes[Int.random(in: 0..<bytes.count, using: &random)] = .random(in: 0...255, using: &random)
                case 1: bytes.remove(at: Int.random(in: 0..<bytes.count, using: &random))
                default: bytes.insert(.random(in: 0...255, using: &random), at: Int.random(in: 0...bytes.count, using: &random))
                }
            }
            guard case .ready(let r) = HTTPRequest.parse(Data(bytes)), r.path.count == 4,
                  let wanted = try? JSONDecoder().decode(LightRequest.self, from: r.body) else { continue }
            if (try? leases.put(wanted, app: r.path[2], session: r.path[3])) != nil { accepted += 1 }
        }
        print("junk requests that were still valid: \(accepted) of 20000")
        #expect(accepted > 100)
        if let top = leases.top {
            #expect(top.commands.allSatisfy { !$0.isRead && $0.arguments[0] == 0 && $0.commandClass == 0x0F })
            #expect(top.ends.timeIntervalSinceNow <= Leases.longest)
        }
    }
}

@Suite struct JournalTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
    let noon = Journal.moment("2026-12-29 12:00")!

    @Test func writesPrivateFilesAndFindsAMoment() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = Journal(folder: folder)
        journal.write(.lights, "early", at: noon.addingTimeInterval(-3600))
        journal.write(.lights, "wanted", at: noon)
        journal.write(.mouse, "other", at: noon)
        journal.write(.lights, "next day", at: noon.addingTimeInterval(86400))
        journal.flush()
        let found = Journal.lines(from: noon.addingTimeInterval(-600), to: noon.addingTimeInterval(600), in: folder)
        #expect(found == ["2026-12-29 12:00:00.000 [lights] wanted", "2026-12-29 12:00:00.000 [mouse] other"])
        #expect(Journal.lines(from: .distantPast, to: .distantFuture, area: .mouse, in: folder).isEmpty == false)
        #expect(Journal.days(in: folder).count == 2)
        let mode = { (path: String) in try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        #expect(try mode(folder.path) == 0o700)
        #expect(try mode(folder.appendingPathComponent("2026-12-29.log").path) == 0o600)
    }

    @Test func otherProgramsCannotFakeLines() {
        #expect(!Journal.oneLine("a\n2026-12-29 [app] fake\r\u{2028}\u{1B}[31m").contains { $0.isNewline || $0 == "\u{1B}" })
        #expect(Journal.oneLine(String(repeating: "x", count: 5000)).count == 400)
    }

    @Test func keepsTwoWeeksAndNothingElseIsTouched() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = folder.appendingPathComponent("notes.txt")
        try "keep".write(to: mine, atomically: true, encoding: .utf8)
        let journal = Journal(folder: folder)
        for day in 0..<20 { journal.write(.app, "x", at: noon.addingTimeInterval(Double(day) * 86400)) }
        journal.flush()
        #expect(Journal.days(in: folder).count == Journal.daysKept)
        #expect(FileManager.default.fileExists(atPath: mine.path))
    }

    @Test func floodsAreCut() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = Journal(folder: folder)
        for i in 0..<1000 { journal.write(.lights, "n\(i)", at: noon) }
        journal.write(.mark, "still here", at: noon)
        journal.write(.lights, "later", at: noon.addingTimeInterval(11))
        journal.flush()
        let lines = Journal.lines(from: .distantPast.addingTimeInterval(0), to: noon.addingTimeInterval(60), in: folder)
        #expect(lines.count == 33)
        #expect(lines.contains { $0.contains("970 more") })
        #expect(lines.contains { $0.contains("still here") })
    }

    @Test func aDayHasALargestSize() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = Journal(folder: folder, largestDay: 2000)
        for i in 0..<200 { journal.write(.lights, String(repeating: "y", count: 80), at: noon.addingTimeInterval(Double(i) * 11)) }
        journal.write(.mark, "still here", at: noon.addingTimeInterval(9999))
        journal.flush()
        let text = try String(contentsOf: folder.appendingPathComponent("2026-12-29.log"), encoding: .utf8)
        #expect(text.utf8.count < 2300)
        #expect(text.components(separatedBy: "log is full").count == 2)
        #expect(text.contains("still here"))
    }

    @Test func noticesACrash() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = Journal(folder: folder)
        #expect(!journal.endedAbruptly())
        journal.write(.app, "started", at: noon)
        journal.flush()
        #expect(journal.endedAbruptly())
        journal.write(.app, "quit", at: noon)
        journal.flush()
        #expect(!journal.endedAbruptly())
    }

    @Test func understandsTimes() {
        #expect(Journal.moment("12:00", now: noon) == noon)
        #expect(Journal.moment("12pm", now: noon) == noon)
        #expect(Journal.moment("12:01", now: noon) == noon.addingTimeInterval(60 - 86400))
        #expect(Journal.moment("3:04pm", now: noon) == Journal.moment("2026-12-28 15:04"))
        #expect(Journal.moment("soon", now: noon) == nil)
    }
}
