// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UnderglowCore

extension RGB {
    var color: Color { Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }
    init(_ color: Color) {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        func byte(_ v: CGFloat) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }
        self.init(byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 10) {
                DeviceRow(name: "Keyboard", symbol: "keyboard", state: model.keyboard, isSettling: model.isSettling)
                DeviceRow(name: "Mouse", symbol: "computermouse", state: model.mouse, isSettling: model.isSettling, allow: model.allowMouse)
            }
            if model.macRazerRunning {
                Notice(text: "MacRazer is open too. Quit it so the two don't get in each other's way.",
                       button: "Quit MacRazer", action: model.quitMacRazer)
            }
            Divider()
            HStack {
                Text("Mode")
                Spacer()
                Picker("Mode", selection: Binding(get: { model.chosenMode }, set: { model.chooseMode($0) })) {
                    Text(model.chosenMode == nil ? "Auto (\(model.modes.first { $0.id == model.activeMode }?.name ?? "Everyday"))" : "Auto").tag(String?.none)
                    Divider()
                    ForEach(model.modes) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            LightsView(model: model)
            Divider()
            SpeedView(model: model)
            Divider()
            HStack {
                Button("Settings…", action: openSettings)
                Spacer()
                Button("Lights Out", action: model.lightsOut)
                    .disabled(model.keyboard.connection != .ready || model.look.effect == .off || model.look.brightness == 0)
                    .help("Dark until you press a key")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 300)
    }
}

private struct DeviceRow: View {
    let name: String
    let symbol: String
    let state: DeviceState
    let isSettling: Bool
    var allow: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3).frame(width: 26).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if state.connection == .needsPermission, let allow {
                Button("Allow…", action: allow).controlSize(.small)
            } else if let battery = state.battery, state.connection != .missing {
                HStack(spacing: 4) {
                    if battery.isCharging { Image(systemName: "bolt.fill").font(.caption).foregroundStyle(.green) }
                    Text("\(battery.percent)%").monospacedDigit()
                        .foregroundStyle(battery.percent <= 15 && !battery.isCharging ? Color.red : .primary)
                }
                .opacity(state.connection == .asleep ? 0.5 : 1)
                .accessibilityElement()
                .accessibilityLabel("\(battery.percent) percent\(battery.isCharging ? ", charging" : "")")
            }
        }
    }

    private var note: String? {
        switch state.connection {
        case .ready: return state.battery?.isCharging == true ? "Charging" : nil
        case .asleep: return isSettling ? "Connecting…" : state.battery == nil ? "Not answering" : "Asleep"
        case .missing: return "Not connected"
        case .needsPermission: return "Needs Input Monitoring"
        }
    }
}

private struct LightsView: View {
    @ObservedObject var model: AppModel

    private static let swatches: [(String, RGB)] = [
        ("White", RGB(255, 255, 255)), ("Warm white", RGB(255, 200, 140)), ("Red", RGB(255, 59, 48)),
        ("Orange", RGB(255, 136, 0)), ("Green", RGB(52, 199, 89)), ("Blue", RGB(0, 122, 255)), ("Purple", RGB(175, 82, 222)),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Lights")
                // On the same line, so the panel keeps its size as programs come and go.
                if let borrower = model.borrower {
                    Text(AppModel.displayName(borrower)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityLabel("In use by \(AppModel.displayName(borrower))")
                }
                Spacer()
                Picker("Effect", selection: Binding(get: { model.look.effect }, set: { new in model.setLook { $0.effect = new } })) {
                    Text("Solid").tag(Effect.solid)
                    Text("Breathe").tag(Effect.breathe)
                    Text("Spectrum").tag(Effect.spectrum)
                    Text("Wave").tag(Effect.wave)
                    Divider()
                    Text("Off").tag(Effect.off)
                }
                .labelsHidden()
                .fixedSize()
            }
            // Rows are dimmed rather than removed, so the panel never jumps in size.
            colors
            speed
            HStack(spacing: 8) {
                Image(systemName: "sun.min").foregroundStyle(.secondary)
                Slider(value: Binding(get: { Double(model.look.brightness) }, set: { new in model.setLook { $0.brightness = Int(new.rounded()) } }), in: 0...100)
                    .accessibilityLabel("Brightness")
                Image(systemName: "sun.max").foregroundStyle(.secondary)
            }
            .disabled(model.look.effect == .off)

            if model.lightsWaiting {
                Text("The keyboard is asleep. It'll update soon after you use it.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(model.keyboard.connection == .missing)
    }

    private var speed: some View {
        HStack(spacing: 8) {
            Image(systemName: "tortoise").foregroundStyle(.secondary)
            Slider(value: Binding(get: { model.look.speed }, set: { new in model.setLook { $0.speed = $0.effect == .wave ? new : DrawnEffect.snap(new) } }), in: 0...1)
                .accessibilityLabel("Speed of the lights")
            Image(systemName: "hare").foregroundStyle(.secondary)
        }
        .disabled(!model.look.effect.moves)
        .opacity(model.look.effect.moves ? 1 : 0.35)
        .help("How fast the lights move")
    }

    private var colors: some View {
        HStack(spacing: 4) {
            ForEach(Self.swatches, id: \.0) { name, rgb in
                Button { model.setLook { $0.color = rgb } } label: {
                    Circle().fill(rgb.color)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
                        .frame(width: 20, height: 20)
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: model.look.color == rgb ? 2 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
                .accessibilityAddTraits(model.look.color == rgb ? .isSelected : [])
            }
            Spacer(minLength: 0)
            ColorPicker("Other color", selection: Binding(get: { model.look.color.color }, set: { new in model.setLook { $0.color = RGB(new) } }), supportsOpacity: false)
                .labelsHidden()
        }
        .disabled(!model.look.effect.usesColor)
        .opacity(model.look.effect.usesColor ? 1 : 0.35)
    }
}

private struct SpeedView: View {
    @ObservedObject var model: AppModel
    // Each step along the slider feels like the same change, from 400 to 6400.
    private static let low = 400.0, high = 6400.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mouse speed")
                Spacer()
                Text(model.dpi.map { "\($0) DPI" } ?? "").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { log(min(max(Double(model.dpi ?? 1600), Self.low), Self.high) / Self.low) / log(Self.high / Self.low) },
                set: { model.setDPI(Int((Self.low * pow(Self.high / Self.low, $0) / 50).rounded()) * 50) }), in: 0...1)
                .accessibilityLabel("Mouse speed")
        }
        .disabled(model.mouse.connection != .ready || model.dpi == nil)
    }
}

private struct Notice: View {
    let text: String
    let button: String
    let action: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
