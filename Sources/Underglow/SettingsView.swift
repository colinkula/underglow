// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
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
            Section("Mouse wheel") {
                Toggle(isOn: $model.standardWheel) {
                    Text("Standard direction")
                    Text("Roll toward you to move down the page. Your trackpad stays the same.")
                }
                Toggle(isOn: $model.steadyWheel) {
                    Text("Steady scrolling")
                    Text("Every wheel click moves the same distance.")
                }
                // Dimmed rather than hidden, so the window doesn't jump.
                LabeledContent("Distance") {
                    Slider(value: Binding(get: { Double(model.linesPerClick) }, set: { model.linesPerClick = Int($0.rounded()) }), in: 1...15) {
                        EmptyView()
                    } minimumValueLabel: { Text("Short") } maximumValueLabel: { Text("Long") }
                    .accessibilityLabel("Distance per wheel click")
                }
                .disabled(!model.steadyWheel)
                if model.scrollingBlocked {
                    LabeledContent {
                        Button("Allow…", action: model.allowScrolling)
                    } label: {
                        Text("Needs your permission")
                        Text("Allow Underglow under System & App Protection Override (Accessibility before macOS 27.3). It only uses this for scrolling, not keys or clicks.")
                    }
                }
            }
            if !model.apps.isEmpty {
                Section("Apps that can use the lights") {
                    ForEach(model.apps.keys.sorted(), id: \.self) { app in
                        Toggle(AppModel.displayName(app), isOn: Binding(get: { model.apps[app] ?? true }, set: { model.setApp(app, allowed: $0) }))
                            .contextMenu { Button("Remove from List") { model.forgetApp(app) } }
                    }
                }
            }
            if model.mouse.connection == .needsPermission {
                Section {
                    LabeledContent {
                        Button("Allow…", action: model.allowMouse)
                    } label: {
                        Text("Mouse permission")
                        Text("macOS requires Input Monitoring to talk to the mouse. Underglow doesn't record what you type.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}
