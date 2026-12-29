// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let arguments = CommandLine.arguments
    if let flag = arguments.firstIndex(of: "--snapshots"), flag + 1 < arguments.count {
        app.setActivationPolicy(.prohibited)
        do { try Snapshots.write(to: URL(fileURLWithPath: arguments[flag + 1])) } catch { print(error); exit(1) }
        exit(0)
    }
    if arguments.contains("--check-mouse") { HardwareCheck.runMouse() }
    if arguments.contains("--check") { HardwareCheck.run() }
    // One owner for the devices: a second copy steps aside.
    if let id = Bundle.main.bundleIdentifier,
       NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) { exit(0) }

    app.setActivationPolicy(.accessory)
    let model = AppModel()
    let status = StatusItemController(model: model)
    model.start()
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { model.quit() }
    }
    // Being asked to stop, as an update does, is a normal quit too.
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    stop.resume()
    withExtendedLifetime((status, stop)) { app.run() }
}
