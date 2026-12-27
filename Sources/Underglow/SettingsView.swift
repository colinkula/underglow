// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UnderglowCore

struct SettingsView: View {
    enum Tab: Hashable { case general, mouse, apps }
    @ObservedObject var model: AppModel
    @State var tab: Tab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings(model: model).tabItem { Text("General") }.tag(Tab.general)
            MouseSettings(model: model).tabItem { Text("Mouse") }.tag(Tab.mouse)
            AppSettings(model: model).tabItem { Text("Apps") }.tag(Tab.apps)
        }
        .padding(.top, 12)
        .frame(width: 440, height: 560)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            if let note = model.loginNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            Picker("Menu bar shows", selection: $model.menuBarStyle) {
                Text("Battery levels").tag(MenuBarStyle.percentages)
                Text("Icon only").tag(MenuBarStyle.icon)
            }
            Picker("Low battery alert", selection: $model.alertThreshold) {
                Text("Off").tag(0)
                ForEach([10, 15, 20, 30], id: \.self) { Text("At \($0)%").tag($0) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct MouseSettings: View {
    @ObservedObject var model: AppModel
    private static let speeds = [400, 800, 1200, 1600, 2000, 2400, 3200, 4800, 6400]

    var body: some View {
        Form {
            if model.mouse.connection == .needsPermission {
                Permission(title: "Mouse permission", text: "macOS requires Input Monitoring to talk to the mouse. Underglow doesn't record what you type.", action: model.allowMouse)
            }
            if model.scrollingBlocked {
                Permission(title: "Needs your permission", text: "Allow Underglow under System & App Protection Override (Accessibility before macOS 27.3). It only uses this for the wheel and side buttons.", action: model.allowScrolling)
            }
            Section("Wheel") {
                Toggle(isOn: $model.standardWheel) {
                    Text("Standard direction")
                    Text("Roll toward you to move down the page. Your trackpad stays the same.")
                }
                Toggle(isOn: $model.steadyWheel) {
                    Text("Steady scrolling")
                    Text("Every wheel click moves the same distance.")
                }
                LabeledContent("Distance") {
                    Slider(value: Binding(get: { Double(model.linesPerClick) }, set: { model.linesPerClick = Int($0.rounded()) }), in: 1...15) {
                        EmptyView()
                    } minimumValueLabel: { Text("Short") } maximumValueLabel: { Text("Long") }
                    .accessibilityLabel("Distance per wheel click")
                }
                .disabled(!model.steadyWheel)
            }
            Section("Side buttons") {
                button("Back button", $model.backButton)
                button("Forward button", $model.forwardButton)
            }
            if let steps = model.dpiSteps {
                Section {
                    ForEach(steps.values.indices, id: \.self) { i in
                        Picker("Speed \(i + 1)", selection: Binding(get: { steps.values[i] }, set: { new in model.setDPISteps { if i < $0.values.count { $0.values[i] = new } } })) {
                            ForEach(Set(Self.speeds + [steps.values[i]]).sorted(), id: \.self) { Text("\($0) DPI").tag($0) }
                        }
                    }
                    HStack {
                        Button("Add") { model.setDPISteps { $0.add() } }.disabled(steps.values.count >= DPISteps.most)
                        Button("Remove Last") { model.setDPISteps { $0.removeLast() } }.disabled(steps.values.count <= 1)
                    }
                    .controlSize(.small)
                } header: {
                    Text("DPI button")
                } footer: {
                    Text("The button on the mouse steps through these. They're saved on the mouse.").font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(model.mouse.connection != .ready)
            }
            if let sleep = model.sleepTime {
                Picker("Mouse sleeps after", selection: Binding(get: { sleep }, set: { model.setSleepTime($0) })) {
                    ForEach(Set([60, 120, 300, 600, 900, sleep]).sorted(), id: \.self) { Text($0 < 120 ? "1 minute" : "\($0 / 60) minutes").tag($0) }
                }
                .disabled(model.mouse.connection != .ready)
            }
        }
        .formStyle(.grouped)
    }

    private func button(_ name: String, _ choice: Binding<ButtonAction>) -> some View {
        Picker(name, selection: choice) { ForEach(ButtonAction.allCases, id: \.self) { Text($0.title).tag($0) } }
    }
}

private struct AppSettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                ForEach(model.apps.keys.sorted(), id: \.self) { app in
                    Toggle(AppModel.displayName(app), isOn: Binding(get: { model.apps[app] ?? true }, set: { model.setApp(app, allowed: $0) }))
                        .contextMenu { Button("Remove from List") { model.forgetApp(app) } }
                }
            } header: {
                Text("Apps that can use the lights")
            } footer: {
                Text(model.apps.isEmpty ? "None yet. An app appears here the first time it uses the lights."
                     : "They can only change the lights and see battery levels. They don't get any of Underglow's permissions.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }
}

private struct Permission: View {
    let title: String, text: String
    let action: () -> Void
    var body: some View {
        Section {
            LabeledContent { Button("Allow…", action: action) } label: {
                Text(title)
                Text(text)
            }
        }
    }
}
