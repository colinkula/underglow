import CoreGraphics
import Foundation
import Testing
@testable import UnderglowCore

/// Answers like the real keyboard: right transaction ID only.
final class FakeLink: DeviceLink {
    let id: UInt8
    var silent = false
    var level: UInt8 = 229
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
        if request[6] == 7, request[7] == 0x84 { out[9] = 1 }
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

    @Test func everyWriteUsesTemporaryMemory() {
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
        #expect(link.closed)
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
