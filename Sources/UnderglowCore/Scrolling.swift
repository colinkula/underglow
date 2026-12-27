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

/// Applies a rule to every wheel event. Listens for scrolling only: it can't see keys or clicks.
/// Runs on its own thread, so nothing else in the app can hold scrolling up.
public final class ScrollTap: @unchecked Sendable {
    private let lock = NSLock()
    private var rule = ScrollRule()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    public init() {}

    /// Starts, updates or stops as needed. Returns false if macOS won't allow it.
    @discardableResult
    public func set(_ rule: ScrollRule) -> Bool {
        lock.withLock { self.rule = rule }
        if rule.doesNothing { stop(); return true }
        return tap != nil || start()
    }

    private func start() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, context in
            let me = Unmanaged<ScrollTap>.fromOpaque(context!).takeUnretainedValue()
            if type == .scrollWheel {
                me.lock.withLock { me.rule }.apply(to: event)
            } else if let tap = me.lock.withLock({ me.tap }) {
                CGEvent.tapEnable(tap: tap, enable: true) // macOS paused it
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: 1 << CGEventType.scrollWheel.rawValue, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        lock.withLock { self.tap = tap }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            runLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "underglow.scroll"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    private func stop() {
        guard let old = lock.withLock({ () -> CFMachPort? in defer { tap = nil }; return tap }) else { return }
        CGEvent.tapEnable(tap: old, enable: false)
        CFMachPortInvalidate(old)
        if let runLoop { CFRunLoopStop(runLoop) }
        runLoop = nil
    }
}
