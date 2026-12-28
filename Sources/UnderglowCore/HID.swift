// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOKit
import IOKit.hid

public enum RazerUSB {
    public static let vendorID = 0x1532

    /// Opens the control interface of every connected device `matching` accepts, by product ID and name.
    public static func open(matching: (Int, String) -> Bool) -> OpenResult {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendorID] as CFDictionary)
        let all = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        let found = all.filter {
            number($0, kIOHIDMaxFeatureReportSizeKey) >= Wire.size
                && matching(number($0, kIOHIDProductIDKey), IOHIDDeviceGetProperty($0, kIOHIDProductKey as CFString) as? String ?? "")
        }.sorted { number($0, kIOHIDLocationIDKey) < number($1, kIOHIDLocationIDKey) }
        guard !found.isEmpty else { return .missing }

        var links: [DeviceLink] = []
        var denied = false
        for device in found {
            let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            if result == kIOReturnSuccess { links.append(HIDLink(device)) }
            if result == kIOReturnNotPermitted { denied = true }
        }
        if links.isEmpty { return denied ? .needsPermission : .missing }
        return .links(links)
    }

    private static func number(_ device: IOHIDDevice, _ key: String) -> Int {
        IOHIDDeviceGetProperty(device, key as CFString) as? Int ?? 0
    }
}

private final class HIDLink: DeviceLink {
    private let device: IOHIDDevice
    init(_ device: IOHIDDevice) { self.device = device }

    func exchange(_ request: [UInt8]) -> Reply? {
        guard IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0, request, request.count) == kIOReturnSuccess else { return nil }
        // Replies usually take 2-7 ms. Give up after 150 ms.
        let deadline = DispatchTime.now() + .milliseconds(150)
        while DispatchTime.now() < deadline {
            usleep(1000)
            var buffer = [UInt8](repeating: 0, count: Wire.size)
            var length = buffer.count
            guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0, &buffer, &length) == kIOReturnSuccess else { return nil }
            guard length == Wire.size, let reply = Reply(bytes: buffer),
                  reply.commandClass == request[6], reply.commandID == request[7],
                  reply.status != .new, reply.status != .busy else { continue }
            return reply
        }
        return nil
    }

    func close() { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
}

/// Calls back on the main queue when a Razer device is plugged in or removed. Event-driven, no polling.
public final class USBMonitor {
    private let port: IONotificationPortRef
    private var iterators: [io_iterator_t] = []
    private let onChange: () -> Void

    public init?(onChange: @escaping () -> Void) {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        self.onChange = onChange
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            USBMonitor.drain(iterator)
            Unmanaged<USBMonitor>.fromOpaque(context!).takeUnretainedValue().onChange()
        }
        for event in [kIOMatchedNotification, kIOTerminatedNotification] {
            let matching = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
            matching[kIOHIDVendorIDKey] = RazerUSB.vendorID
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, event, matching, callback, context, &iterator) == kIOReturnSuccess else { continue }
            USBMonitor.drain(iterator)
            iterators.append(iterator)
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
    }

    // Lives as long as the app; created and released on the main queue, where the callbacks run.
    deinit {
        iterators.forEach { IOObjectRelease($0) }
        IONotificationPortDestroy(port)
    }
}

/// Hears the first key pressed on the Razer keyboard, then stops by itself. Used only while the
/// keyboard is asleep and just after it wakes. Other keyboards aren't listened to.
/// Needs Input Monitoring. Main queue only.
public final class FirstKeyListener {
    private var manager: IOHIDManager?
    private var onKey: ((String) -> Void)?
    public var isListening: Bool { manager != nil }
    public init() {}

    @discardableResult
    public func start(productID: Int, onKey: @escaping (String) -> Void) -> Bool {
        stop()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: RazerUSB.vendorID, kIOHIDProductIDKey: productID,
                                                kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 6] as CFDictionary)
        IOHIDManagerSetInputValueMatching(manager, [kIOHIDElementUsagePageKey: 7] as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            let usage = IOHIDElementGetUsage(IOHIDValueGetElement(value))
            guard IOHIDValueGetIntegerValue(value) != 0, let name = Keys.usages[usage] else { return }
            let me = Unmanaged<FirstKeyListener>.fromOpaque(context!).takeUnretainedValue()
            let onKey = me.onKey
            me.stop()
            onKey?(name)
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return false
        }
        self.manager = manager
        self.onKey = onKey
        return true
    }

    public func stop() {
        guard let manager else { return }
        self.manager = nil
        onKey = nil
        IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }
    deinit { stop() }
}
