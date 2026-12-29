// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// How a mouse wheel should scroll. Trackpads are never touched.
public struct ScrollRule: Equatable, Sendable {
    /// Turn the wheel the other way.
    public var flip: Bool
    /// Lines to move per wheel click, whatever the wheel's speed. nil keeps macOS's acceleration.
    public var linesPerClick: Int?

    public init(flip: Bool = false, linesPerClick: Int? = nil) { (self.flip, self.linesPerClick) = (flip, linesPerClick) }
    public var doesNothing: Bool { !flip && linesPerClick == nil }

    static let pointsPerLine = 10

    /// Rewrites one scroll event in place.
    public func apply(to event: CGEvent) {
        // Trackpads and Magic Mice scroll continuously; wheels don't.
        guard !doesNothing, event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }
        adjust(event, .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        adjust(event, .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
    }

    private func adjust(_ event: CGEvent, _ lineField: CGEventField, _ pointField: CGEventField, _ fixedField: CGEventField) {
        var lines = event.getIntegerValueField(lineField)
        var points = event.getIntegerValueField(pointField)
        var fixed = event.getDoubleValueField(fixedField)
        // A slow turn can be under one line, so take the direction from whichever isn't zero.
        let direction = lines != 0 ? lines.signum() : points != 0 ? points.signum() : Int64(fixed > 0 ? 1 : fixed < 0 ? -1 : 0)
        guard direction != 0 else { return }
        if let linesPerClick {
            lines = direction * Int64(linesPerClick)
            points = lines * Int64(Self.pointsPerLine)
            fixed = Double(lines)
        }
        let sign: Int64 = flip ? -1 : 1
        // Lines first: setting them makes macOS recalculate the other two.
        event.setIntegerValueField(lineField, value: lines * sign)
        event.setIntegerValueField(pointField, value: points * sign)
        event.setDoubleValueField(fixedField, value: fixed * Double(sign))
    }
}

/// Changes wheel scrolling and side buttons. macOS sends it only the events it asks for: scrolling,
/// plus extra mouse buttons while one has an action. Never the keyboard, never ordinary clicks.
/// Runs on its own thread, so nothing else in the app can hold the mouse up.
public final class MouseTap: @unchecked Sendable {
    public struct Rules: Equatable, Sendable {
        public var scroll: ScrollRule
        /// Button numbers to take over: 3 is Back, 4 is Forward.
        public var buttons: Set<Int64>
        public init(scroll: ScrollRule = ScrollRule(), buttons: Set<Int64> = []) { (self.scroll, self.buttons) = (scroll, buttons) }
        public var doesNothing: Bool { scroll.doesNothing && buttons.isEmpty }

        var events: CGEventMask {
            var mask: CGEventMask = 0
            if !scroll.doesNothing { mask |= 1 << CGEventType.scrollWheel.rawValue }
            if !buttons.isEmpty { mask |= 1 << CGEventType.otherMouseDown.rawValue | 1 << CGEventType.otherMouseUp.rawValue }
            return mask
        }
    }

    private let lock = NSLock()
    private var rules = Rules()
    private var tap: CFMachPort?
    private var events: CGEventMask = 0
    private var runLoop: CFRunLoop?
    private let onButton: @Sendable (Int64) -> Void
    /// macOS switched the tap off, and it was switched on again. Runs on the tap's thread.
    public var onInterruption: (@Sendable () -> Void)?

    /// `onButton` runs on the tap's thread and must return at once.
    public init(onButton: @escaping @Sendable (Int64) -> Void) { self.onButton = onButton }

    /// Starts, updates or stops as needed. Returns false if macOS won't allow it.
    @discardableResult
    public func set(_ rules: Rules) -> Bool {
        lock.withLock { self.rules = rules }
        if rules.events != events { stop() }
        return rules.doesNothing || tap != nil || start(rules.events)
    }

    /// Returns true if the event should go no further.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let rules = lock.withLock { self.rules }
        switch type {
        case .scrollWheel:
            rules.scroll.apply(to: event)
        case .otherMouseDown, .otherMouseUp:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard rules.buttons.contains(button) else { return false }
            if type == .otherMouseDown { onButton(button) }
            return true
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = lock.withLock({ self.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            onInterruption?()
        default: break
        }
        return false
    }

    private func start(_ events: CGEventMask) -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, context in
            Unmanaged<MouseTap>.fromOpaque(context!).takeUnretainedValue().handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: events, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        lock.withLock { self.tap = tap }
        self.events = events
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            runLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "underglow.mouse"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    private func stop() {
        events = 0
        guard let old = lock.withLock({ () -> CFMachPort? in defer { tap = nil }; return tap }) else { return }
        CGEvent.tapEnable(tap: old, enable: false)
        CFMachPortInvalidate(old)
        if let runLoop { CFRunLoopStop(runLoop) }
        runLoop = nil
    }
}
