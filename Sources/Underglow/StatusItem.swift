// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine
import SwiftUI
import UnderglowCore
import os

@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: AppModel
    private let log = Logger(subsystem: "local.underglow", category: "ui")
    private var watching: AnyCancellable?
    private var settings: NSWindow?
    private var exerciseWindow: NSWindow?

    init(model: AppModel) {
        self.model = model
        super.init()
        let host = NSHostingController(rootView: PanelView(model: model) { [weak self] in self?.showSettings() })
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false
        _ = host.view // built now, so the first click is as quick as the rest
        item.button?.target = self
        item.button?.action = #selector(toggle)
        watching = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.redraw() }
        redraw()
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        let start = DispatchTime.now()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        log.notice("panel opened in \(ms, format: .fixed(precision: 1)) ms")
        model.refreshBatteries()
        model.readMouseSettings()
    }

    func showSettings() {
        popover.performClose(nil)
        model.refreshLoginItem()
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model) { [weak self] in self?.showExercise() }))
            window.title = "Underglow Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    func showExercise() {
        if exerciseWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: KeyExerciseView(model: model) { [weak self] in self?.exerciseWindow?.close() }))
            window.title = "Learn the Keys"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.model.stopExercise()
                    self?.exerciseWindow = nil
                }
            }
            exerciseWindow = window
        }
        model.startExercise()
        exerciseWindow?.makeKeyAndOrderFront(nil)
    }

    private func redraw() {
        guard let button = item.button else { return }
        let title = Self.title(keyboard: model.keyboard, mouse: model.mouse, style: model.menuBarStyle)
        guard button.attributedTitle != title else { return }
        button.attributedTitle = title
        button.setAccessibilityLabel(Self.spoken(keyboard: model.keyboard, mouse: model.mouse))
    }

    static func title(keyboard: DeviceState, mouse: DeviceState, style: MenuBarStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        func add(_ symbol: String, _ text: String, size: CGFloat = 12) {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
                .withSymbolConfiguration(.init(pointSize: size, weight: .regular))!
            image.isTemplate = true
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: text))
        }
        let shown = [("keyboard", keyboard), ("computermouse", mouse)].filter { $0.1.connection != .missing && $0.1.battery != nil }
        if style == .icon || shown.isEmpty {
            add("keyboard", "")
        } else {
            for (index, (symbol, state)) in shown.enumerated() {
                let gap = index < shown.count - 1 ? "  " : ""
                add(symbol, " \(state.battery!.percent)%" + (state.battery!.isCharging ? "" : gap))
                if state.battery!.isCharging { add("bolt.fill", gap, size: 9) }
            }
        }
        out.addAttribute(.font, value: font, range: NSRange(location: 0, length: out.length))
        return out
    }

    static func spoken(keyboard: DeviceState, mouse: DeviceState) -> String {
        let parts = [("Keyboard", keyboard), ("mouse", mouse)].compactMap { name, state in state.battery.map { "\(name) \($0.percent) percent\($0.isCharging ? ", charging" : "")" } }
        return "Underglow" + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
    }
}
