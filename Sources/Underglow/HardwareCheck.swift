// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UnderglowCore

/// `Underglow --check`: runs the real device code against the keyboard, prints timings, then puts
/// the lighting back. Changes temporary memory only.
@MainActor
enum HardwareCheck {
    static func run() -> Never {
        let worker = AppModel.makeKeyboardWorker()
        var state = DeviceState()
        var times: [Double] = [], failures = 0
        worker.onState = { state = $0 }
        worker.onWrite = { _, ok, ms in if ok { times.append(ms) } else { failures += 1 } }
        func wait(_ seconds: Double = 0.05) {
            worker.waitUntilIdle()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func read(_ command: Command) -> [UInt8]? {
            var out: [UInt8]?
            worker.read(command) { out = $0 }
            wait()
            return out
        }

        worker.reconnect()
        wait()
        print("keyboard:", state.connection, state.battery.map { "\($0.percent)% charging=\($0.isCharging)" } ?? "no battery reading")
        guard state.connection == .ready, let effect = read(.savedEffect), let brightness = read(.savedBrightness) else { exit(1) }

        for color in [RGB(0, 122, 255), RGB(255, 136, 0), RGB(175, 82, 222)] {
            worker.write(.effect(.solid, color: color), in: .effect)
            wait(0.6)
        }
        report("single changes", times); times = []
        // Like dragging the brightness slider quickly: 120 changes a second for 2 seconds.
        for step in 0..<240 {
            worker.write(.brightness(percent: 10 + abs(90 - step % 180)), in: .brightness)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
        }
        wait()
        report("slider drag", times)

        times = []
        for speed in [0, 0.5, 1] {
            worker.write(Look(effect: .wave, speed: speed).effectCommand, in: .effect)
            wait(2)
        }
        report("wave speeds, slow to fast", times)

        // Breathe at full speed, drawn here, for 3 seconds.
        times = []
        let fast = Look(effect: .breathe, color: RGB(0, 122, 255), speed: 1), begin = Date()
        while Date().timeIntervalSince(begin) < 3 {
            let phase = Date().timeIntervalSince(begin) / DrawnEffect.period(fast)
            worker.write(.effect(.solid, color: DrawnEffect.color(fast, phase: phase)), in: .effect)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 30))
        }
        wait()
        report("drawn breathe", times)

        // Make two keys firmer, then put every key back to what the app has chosen.
        var chosen = KeyDepths()
        if let data = UserDefaults(suiteName: "local.underglow")?.data(forKey: "depths"), let saved = try? JSONDecoder().decode(KeyDepths.self, from: data) { chosen = saved }
        var firmer = chosen
        firmer.set(chosen.depth(of: "caps") == 150 ? 140 : 150, for: ["caps"])
        firmer.set(chosen.depth(of: "right-control") == 150 ? 140 : 150, for: ["right-control"])
        func depths(_ d: KeyDepths) -> (changed: Int, refused: Int)? {
            var out: (changed: Int, refused: Int)?
            let start = Date()
            worker.setDepths(d.byID) { out = $0 }
            wait()
            print("key depths: \(out.map { "\($0.changed) changed, \($0.refused) refused" } ?? "no answer"), \(Int(Date().timeIntervalSince(start) * 1000)) ms for all \(d.byID.count) keys")
            return out
        }
        _ = depths(chosen)
        let made = depths(firmer), back = depths(chosen)
        if made?.changed != 2 || back?.changed != 2 || made?.refused != 0 { print("FAIL key depths"); failures += 1 }

        // Put back what the app was showing, or else the keyboard's own saved lighting.
        if let data = UserDefaults(suiteName: "local.underglow")?.data(forKey: "look"), let look = try? JSONDecoder().decode(Look.self, from: data) {
            worker.write(look.effectCommand, in: .effect)
            worker.write(look.brightnessCommand, in: .brightness)
        } else {
            if effect[2] == 1 { worker.write(.effect(.solid, color: RGB(fromLEDs: effect[6...8])), in: .effect) }
            worker.write(.brightness(percent: Int((Double(brightness[2]) / 2.55).rounded())), in: .brightness)
        }
        wait()
        let unchanged = read(.savedEffect) == effect && read(.savedBrightness) == brightness
        print("failures:", failures, "| saved lighting unchanged:", unchanged)
        exit(failures == 0 && unchanged ? 0 : 1)
    }

    /// Needs Input Monitoring, so start it through macOS with Underglow closed:
    /// `open -W --stdout out.txt Underglow.app --args --check-mouse`. Puts every setting back.
    static func runMouse() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        let worker = AppModel.makeMouseWorker()
        var state = DeviceState(), times: [Double] = [], failures = 0
        worker.onState = { state = $0 }
        worker.onWrite = { _, ok, ms in if ok { times.append(ms) } else { failures += 1 } }
        func wait() { worker.waitUntilIdle(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        func read(_ command: Command) -> [UInt8]? {
            var out: [UInt8]?
            worker.read(command) { out = $0 }
            wait()
            return out
        }
        func dpi() -> Int? { read(.dpi).map { Int($0[1]) << 8 | Int($0[2]) } }

        // It may be asleep: give someone 30 seconds to move it.
        let patience = Date().addingTimeInterval(30)
        repeat {
            worker.reconnect()
            wait()
            if state.connection != .ready { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
        } while state.connection != .ready && Date() < patience
        print("mouse:", state.connection, state.battery.map { "\($0.percent)%" } ?? "no battery reading")
        guard state.connection == .ready, let before = dpi(), let stepsBefore = read(.dpiSteps), let sleepBefore = read(.sleepTime),
              let steps = DPISteps(reply: stepsBefore) else { print("couldn't read its settings"); exit(1) }
        print("DPI \(before), button steps \(steps.values), active \(steps.active), numbers \(steps.numbers), sleeps after \(Int(sleepBefore[0]) << 8 | Int(sleepBefore[1])) s")

        var good = true
        func check(_ name: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", name); good = good && ok }
        for value in [800, 1600, 3200, 1250] { worker.write(.setDPI(value, keep: false), in: .dpi); wait(); check("temporary DPI \(value)", dpi() == value) }
        worker.write(.setDPI(before, keep: true), in: .dpi); wait()
        check("DPI put back", dpi() == before)
        var changed = steps
        if changed.values.count < DPISteps.most { changed.add() } else { changed.removeLast() }
        worker.write(.setDPISteps(changed), in: .dpiSteps); wait()
        check("changed button steps \(changed.values)", read(.dpiSteps).flatMap(DPISteps.init(reply:)) == changed)
        worker.write(.setDPISteps(steps), in: .dpiSteps); wait()
        check("button steps put back", read(.dpiSteps).flatMap(DPISteps.init(reply:)) == steps)
        let sleep = Int(sleepBefore[0]) << 8 | Int(sleepBefore[1])
        worker.write(.setSleepTime(seconds: sleep == 120 ? 180 : 120), in: .sleepTime); wait()
        check("changed sleep time", read(.sleepTime).map { Int($0[0]) << 8 | Int($0[1]) } == (sleep == 120 ? 180 : 120))
        worker.write(.setSleepTime(seconds: sleep), in: .sleepTime); wait()
        check("sleep time put back", read(.sleepTime).map { Array($0[0...1]) } == Array(sleepBefore[0...1]))
        if dpi() != before { worker.write(.setDPI(before, keep: true), in: .dpi); wait() }
        check("DPI still \(before)", dpi() == before)
        report("writes", times)
        exit(good && failures == 0 ? 0 : 1)
    }

    private static func report(_ name: String, _ times: [Double]) {
        guard !times.isEmpty else { return print(name, "no replies") }
        let sorted = times.sorted()
        func at(_ p: Double) -> String { String(format: "%.1f", sorted[Int(Double(sorted.count - 1) * p)]) }
        print("\(name): \(sorted.count) writes, median \(at(0.5)) ms, 95% \(at(0.95)) ms, max \(at(1)) ms")
    }
}
