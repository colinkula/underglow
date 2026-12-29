// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UnderglowCore

struct SettingsView: View {
    enum Tab: String, CaseIterable { case general = "General", keyboard = "Keyboard", mouse = "Mouse", modes = "Modes", apps = "Apps" }
    @ObservedObject var model: AppModel
    @State var tab: Tab = .general
    var learnKeys: () -> Void = {}

    init(model: AppModel, tab: Tab = .general, learnKeys: @escaping () -> Void = {}) {
        self.model = model
        _tab = State(initialValue: tab)
        self.learnKeys = learnKeys
    }

    var body: some View {
        // Not a TabView: on macOS that draws a box whose edge runs behind the tabs.
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.top, 14)
                .padding(.bottom, 2)
            switch tab {
            case .general: GeneralSettings(model: model)
            case .keyboard: KeyboardSettings(model: model, learnKeys: learnKeys)
            case .mouse: MouseSettings(model: model)
            case .modes: ModeSettings(model: model)
            case .apps: AppSettings(model: model)
            }
        }
        .scrollContentBackground(.hidden) // one surface, with no edge under the tabs
        .frame(width: 440, height: 560, alignment: .top)
    }
}

private struct KeyboardSettings: View {
    @ObservedObject var model: AppModel
    let learnKeys: () -> Void
    @State private var selection: Set<String> = []
    /// The slider's place while it's being dragged. The keys change when it's let go.
    @State private var dragging: Double?
    @State private var sample = ""

    var body: some View {
        Form {
            Section {
                KeyboardPicture(depths: model.depths, selection: $selection)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Key press")
                        Spacer()
                        Text(target).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Slider(value: Binding(get: { dragging ?? shown }, set: { dragging = $0 }), in: Double(PressDepth.lightest)...Double(PressDepth.firmest)) {
                        EmptyView()
                    } minimumValueLabel: { Text("Light touch").font(.caption) } maximumValueLabel: { Text("Firm press").font(.caption) } onEditingChanged: { editing in
                        if !editing, let value = dragging {
                            model.setDepth(UInt8(value.rounded()), for: selection)
                            dragging = nil
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Key press for \(target)")
                    if let note = model.depthNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                TextField("Try it", text: $sample, prompt: Text("Type here"))
                HStack {
                    Button("Select None") { selection = [] }.disabled(selection.isEmpty)
                    Spacer()
                    Button("Reset All Keys") { selection = []; model.resetDepths() }.disabled(model.depths.isStandard)
                }
                .controlSize(.small)
            } footer: {
                Text("Click keys to change only those. With none selected, the slider changes the whole keyboard.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(model.keyboard.connection == .missing)
            Section {
                Picker(selection: $model.restAfter) {
                    ForEach([60, 120, 300, 600, 900], id: \.self) { Text($0 == 60 ? "1 minute" : "\($0 / 60) minutes").tag($0) }
                    Divider()
                    Text("Never").tag(0)
                } label: {
                    Text("Lights go out after")
                    Text("The keyboard stays ready, so your next key works right away.")
                }
                if let sleep = model.keyboardSleep {
                    Picker(selection: Binding(get: { sleep }, set: { model.setKeyboardSleep($0) })) {
                        ForEach(Set([300, 600, 900, 1800, 3600, sleep]).sorted(), id: \.self) { Text($0 == 3600 ? "1 hour" : $0 < 120 ? "1 minute" : "\($0 / 60) minutes").tag($0) }
                    } label: {
                        Text("Keyboard sleeps after")
                        Text("Saves more battery, but the first key only wakes it.")
                    }
                    .disabled(model.keyboard.connection != .ready)
                }
                Toggle("Animate the lights going out and coming back", isOn: $model.animations)
                Picker("Ring speed", selection: $model.ringSpeed) {
                    ForEach(WakeAnimation.Speed.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .disabled(!model.animations)
            }
            Section {
                LabeledContent {
                    Button("Learn Again…", action: learnKeys).disabled(model.keyboard.connection != .ready)
                } label: {
                    Text("Key positions")
                    Text("Only needed if apps light the wrong keys.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var shown: Double { Double(selection.first.map(model.depths.depth) ?? model.depths.all) }
    private var target: String {
        switch selection.count {
        case 0: return "All keys"
        case 1: return KeyboardPicture.label(selection.first!, long: true)
        default: return "\(selection.count) keys"
        }
    }
}

/// The Reclusa Mini 65% as it sits on the desk. Changed keys are tinted: stronger is firmer.
private struct KeyboardPicture: View {
    let depths: KeyDepths
    @Binding var selection: Set<String>

    private static let rows: [[(String, Double)]] = [
        [("esc", 1)] + "1234567890-=".map { (String($0), 1) } + [("backspace", 2), ("", 1)],
        [("tab", 1.5)] + "qwertyuiop[]".map { (String($0), 1) } + [("\\", 1.5), ("delete", 1)],
        [("caps", 1.75)] + "asdfghjkl;'".map { (String($0), 1) } + [("enter", 2.25), ("page-up", 1)],
        [("shift", 2.25)] + "zxcvbnm,./".map { (String($0), 1) } + [("right-shift", 1.75), ("up", 1), ("page-down", 1)],
        [("control", 1.25), ("command", 1.25), ("option", 1.25), ("space", 6.25), ("right-option", 1), ("fn", 1), ("right-control", 1), ("left", 1), ("down", 1), ("right", 1)],
    ]

    /// What's printed on the key. The long form also says what the key does on a Mac.
    static func label(_ name: String, long: Bool = false) -> String {
        if long {
            let names = ["esc": "Esc", "caps": "Caps Lock", "control": "Left Ctrl", "right-control": "Right Ctrl", "command": "Windows (Command)", "option": "Left Alt (Option)",
                         "right-option": "Right Alt (Option)", "shift": "Left Shift", "page-up": "Page Up", "page-down": "Page Down", "up": "Up Arrow", "down": "Down Arrow", "left": "Left Arrow", "right": "Right Arrow"]
            return names[name] ?? (name.count == 1 ? name.uppercased() : name.replacingOccurrences(of: "-", with: " ").capitalized)
        }
        let printed = ["backspace": "←", "right-shift": "shift", "control": "ctrl", "right-control": "ctrl", "option": "alt", "right-option": "alt",
                       "space": "", "delete": "del", "page-up": "pgup", "page-down": "pgdn", "up": "↑", "down": "↓", "left": "←", "right": "→"]
        return printed[name] ?? (name.count == 1 ? name.uppercased() : name)
    }

    var body: some View {
        GeometryReader { area in
            let unit = area.size.width / 16
            VStack(spacing: 0) {
                ForEach(Self.rows.indices, id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(Self.rows[r].indices, id: \.self) { i in
                            let (name, width) = Self.rows[r][i]
                            key(name).padding(1.5).frame(width: unit * width, height: unit * 1.1)
                        }
                    }
                }
            }
        }
        .aspectRatio(16 / 5.5, contentMode: .fit)
    }

    @ViewBuilder private func key(_ name: String) -> some View {
        if name.isEmpty {
            Circle().strokeBorder(.quaternary).accessibilityHidden(true) // the dial
        } else {
            let adjustable = PressDepth.ids[name] != nil, selected = selection.contains(name)
            let change = (Double(depths.depth(of: name)) - Double(PressDepth.standard)) / Double(PressDepth.firmest - PressDepth.standard)
            Button { if selected { selection.remove(name) } else { selection.insert(name) } } label: {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary.opacity(0.6))
                    .overlay(RoundedRectangle(cornerRadius: 4).fill((change > 0 ? Color.orange : .teal).opacity(change == 0 || !adjustable ? 0 : 0.2 + 0.5 * min(abs(change), 1))))
                    .overlay {
                        if name == "command" { Image(systemName: "square.grid.2x2.fill").font(.system(size: 9)) } // the Windows logo
                        else { Text(Self.label(name)).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.6) }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!adjustable)
            .opacity(adjustable ? 1 : 0.4)
            .accessibilityLabel(Self.label(name, long: true))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

private struct ModeSettings: View {
    @ObservedObject var model: AppModel
    private enum Kind: String, CaseIterable { case byHand = "Only when I pick it", times = "At set times", apps = "With certain apps" }

    var body: some View {
        Form {
            Section {
                Text("Auto picks a mode for the app in front, then for the time of day, and otherwise uses Everyday. To change a mode's lights, pick it in the menu bar panel and set them there.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.modes) { mode in
                if mode.isEveryday {
                    Section { LabeledContent("Everyday") { Text("When nothing else applies") } }
                } else {
                    Section {
                        TextField("Name", text: Binding(get: { mode.name }, set: { new in model.changeMode(mode.id) { $0.name = String(new.prefix(24)) } }))
                        Picker("Turns on", selection: Binding(get: { kind(mode) }, set: { new in model.changeMode(mode.id) { $0.trigger = trigger(new) } })) {
                            ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        details(mode)
                        Button("Delete Mode", role: .destructive) { model.deleteMode(mode.id) }.controlSize(.small)
                    }
                }
            }
            Section { Button("Add Mode") { _ = model.addMode() } }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private func details(_ mode: Mode) -> some View {
        switch mode.trigger {
        case .byHand: EmptyView()
        case .times(let start, let end):
            DatePicker("From", selection: time(start) { new in model.changeMode(mode.id) { $0.trigger = .times(start: new, end: end) } }, displayedComponents: .hourAndMinute)
            DatePicker("Until", selection: time(end) { new in model.changeMode(mode.id) { $0.trigger = .times(start: start, end: new) } }, displayedComponents: .hourAndMinute)
        case .apps(let apps):
            ForEach(apps, id: \.self) { app in
                LabeledContent(Self.appName(app)) {
                    Button("Remove") { model.changeMode(mode.id) { $0.trigger = .apps(apps.filter { $0 != app }) } }.controlSize(.small)
                }
            }
            Menu("Add App") {
                ForEach(Self.openApps(except: apps), id: \.self) { app in
                    Button(Self.appName(app)) { model.changeMode(mode.id) { $0.trigger = .apps(apps + [app]) } }
                }
            }
            .fixedSize()
        }
    }

    private func kind(_ mode: Mode) -> Kind {
        switch mode.trigger { case .byHand: return .byHand; case .times: return .times; case .apps: return .apps }
    }
    private func trigger(_ kind: Kind) -> Mode.Trigger {
        switch kind { case .byHand: return .byHand; case .times: return .times(start: 22 * 60, end: 7 * 60); case .apps: return .apps([]) }
    }
    private func time(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        let calendar = Calendar.current
        return Binding(get: { calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
                       set: { let c = calendar.dateComponents([.hour, .minute], from: $0); set(c.hour! * 60 + c.minute!) })
    }
    private static func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
    }
    private static func openApps(except: [String]) -> [String] {
        Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier))
            .subtracting(except).sorted { appName($0).localizedCaseInsensitiveCompare(appName($1)) == .orderedAscending }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    @State private var marked = false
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
            Toggle("Keyboard lights off when the display sleeps", isOn: $model.darkWithDisplay)
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Something looked weird?")
                    Text("Underglow keeps a log on this Mac for 14 days. It never records what you type.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(marked ? "Marked" : "Mark This Moment") {
                        model.markMoment()
                        marked = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { marked = false }
                    }
                    .disabled(marked)
                    Button("Show Log") { model.showLog() }
                }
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
                // In the order they sit on the mouse, front one first.
                button("Forward button", $model.forwardButton)
                button("Back button", $model.backButton)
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
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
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
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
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
