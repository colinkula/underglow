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

        // Put back what the app was showing, or else the keyboard's own saved lighting.
        if let data = UserDefaults.standard.data(forKey: "look"), let look = try? JSONDecoder().decode(Look.self, from: data) {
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

    private static func report(_ name: String, _ times: [Double]) {
        guard !times.isEmpty else { return print(name, "no replies") }
        let sorted = times.sorted()
        func at(_ p: Double) -> String { String(format: "%.1f", sorted[Int(Double(sorted.count - 1) * p)]) }
        print("\(name): \(sorted.count) writes, median \(at(0.5)) ms, 95% \(at(0.95)) ms, max \(at(1)) ms")
    }
}
