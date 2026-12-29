// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UnderglowCore

/// `Underglow --snapshots <folder>`: draws the panel and settings with made-up values, for checking the design.
@MainActor
enum Snapshots {
    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ready = AppModel.preview(keyboard: .init(connection: .ready, battery: .init(percent: 90, isCharging: true)),
                                     mouse: .init(connection: .ready, battery: .init(percent: 80, isCharging: false)),
                                     look: Look(effect: .solid, color: RGB(255, 136, 0), brightness: 70), borrower: "claude-code")
        let trouble = AppModel.preview(keyboard: .init(connection: .asleep, battery: .init(percent: 12, isCharging: false)),
                                       mouse: .init(connection: .needsPermission), look: Look(effect: .wave), waiting: true, macRazer: true, scrollingBlocked: true)
        for (theme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            try draw(PanelView(model: ready), theme, folder.appendingPathComponent("panel-\(name).png"))
            try draw(MenuBar(model: ready).fixedSize().padding(6), theme, folder.appendingPathComponent("menubar-\(name).png"))
            try draw(PanelView(model: trouble), theme, folder.appendingPathComponent("trouble-\(name).png"))
            try draw(KeyExerciseView(model: ready), theme, folder.appendingPathComponent("exercise-\(name).png"))
            for (tab, label) in [(SettingsView.Tab.general, "general"), (.keyboard, "keyboard"), (.mouse, "mouse"), (.modes, "modes"), (.apps, "apps")] {
                try draw(SettingsView(model: tab == .mouse ? trouble : ready, tab: tab), theme, folder.appendingPathComponent("settings-\(label)-\(name).png"))
            }
        }
    }

    /// The menu bar text, as AppKit draws it.
    private struct MenuBar: NSViewRepresentable {
        let model: AppModel
        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: "", target: nil, action: nil)
            button.isBordered = false
            button.attributedTitle = StatusItemController.title(keyboard: model.keyboard, mouse: model.mouse, style: .percentages)
            return button
        }
        func updateNSView(_ button: NSButton, context: Context) {}
    }

    private static func draw<V: View>(_ view: V, _ theme: NSAppearance.Name, _ url: URL) throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: theme)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
