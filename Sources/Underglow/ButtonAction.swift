// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox

/// What a side button can do. A fixed list on purpose: there's no way to store "run this command"
/// or "type this", so nothing that edits Underglow's settings can turn a button into one.
enum ButtonAction: String, CaseIterable {
    case standard, back, forward, copy, paste, undo, closeTab, missionControl, desktopLeft, desktopRight, playPause, screenshot

    var title: String {
        switch self {
        case .standard: return "Normal"
        case .back: return "Back (⌘[)"
        case .forward: return "Forward (⌘])"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .undo: return "Undo"
        case .closeTab: return "Close Tab"
        case .missionControl: return "Mission Control"
        case .desktopLeft: return "Desktop to the Left"
        case .desktopRight: return "Desktop to the Right"
        case .playPause: return "Play or Pause"
        case .screenshot: return "Screenshot an Area"
        }
    }

    @MainActor func perform() {
        switch self {
        case .standard: break
        case .back: key(kVK_ANSI_LeftBracket, .maskCommand)
        case .forward: key(kVK_ANSI_RightBracket, .maskCommand)
        case .copy: key(kVK_ANSI_C, .maskCommand)
        case .paste: key(kVK_ANSI_V, .maskCommand)
        case .undo: key(kVK_ANSI_Z, .maskCommand)
        case .closeTab: key(kVK_ANSI_W, .maskCommand)
        case .screenshot: key(kVK_ANSI_4, [.maskCommand, .maskShift])
        // macOS marks real arrow keys with these two extra flags and ignores the shortcut without them.
        case .desktopLeft: key(kVK_LeftArrow, [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .desktopRight: key(kVK_RightArrow, [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .missionControl: NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
        case .playPause:
            for down in [true, false] {
                let state = down ? 0xA : 0xB
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state << 8)), timestamp: 0,
                                   windowNumber: 0, context: nil, subtype: 8, data1: 16 << 16 | state << 8, data2: -1)?.cgEvent?.post(tap: .cgSessionEventTap)
            }
        }
    }

    private func key(_ code: Int, _ flags: CGEventFlags) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
            event?.flags = flags
            event?.post(tap: .cgSessionEventTap)
        }
    }
}
