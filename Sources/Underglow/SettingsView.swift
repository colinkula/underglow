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
