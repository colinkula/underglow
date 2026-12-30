// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import IOKit.hid
import ServiceManagement
import UnderglowCore
import UserNotifications
import os

enum MenuBarStyle: String, CaseIterable { case percentages, icon }

/// What the app shows and wants. The screen changes at once; the workers catch up in the background.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var keyboard = DeviceState()
    @Published private(set) var mouse = DeviceState()
    @Published private(set) var look = Look()
    @Published private(set) var keyMap = KeyMap.reclusaMini65
    @Published private(set) var depths = KeyDepths()
    /// Seconds without typing until the lights go out while the keyboard stays awake. 0 is never.
    @Published var restAfter: Int { didSet { defaults.set(restAfter, forKey: "restAfter"); restTimer?.invalidate(); restTimer = nil; planRest() } }
    /// Lights out, waiting for a key. Other apps can still use the lights meanwhile.
    private var resting = false
    /// Lights Out was clicked: ordinary requests from other apps stay dark too. Alerts still show.
    private var quiet = false
    private var visibleLease: Leases.Lease? { leases.top.flatMap { quiet && !$0.isAlert ? nil : $0 } }
    private var restTimer: Timer?
    @Published var ringSpeed: WakeAnimation.Speed { didSet { defaults.set(ringSpeed.rawValue, forKey: "ringSpeed") } }
    private var player = LightPlayer()
    private var playerTimer: Timer?
    @Published var animations: Bool { didSet { defaults.set(animations, forKey: "animations") } }
    /// Kept on the keyboard, so nil until it has been read.
    @Published private(set) var keyboardSleep: Int?
    private var animationTimer: Timer?
    private var wakeWatch: Timer?
    private var checkingWake = false
    private var awaySince: Date?
    private let firstKey = FirstKeyListener()
    private var wakePlace: Int?
    private var awakeAt: Date?
    private var fadeTimer: Timer?
    private var fadedAt: Date?
    @Published private(set) var depthNote: String?
    @Published private(set) var exercise: KeyExercise?
    @Published private(set) var exerciseNote: String?
    /// Everyday is always first.
    @Published private(set) var modes: [Mode] = []
    @Published private(set) var activeMode = Mode.everydayID
    /// nil is Auto.
    @Published private(set) var chosenMode: String?
    @Published var darkWithDisplay: Bool { didSet { defaults.set(darkWithDisplay, forKey: "darkWithDisplay") } }
    private var frontApp: String?
    private var modeTimer: Timer?
    private var displayAsleep = false
    /// The keyboard didn't take the last change, usually because it's asleep. It's sent again later.
    @Published private(set) var lightsWaiting = false
    @Published private(set) var macRazerRunning = false
    @Published private(set) var opensAtLogin = false
    @Published private(set) var loginNote: String?
    @Published var menuBarStyle: MenuBarStyle { didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") } }
    @Published var alertThreshold: Int { didSet { defaults.set(alertThreshold, forKey: "alertThreshold") } }

    /// Rolling the wheel toward you moves down the page, even with macOS's Natural scrolling on.
    @Published var standardWheel: Bool { didSet { defaults.set(standardWheel, forKey: "standardWheel"); wheelSettingChanged(turnedOn: standardWheel) } }
    @Published var steadyWheel: Bool { didSet { defaults.set(steadyWheel, forKey: "steadyWheel"); wheelSettingChanged(turnedOn: steadyWheel) } }
    @Published var linesPerClick: Int { didSet { defaults.set(linesPerClick, forKey: "linesPerClick"); updateScrolling() } }
    @Published var backButton: ButtonAction { didSet { defaults.set(backButton.rawValue, forKey: "backButton"); wheelSettingChanged(turnedOn: backButton != .standard) } }
    @Published var forwardButton: ButtonAction { didSet { defaults.set(forwardButton.rawValue, forKey: "forwardButton"); wheelSettingChanged(turnedOn: forwardButton != .standard) } }
    @Published private(set) var scrollingBlocked = false

    // Kept on the mouse, so these are nil until it has been read.
    @Published private(set) var dpi: Int?
    @Published private(set) var dpiSteps: DPISteps?
    @Published private(set) var sleepTime: Int?
    /// The keyboard didn't answer the last time. Matters most after a reset, when nothing else would try again.
    private var depthsWaiting = false
    private var pendingDPI: DispatchWorkItem?

    /// Programs that have used the lights, and whether they still may.
    @Published private(set) var apps: [String: Bool] { didSet { if !isPreview { defaults.set(apps, forKey: "apps") } } }
    private var isPreview = false
    /// Whose lights are showing, if not the person's own.
    @Published private(set) var borrower: String?

    private var leases = Leases()
    private var leaseTimer: Timer?
    private var server: SocketServer?
    private var previewUntil = Date.distantPast
    private var lastColorChange = Date.distantPast
    private var requestTimes: [Date] = []
    private var mouseTap: MouseTap!
    private var permissionTimer: Timer?
    private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: "local.underglow", category: "app")
    /// Nil until `start`, so previews and hardware checks write nothing.
    private var journal: Journal?
    private var lastLightsNote = ""
    private var lastSlowNote = Date.distantPast
    private let keyboardWorker = AppModel.makeKeyboardWorker()
    private let mouseWorker = AppModel.makeMouseWorker()
    private var monitor: USBMonitor?
    private var timer: Timer?
    private var chargingTimer: Timer?
    private var chargingChecks = 0
    private var appsWatch: NSKeyValueObservation?
    private var pendingScan: DispatchWorkItem?
    private var plugTimer: Timer?
    /// Something was just plugged in, or the Mac just woke: a device that isn't answering is probably still connecting.
    @Published private(set) var isSettling = false
    private var pendingSave: DispatchWorkItem?
    private var lastBatteryRead = Date.distantPast
    private var wasAway = false
    private var keyboardAlert = LowBatteryAlert()
    private var mouseAlert = LowBatteryAlert()
    /// Until a light is changed here, the keyboard keeps whatever it already shows.
    private var ownsLights: Bool

    init() {
        menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .percentages
        backButton = ButtonAction(rawValue: defaults.string(forKey: "backButton") ?? "") ?? .standard
        forwardButton = ButtonAction(rawValue: defaults.string(forKey: "forwardButton") ?? "") ?? .standard
        apps = defaults.dictionary(forKey: "apps") as? [String: Bool] ?? [:]
        standardWheel = defaults.bool(forKey: "standardWheel")
        steadyWheel = defaults.bool(forKey: "steadyWheel")
        linesPerClick = defaults.object(forKey: "linesPerClick") as? Int ?? 5
        alertThreshold = defaults.object(forKey: "alertThreshold") as? Int ?? 15
        if let data = defaults.data(forKey: "look"), let saved = try? JSONDecoder().decode(Look.self, from: data) {
            look = saved
            ownsLights = true
        } else {
            ownsLights = false
        }
        if let data = defaults.data(forKey: "keyMap"), let saved = try? JSONDecoder().decode(KeyMap.self, from: data) { keyMap = saved }
        if let data = defaults.data(forKey: "depths"), let saved = try? JSONDecoder().decode(KeyDepths.self, from: data) { depths = saved }
        restAfter = defaults.object(forKey: "restAfter") as? Int ?? 300
        ringSpeed = WakeAnimation.Speed(rawValue: defaults.string(forKey: "ringSpeed") ?? "") ?? .normal
        animations = defaults.object(forKey: "animations") as? Bool ?? true
        darkWithDisplay = defaults.object(forKey: "darkWithDisplay") as? Bool ?? true
        if let data = defaults.data(forKey: "modes"), let saved = try? JSONDecoder().decode([Mode].self, from: data), saved.first?.isEveryday == true {
            modes = saved
        } else {
            modes = Mode.starting(with: look)
        }
        let chosen = defaults.string(forKey: "chosenMode")
        chosenMode = modes.contains { $0.id == chosen } ? chosen : nil
        mouseTap = MouseTap { [weak self] button in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    (button == 3 ? self.backButton : self.forwardButton).perform()
                }
            }
        }
    }

    func start() {
        let journal = Journal()
        let abrupt = journal.endedAbruptly()
        self.journal = journal
        let info = Bundle.main.infoDictionary
        note(.app, "started, version \(info?["CFBundleShortVersionString"] as? String ?? "?") \(info?["UnderglowCommit"] as? String ?? "unknown build"), \(ProcessInfo.processInfo.operatingSystemVersionString)")
        if abrupt { note(.app, "the last run ended without quitting: a crash, a forced quit or a power cut") }
        keyboardWorker.onNote = { [weak self] text in MainActor.assumeIsolated { self?.note(.keyboard, text) } }
        mouseWorker.onNote = { [weak self] text in MainActor.assumeIsolated { self?.note(.mouse, text) } }
        mouseTap.onInterruption = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.note(.mouse, "macOS paused the scrolling and button handling; switched it back on") } }
        }
        keyboardWorker.onState = { [weak self] state in MainActor.assumeIsolated { self?.keyboardChanged(state) } }
        mouseWorker.onState = { [weak self] state in MainActor.assumeIsolated { self?.mouseChanged(state) } }
        keyboardWorker.onWrite = { [weak self] slot, ok, ms in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.playerTimer == nil { self.log.info("light \(String(describing: slot), privacy: .public) ok=\(ok) \(ms, format: .fixed(precision: 1)) ms") }
                if self.lightsWaiting == ok {
                    self.lightsWaiting = !ok
                    self.note(.keyboard, ok ? "taking lights again" : "didn't take a change (\(slot), \(Int(ms)) ms); will try again")
                }
                self.noteSlow(.keyboard, slot, ok, ms)
            }
        }
        mouseWorker.onWrite = { [weak self] slot, ok, ms in
            MainActor.assumeIsolated {
                self?.log.info("mouse \(String(describing: slot), privacy: .public) ok=\(ok) \(ms, format: .fixed(precision: 1)) ms")
                if !ok { self?.note(.mouse, "didn't take a change (\(slot), \(Int(ms)) ms)") }
                self?.noteSlow(.mouse, slot, ok, ms)
                if !ok { self?.readMouseSettings() } // show what the mouse really has
            }
        }
        monitor = USBMonitor { [weak self] in MainActor.assumeIsolated { self?.scanSoon() } }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.note(.app, "Mac woke"); self?.scanSoon() } }
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.note(.app, "Mac going to sleep") } }
        center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displayAsleep = false
                self?.note(.app, "display on")
                self?.updateMode()
                self?.scanSoon()
            }
        }
        center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.displayAsleep else { return }
                self.displayAsleep = true
                self.note(.app, "display off")
                if self.darkWithDisplay { self.keyboardWorker.write(.effect(.off, color: self.look.color), in: .effect) }
            }
        }
        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                // Opening Underglow's own settings shouldn't change the mode being set up.
                guard let self, id != Bundle.main.bundleIdentifier else { return }
                self.frontApp = id
                self.updateMode()
            }
        }
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.updateMode() } }
        }
        // Not the launch and quit notifications: macOS doesn't send those for menu bar apps.
        appsWatch = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.checkForMacRazer() } }
        }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let charging = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkCharging() } }
        charging.tolerance = 1
        RunLoop.main.add(charging, forMode: .common)
        chargingTimer = charging

        DistributedNotificationCenter.default().addObserver(forName: .init("SwipeScrollDirectionDidChangeNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateScrolling() }
        }
        updateScrolling()
        checkForMacRazer()
        refreshLoginItem()
        if !ownsLights { showSavedLook() }
        updateMode()
        scan()
        startServer()
    }

    // MARK: Lights

    func setLook(_ change: (inout Look) -> Void) {
        var next = look
        change(&next)
        guard next != look || !ownsLights else { return }
        endRest()
        // Follow the sliders at once. A new effect or color gets a short transition.
        // Dragging around the color picker sends a new color many times a second: follow that closely.
        let dragging = Date().timeIntervalSince(lastColorChange) < 0.2
        if next.color != look.color { lastColorChange = Date() }
        let seconds = next.effect != look.effect ? 1 : next.color != look.color ? (dragging ? 0 : 0.7) : 0
        look = next
        if let i = modes.firstIndex(where: { $0.id == activeMode }) { modes[i].look = next }
        ownsLights = true
        if borrower != nil { previewUntil = Date().addingTimeInterval(4) } // show it for a moment, then hand the lights back
        // While something is dragged, only where it ends up is worth a line.
        updateLights(seconds: seconds, noting: seconds > 0)
        // Dragging a slider changes this many times a second; save once it settles.
        pendingSave?.cancel()
        let save = DispatchWorkItem { [weak self] in
            self?.saveModes()
            self?.noteLights()
        }
        pendingSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    // MARK: Sleeping and waking

    func setKeyboardSleep(_ seconds: Int) {
        keyboardSleep = seconds
        keyboardWorker.write(.setSleepTime(seconds: seconds, most: 3600), in: .sleepTime)
    }

    private func readKeyboardSleep() {
        keyboardWorker.read(.sleepTime) { [weak self] reply in
            MainActor.assumeIsolated { if let self, let reply { self.keyboardSleep = Int(reply[0]) << 8 | Int(reply[1]) } }
        }
    }

    /// Seconds since any key was pressed. macOS gives only the time, not which key.
    private static var keyIdle: Double {
        min(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged))
    }
    private static var idle: Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }

    /// The key that wakes the keyboard never reaches the Mac, and nothing says when it falls asleep.
    /// So ask the keyboard, from just before its sleep timer runs out until someone types again.
    /// Asking doesn't keep the keyboard or the display awake (both measured).
    private func watchForSleep() {
        let due = Self.keyIdle > Double(keyboardSleep ?? 60) - 35
        guard keyboard.connection == .asleep || (keyboard.connection == .ready && due) else { wakeWatch?.invalidate(); wakeWatch = nil; return }
        guard wakeWatch == nil else { return }
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.checkingWake else { return }
                self.watchForSleep() // stops itself once it's no longer needed
                guard self.wakeWatch != nil, !self.displayAsleep else { return }
                self.checkingWake = true
                self.keyboardWorker.checkAwake { [weak self] in MainActor.assumeIsolated { self?.checkingWake = false } }
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        wakeWatch = timer
    }

    private var mayAnimate: Bool { animations && !displayAsleep && exercise == nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func playWake() {
        fadedAt = nil
        stopAnimation()
        pausePlayer()
        guard mayAnimate, ownsLights, look.effect != .off, look.brightness > 0 else { return updateLights(seconds: 0) }
        animationTimer?.invalidate()
        let color = look.effect.usesColor ? look.color : RGB(0, 122, 255)
        let woke = Date(), seconds = ringSpeed.seconds
        // The key can arrive just after the keyboard does, so stay dark for a moment to wait for it.
        var start = wakePlace == nil ? woke.addingTimeInterval(Self.keyPatience) : woke
        var place = wakePlace
        keyboardWorker.write(WakeAnimation.frame(0, color: color), in: .effect)
        keyboardWorker.write(look.brightnessCommand, in: .brightness)
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                if place == nil, let found = self.wakePlace { place = found; start = Date() }
                let progress = Date().timeIntervalSince(start) / seconds
                self.keyboardWorker.write(WakeAnimation.frame(progress, color: color, from: place ?? WakeAnimation.middle), in: .effect)
                if progress >= 1 {
                    self.note(.lights, "wake ring from \(place == nil ? "the middle" : "the key")")
                    self.stopAnimation()
                    // Every key holds `color` now. Go on from there.
                    _ = self.player.show(Scene(commands: WakeAnimation.frame(1, color: color), brightness: self.look.brightness, steady: color))
                    self.updateLights(seconds: self.look.effect == .solid ? 0 : 0.7)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private static let keyPatience = 0.4

    /// From falling asleep until the first key: that key is where the ring starts. Only its place
    /// on the keyboard is kept, and only until the ring has played.
    private func listenForWakeKey() {
        wakePlace = nil
        firstKey.start(productID: 0x02F5) { [weak self] name in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wakePlace = self.keyMap.places[name]
                let late = self.awakeAt.map { Date().timeIntervalSince($0) * 1000 }
                self.note(.keyboard, "first key arrived \(late.map { String(format: "%.0f ms after the keyboard answered", $0) } ?? "before the keyboard answered")")
                if late == nil { self.keyboardWorker.checkAwake {} }
            }
        }
        if !firstKey.isListening { note(.keyboard, "can't listen for the waking key") }
    }

    private func stopAnimation() { animationTimer?.invalidate(); animationTimer = nil }

    // MARK: Resting

    private func planRest() {
        guard restTimer == nil, !resting, restAfter > 0 else { return }
        let wait = max(0.1, Double(restAfter) - Self.keyIdle)
        guard wait < 60 else { return }
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restTimer = nil
                guard Self.keyIdle >= Double(self.restAfter) - 0.5 else { return self.planRest() }
                self.rest()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        restTimer = timer
    }

    private func rest() {
        guard !resting, keyboard.connection == .ready, ownsLights, look.effect != .off, look.brightness > 0, visibleLease == nil,
              exercise == nil, !displayAsleep, animationTimer == nil, fadedAt == nil else { return }
        // Without this there'd be no way to know when to bring the lights back.
        guard firstKey.start(productID: 0x02F5, onKey: { [weak self] name in
            MainActor.assumeIsolated {
                guard let self, self.resting else { return }
                self.wakePlace = self.keyMap.places[name]
                self.resting = false
                self.quiet = false
                self.note(.lights, "rest ended by a key")
                self.playWake()
                self.wakePlace = nil
            }
        }) else { return }
        resting = true
        note(.lights, "resting: no keys for a while, or Lights Out")
        guard animations, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return updateLights() }
        let start = Date(), from = Double(look.brightness)
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let left = 1 - Date().timeIntervalSince(start) / 1.5
                if left <= 0 || !self.resting || self.visibleLease != nil { self.stopAnimation(); self.updateLights(seconds: self.resting ? 0 : 0.4); return }
                self.keyboardWorker.write(.brightness(percent: Int(from * left)), in: .brightness)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    /// Lights Out in the panel: dark until the next key, whatever the timer says.
    func lightsOut() {
        guard keyboard.connection == .ready else { return }
        endRest()
        stopAnimation()
        fadedAt = nil
        ownsLights = true
        quiet = true
        rest()
        if !resting { quiet = false; updateLights() }
    }

    /// For anything other than a key, such as changing the lights in the panel.
    private func endRest() {
        quiet = false
        guard resting else { return }
        resting = false
        firstKey.stop()
        stopAnimation()
    }

    /// Plans the fade for a few seconds before the keyboard turns itself off.
    private func planFade() {
        guard fadeTimer == nil, fadedAt == nil, keyboard.connection == .ready, let sleep = keyboardSleep else { return }
        let wait = Double(sleep) - Self.keyIdle - 3
        guard wait > 0, wait < 60 else { return }
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fadeTimer = nil
                // Someone typed since: plan again later.
                guard Double(sleep) - Self.keyIdle < 5, self.keyboard.connection == .ready, self.mayAnimate, self.animationTimer == nil,
                      self.ownsLights, self.look.effect != .off, self.look.brightness > 10 else { return }
                // Resting is already dark. Leave the faint glow the keyboard should remember.
                if self.resting { self.keyboardWorker.write(.brightness(percent: 8), in: .brightness) } else { self.fade() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    /// Down to a faint glow, not to black: the keyboard remembers this, and it shouldn't look
    /// broken if it wakes up connected to another computer.
    private func fade() {
        let start = Date(), from = Double(look.brightness)
        fadedAt = start
        var asked = false
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let passed = Date().timeIntervalSince(start)
                if Self.keyIdle < passed || passed > 40 || self.displayAsleep {
                    // It's being used, or it didn't go to sleep after all.
                    self.fadedAt = nil
                    self.stopAnimation()
                    self.updateLights()
                } else if self.keyboard.connection != .ready {
                    self.stopAnimation()
                } else if passed <= 1.6 {
                    let level = max(0, 1 - passed / 1.5)
                    self.keyboardWorker.write(.brightness(percent: Int(8 + (from - 8) * level)), in: .brightness)
                } else if passed > 20, !asked {
                    asked = true
                    self.keyboardWorker.refreshBattery() // finds out whether it's asleep
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    // MARK: Press depth

    func setDepth(_ depth: UInt8, for selection: Set<String>) {
        var next = depths
        next.set(depth, for: selection)
        changeDepths(next)
    }
    func resetDepths() { changeDepths(KeyDepths()) }

    private func changeDepths(_ next: KeyDepths) {
        guard next != depths else { return }
        depths = next
        if !isPreview, let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: "depths") }
        sendDepths()
    }

    private func sendDepths() {
        guard !isPreview else { return }
        let start = Date()
        keyboardWorker.setDepths(depths.byID) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                let note: String?
                switch result {
                case nil: note = "The keyboard is asleep. Your keys will update soon after you use it."
                case let r? where r.refused > 0: note = "\(r.refused) \(r.refused == 1 ? "key" : "keys") couldn't be changed."
                default: note = nil
                }
                self.depthsWaiting = result == nil
                if self.depthNote != note { self.depthNote = note }
                if let r = result { if r.changed + r.refused > 0 { self.note(.keyboard, "press depth: \(r.changed) keys changed, \(r.refused) refused, \(Int(Date().timeIntervalSince(start) * 1000)) ms") } }
            }
        }
    }

    // MARK: Learning the keys

    func startExercise() {
        endRest()
        exercise = KeyExercise()
        exerciseNote = nil
        updateLights()
    }

    func stopExercise() {
        guard exercise != nil else { return }
        exercise = nil
        updateLights()
    }

    func exerciseKey(_ event: NSEvent) {
        if event.type == .keyDown, event.isARepeat { return }
        // Shift and the like report being let go too. Only the press counts, except Caps Lock,
        // which reports once per press.
        if event.type == .flagsChanged, event.keyCode != 57 {
            let flags: [UInt16: NSEvent.ModifierFlags] = [56: .shift, 60: .shift, 59: .control, 62: .control, 58: .option, 61: .option, 55: .command, 54: .command, 63: .function]
            guard let flag = flags[event.keyCode], event.modifierFlags.contains(flag) else { return }
        }
        guard let name = Keys.names[event.keyCode] else { exerciseNote = "Underglow doesn't know that key. Click No Key Is Lit to skip it."; return }
        changeExercise { exercise in
            exerciseNote = exercise.press(name) ? nil : "You already pressed \(name) for another light. Which key is lit now?"
        }
    }
    func exerciseSkip() { exerciseNote = nil; changeExercise { $0.skip() } }
    func exerciseBack() { exerciseNote = nil; changeExercise { $0.back() } }

    private func changeExercise(_ change: (inout KeyExercise) -> Void) {
        guard var next = exercise, !next.isDone else { return }
        change(&next)
        if next.isDone, next.count > 0 {
            keyMap = next.map
            if !isPreview, let data = try? JSONEncoder().encode(keyMap) { defaults.set(data, forKey: "keyMap") }
        }
        exercise = next
        updateLights()
    }

    // MARK: Modes

    func chooseMode(_ id: String?) {
        chosenMode = id
        defaults.set(id, forKey: "chosenMode")
        updateMode()
    }

    func addMode() -> String {
        let mode = Mode(name: "New Mode", look: look)
        modes.append(mode)
        saveModes()
        return mode.id
    }

    func changeMode(_ id: String, _ change: (inout Mode) -> Void) {
        guard let i = modes.firstIndex(where: { $0.id == id }) else { return }
        change(&modes[i])
        saveModes()
        updateMode()
    }

    func deleteMode(_ id: String) {
        guard id != Mode.everydayID else { return }
        modes.removeAll { $0.id == id }
        saveModes()
        chooseMode(chosenMode == id ? nil : chosenMode)
    }

    private func saveModes() {
        guard !isPreview else { return }
        if let data = try? JSONEncoder().encode(modes) { defaults.set(data, forKey: "modes") }
        if let data = try? JSONEncoder().encode(look) { defaults.set(data, forKey: "look") }
    }

    private func updateMode() {
        let now = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let minute = now.hour! * 60 + now.minute!
        modeTimer?.invalidate()
        modeTimer = nil
        if chosenMode == nil, let wait = Mode.untilNextChange(modes, minute: minute) {
            let timer = Timer(timeInterval: Double(wait * 60 - now.second!) + 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.updateMode() } }
            RunLoop.main.add(timer, forMode: .common)
            modeTimer = timer
        }
        guard let mode = modes.first(where: { $0.id == chosenMode }) ?? Mode.automatic(modes, app: frontApp, minute: minute), mode.id != activeMode else { return }
        activeMode = mode.id
        look = mode.look
        ownsLights = true
        note(.lights, "mode \(mode.name) (\(chosenMode == nil ? "automatic" : "chosen"))")
        updateLights(seconds: 2)
    }

    /// Everything the keyboard should show right now: a borrower's lights, or the person's own.
    /// `seconds` is how long the change takes; 0 is at once.
    private func updateLights(seconds: Double = 0.9, noting: Bool = true) {
        defer { if noting { noteLights(seconds) } }
        let now = Date()
        leases.expire(now: now)
        let previewing = previewUntil > now
        let top = previewing ? nil : visibleLease
        if let exercise, !exercise.isDone {
            pausePlayer()
            keyboardWorker.write(exercise.picture, in: .effect)
            keyboardWorker.write(.brightness(percent: 100), in: .brightness)
        } else if animationTimer != nil {
            // The animation ends by calling this again.
        } else if displayAsleep {
            // Send nothing: macOS counts it as activity and could wake the display. Waking sends it all.
            pausePlayer()
        } else if let top {
            show(Scene(commands: top.commands, brightness: look.brightness, steady: top.steady), seconds)
        } else if resting {
            show(Scene(commands: [look.effectCommand], brightness: 0), 0)
        } else if ownsLights || borrower != nil || exercise != nil {
            show(Scene(look), seconds)
        }
        let name = leases.top?.app
        if borrower != name { borrower = name }

        leaseTimer?.invalidate()
        leaseTimer = nil
        if let next = [previewing ? previewUntil : nil, leases.nextEnd].compactMap({ $0 }).min() {
            let timer = Timer(fire: next.addingTimeInterval(0.01), interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.updateLights() } }
            RunLoop.main.add(timer, forMode: .common)
            leaseTimer = timer
        }
    }

    // MARK: Other programs

    private func startServer() {
        let server = SocketServer { [weak self] request, reply in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { reply(self?.answer(request) ?? Answer(503, ["error": "Underglow is closing."])) }
            }
        }
        do {
            try server.start()
            self.server = server
        } catch { note(.api, "didn't start: \(error.localizedDescription)") }
    }

    func quit() {
        server?.stop()
        journal?.write(.app, "quit")
        journal?.flush()
    }

    // MARK: Log

    /// Never pass which key was pressed, or anything another program wrote.
    func note(_ area: Journal.Area, _ text: String) {
        guard let journal else { return }
        log.notice("\(area.rawValue, privacy: .public): \(text, privacy: .public)")
        journal.write(area, text)
    }

    private func noteSlow(_ area: Journal.Area, _ slot: Slot, _ ok: Bool, _ ms: Double) {
        guard ok, ms > 250, Date().timeIntervalSince(lastSlowNote) > 10 else { return }
        lastSlowNote = Date()
        note(area, "slow: \(slot) took \(Int(ms)) ms")
    }

    /// Whose lights are on and what they are, once per change.
    private func noteLights(_ seconds: Double? = nil) {
        guard journal != nil else { return }
        let text = lightsNow
        guard text != lastLightsNote else { return }
        lastLightsNote = text
        note(.lights, text + (seconds.map { $0 > 0 ? String(format: ", over %.1f s", $0) : "" } ?? ""))
    }

    private var lightsNow: String {
        if let exercise, !exercise.isDone { return "learning the keys" }
        if displayAsleep { return "display off: \(darkWithDisplay ? "dark" : "left as they were")" }
        if previewUntil <= Date(), let top = visibleLease { return "\(top.app) \(top.session.prefix(8)): \(top.label)" }
        if resting { return "dark while resting" }
        guard ownsLights else { return "the keyboard's own" }
        return "yours: \(look.label)"
    }

    /// For the button in Settings: marks this moment, with how things stand.
    func markMoment() {
        func device(_ s: DeviceState) -> String { "\(s.connection) \(s.battery.map { "\($0.percent)%\($0.isCharging ? " charging" : "")" } ?? "no battery reading")" }
        note(.mark, "SOMETHING LOOKED WEIRD. lights: \(lightsNow); mode: \(modes.first { $0.id == activeMode }?.name ?? "none"); keyboard: \(device(keyboard)); mouse: \(device(mouse)); moving=\(playerTimer != nil) animating=\(animationTimer != nil) waiting=\(lightsWaiting) scrolling blocked=\(scrollingBlocked)")
    }

    func showLog() {
        journal?.flush()
        NSWorkspace.shared.open(Journal.folder)
    }

    private func answer(_ request: HTTPRequest) -> Answer {
        let answer = respond(request)
        // The status, not the request: a refused one can hold anything.
        if answer.status >= 400 {
            let app = request.path.count == 4 && Leases.isValidName(request.path[2]) ? request.path[2] : "a program"
            note(.api, "refused \(app): \(answer.status)")
        }
        return answer
    }

    /// Lights and status only. Nothing here can reach scrolling, saved settings or raw commands.
    private func respond(_ request: HTTPRequest) -> Answer {
        let now = Date()
        requestTimes.removeAll { $0 < now.addingTimeInterval(-1) }
        guard requestTimes.count < 100 else { return Answer(429, ["error": "Too many requests. Slow down."]) }
        requestTimes.append(now)

        if request.path == ["v1", "status"] {
            guard request.method == "GET" else { return Answer(405, ["error": "Use GET."]) }
            return Answer(200, Status(keyboard: .init(keyboard), mouse: .init(mouse), lights: borrower ?? "you"))
        }
        guard request.path.count == 4, request.path[0] == "v1", request.path[1] == "lights" else { return Answer(404, ["error": "There's nothing here. See docs/API.md."]) }
        let (app, session) = (request.path[2], request.path[3])
        switch request.method {
        case "DELETE":
            if leases.label(app: app, session: session) != nil { note(.api, "\(app) \(session.prefix(8)) gave the lights back") }
            leases.remove(app: app, session: session)
            updateLights()
            return Answer(200, ["ok": true])
        case "PUT":
            guard Leases.isValidName(app) else { return Answer(400, ["error": "Names use letters, numbers, dots, dashes and underscores, up to 64."]) }
            guard apps[app] ?? true else { return Answer(403, ["error": "\(app) is turned off in Underglow's settings."]) }
            guard let wanted = try? JSONDecoder().decode(LightRequest.self, from: request.body) else { return Answer(400, ["error": "The body isn't valid. See docs/API.md."]) }
            let before = leases.label(app: app, session: session)
            do { try leases.put(wanted, app: app, session: session, map: keyMap, now: now) } catch let error as APIError {
                return Answer(error.status, ["error": error.message])
            } catch { return Answer(500, ["error": "Something went wrong."]) }
            // Renewals aren't news.
            if let label = leases.label(app: app, session: session), label != before { note(.api, "\(app) \(session.prefix(8)) asked for \(label), \(Int(wanted.seconds ?? 30)) s") }
            if apps[app] == nil, apps.count < 50 { apps[app] = true }
            updateLights()
            return Answer(200, ["ok": true])
        default: return Answer(405, ["error": "Use PUT or DELETE."])
        }
    }

    func setApp(_ app: String, allowed: Bool) {
        apps[app] = allowed
        note(.settings, "\(app) \(allowed ? "may" : "may not") use the lights")
        if !allowed { leases.removeAll(app: app); updateLights() }
    }

    func forgetApp(_ app: String) {
        leases.removeAll(app: app)
        apps[app] = nil
        updateLights()
    }

    static func displayName(_ app: String) -> String {
        app == ClaudeCode.app ? "Claude Code" : app
    }

    private func show(_ scene: Scene, _ seconds: Double) {
        send(player.show(scene, seconds: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : seconds))
        guard player.isMoving, playerTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.player.isMoving, self.keyboard.connection == .ready, !self.displayAsleep else { return self.pausePlayer() }
                self.send(self.player.tick())
                if !self.player.isMoving { self.pausePlayer() }
            }
        }
        timer.tolerance = 0.003
        RunLoop.main.add(timer, forMode: .common)
        playerTimer = timer
    }

    private func send(_ output: LightPlayer.Output) {
        if let effect = output.effect { keyboardWorker.write(effect, in: .effect) }
        // Resting has its own fade for this.
        if let brightness = output.brightness, animationTimer == nil { keyboardWorker.write(.brightness(percent: brightness), in: .brightness) }
    }

    private func pausePlayer() { playerTimer?.invalidate(); playerTimer = nil }

    private func showSavedLook() {
        keyboardWorker.read(.savedEffect) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self, !self.ownsLights, let reply else { return }
                switch reply[2] {
                case 0: self.look.effect = .off
                case 2: self.look.effect = .breathe
                case 3: self.look.effect = .spectrum
                case 4:
                    self.look.effect = .wave
                    self.look.speed = WaveSpeed.speed(fromByte: reply[4])
                default: self.look.effect = .solid
                }
                if self.look.effect.usesColor { self.look.color = RGB(fromLEDs: reply[6...8]) }
                self.modes[0].look = self.look
            }
        }
        keyboardWorker.read(.savedBrightness) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self, !self.ownsLights, let reply else { return }
                self.look.brightness = Int((Double(reply[2]) / 2.55).rounded())
                self.modes[0].look = self.look
            }
        }
    }

    // MARK: Devices

    func refreshBatteries() {
        lastBatteryRead = Date()
        keyboardWorker.refreshBattery()
        // The keyboard forgets these when it restarts, and nothing says when that happens.
        if !depths.isStandard || depthsWaiting { sendDepths() }
        mouseWorker.refreshBattery()
    }

    /// Only while someone is at the Mac, like every other question (see `tick`).
    private func checkCharging() {
        guard Self.idle < 30, !displayAsleep, !wasAway else { return }
        chargingChecks += 1
        keyboardWorker.checkCharging()
        if chargingChecks % 3 == 0 { mouseWorker.checkCharging() }
        // The pointer is moving, so a mouse that was asleep may be the one moving it.
        let moved = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        if mouse.connection == .asleep, plugTimer == nil, moved < 5 { mouseWorker.refreshBattery() }
    }

    /// Plugging in one device sends several events, so wait for them to settle.
    private func scanSoon() {
        pendingScan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.scan()
            self?.followPlug()
        }
        pendingScan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// A dongle is there before its mouse has linked up with it, so keep asking for a while. The
    /// keyboard has its own quick watch.
    private func followPlug() {
        plugTimer?.invalidate()
        let start = Date()
        if !isSettling { isSettling = true }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let waiting = self.mouse.connection == .asleep || self.keyboard.connection == .asleep
                guard waiting, Date().timeIntervalSince(start) < 30, !self.displayAsleep else {
                    self.plugTimer?.invalidate()
                    self.plugTimer = nil
                    self.isSettling = false
                    return
                }
                if self.mouse.connection == .asleep { self.mouseWorker.refreshBattery() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        plugTimer = timer
    }

    func scan() {
        guard !displayAsleep else { return } // the display waking scans again
        lastBatteryRead = Date()
        keyboardWorker.reconnect()
        updateLights()
        if !depths.isStandard || depthsWaiting { sendDepths() }
        mouseWorker.reconnect()
    }

    /// Talking to a device counts as activity and would keep the display awake, so do nothing
    /// while nobody is using the Mac. A keyboard that slept may have gone back to its saved
    /// lighting, so send ours again when someone returns.
    private func tick() {
        planRest()
        planFade()
        watchForSleep()
        let idle = Self.idle
        if idle > 600 { wasAway = true }
        guard idle < 30, !displayAsleep else { return }
        if wasAway {
            wasAway = false
            scan()
        } else {
            if lightsWaiting { updateLights() }
            // Someone is at the Mac, so a sleeping device may just have woken up.
            let asleep = mouse.connection == .asleep // the keyboard has its own watch
            let charging = keyboard.battery?.isCharging == true || mouse.battery?.isCharging == true
            if Date().timeIntervalSince(lastBatteryRead) > (asleep ? 25 : charging ? 55 : 300) { refreshBatteries() }
        }
    }

    private func keyboardChanged(_ state: DeviceState) {
        let cameBack = state.connection == .ready && keyboard.connection != .ready
        let oldBattery = keyboard.battery
        keyboard = state
        watchForSleep()
        if state.connection != .ready, awaySince == nil {
            awaySince = Date()
            note(.keyboard, "stopped answering (\(state.connection))")
        }
        if state.connection == .asleep, resting || !firstKey.isListening { resting = false; quiet = false; awakeAt = nil; listenForWakeKey() }
        if state.connection == .missing || state.connection == .needsPermission { endRest() }
        if cameBack {
            note(.keyboard, "answering")
            let now = Date()
            awakeAt = now
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.awakeAt == now else { return }
                    if self.firstKey.isListening { self.note(.keyboard, "no key arrived within 3 s of waking") }
                    self.firstKey.stop()
                    self.wakePlace = nil
                }
            }
            readKeyboardSleep()
            if !ownsLights { showSavedLook() }
            if !depths.isStandard || depthsWaiting { sendDepths() }
            // A lost reply can look like sleep for a moment. Don't sweep the lights for that.
            let reallyAway = awaySince.map { Date().timeIntervalSince($0) > 3 } ?? true
            awaySince = nil
            if reallyAway { playWake() } else { updateLights() }
        }
        if let battery = state.battery, battery != oldBattery { note(.keyboard, "battery \(battery.percent)% charging=\(battery.isCharging) drawing=\(playerTimer != nil) resting=\(resting)") }
        if let battery = state.battery, keyboardAlert.shouldWarn(battery, threshold: alertThreshold) { warn("Keyboard", battery) }
    }

    private func mouseChanged(_ state: DeviceState) {
        let cameBack = state.connection == .ready && mouse.connection != .ready
        if state.connection != mouse.connection { note(.mouse, cameBack ? "answering" : "stopped answering (\(state.connection))") }
        if let battery = state.battery, battery != mouse.battery { note(.mouse, "battery \(battery.percent)% charging=\(battery.isCharging)") }
        mouse = state
        if cameBack { readMouseSettings() }
        if let battery = state.battery, mouseAlert.shouldWarn(battery, threshold: alertThreshold) { warn("Mouse", battery) }
    }

    private func warn(_ device: String, _ battery: Battery) {
        note(.app, "low battery alert for the \(device.lowercased()) at \(battery.percent)%")
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "\(device) battery is at \(battery.percent)%"
            content.body = "Plug it in when you get a chance."
            center.add(UNNotificationRequest(identifier: "low-\(device)", content: content, trigger: nil))
        }
    }

    // MARK: Mouse settings

    /// The DPI button changes the speed without telling anyone, so this also runs when the panel opens.
    func readMouseSettings() {
        mouseWorker.read(.dpi) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self, let reply, self.pendingDPI == nil else { return }
                let value = Int(reply[1]) << 8 | Int(reply[2])
                if DPISteps.range.contains(value), self.dpi != value { self.dpi = value; self.note(.mouse, "speed is \(value) DPI") }
            }
        }
        mouseWorker.read(.dpiSteps) { [weak self] reply in
            MainActor.assumeIsolated { if let self, let steps = reply.flatMap(DPISteps.init(reply:)), steps != self.dpiSteps { self.dpiSteps = steps } }
        }
        mouseWorker.read(.sleepTime) { [weak self] reply in
            MainActor.assumeIsolated { if let self, let reply { self.sleepTime = Int(reply[0]) << 8 | Int(reply[1]) } }
        }
    }

    func setDPI(_ value: Int) {
        guard value != dpi else { return }
        dpi = value
        mouseWorker.write(.setDPI(value, keep: false), in: .dpi)
        // Save it on the mouse once the slider settles, so it survives the mouse sleeping.
        pendingDPI?.cancel()
        let save = DispatchWorkItem { [weak self] in
            self?.pendingDPI = nil
            self?.mouseWorker.write(.setDPI(value, keep: true), in: .dpi)
            self?.note(.settings, "mouse speed set to \(value) DPI")
        }
        pendingDPI = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    func setDPISteps(_ change: (inout DPISteps) -> Void) {
        guard var steps = dpiSteps else { return }
        change(&steps)
        guard steps != dpiSteps else { return }
        dpiSteps = steps
        mouseWorker.write(.setDPISteps(steps), in: .dpiSteps)
        readMouseSettings()
    }

    func setSleepTime(_ seconds: Int) {
        sleepTime = seconds
        mouseWorker.write(.setSleepTime(seconds: seconds), in: .sleepTime)
    }

    // MARK: Scrolling

    private func wheelSettingChanged(turnedOn: Bool) {
        if turnedOn, !AXIsProcessTrusted() { allowScrolling() }
        updateScrolling()
    }

    func allowScrolling() {
        // macOS shows its own question the first time only.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    private func updateScrolling() {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let natural = CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool ?? true
        let rule = ScrollRule(flip: standardWheel && natural, linesPerClick: steadyWheel ? linesPerClick : nil)
        var buttons: Set<Int64> = []
        if backButton != .standard { buttons.insert(3) }
        if forwardButton != .standard { buttons.insert(4) }
        let rules = MouseTap.Rules(scroll: rule, buttons: buttons)
        let working = rules.doesNothing || AXIsProcessTrusted()
        scrollingBlocked = !(mouseTap.set(working ? rules : MouseTap.Rules()) && working)
        note(.mouse, "scrolling flip=\(rule.flip) lines=\(rule.linesPerClick ?? 0) buttons=\(buttons.count) blocked=\(scrollingBlocked)")
        // macOS doesn't say when Accessibility is allowed, so look once a second, only while waiting.
        if !scrollingBlocked {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if AXIsProcessTrusted() { self?.updateScrolling() } }
            }
        }
    }

    // MARK: Permission, MacRazer, login

    func allowMouse() {
        // Shows macOS's own question the first time; after that only Settings can change it.
        if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
    }

    private func checkForMacRazer() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.macrazer.menubar").contains { !$0.isTerminated }
        guard running != macRazerRunning else { return }
        macRazerRunning = running
        note(.app, "MacRazer running: \(running)")
    }

    func quitMacRazer() {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.macrazer.menubar").forEach { $0.terminate() }
    }

    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled || status == .requiresApproval
        loginNote = status == .requiresApproval ? "Allow Underglow in System Settings › General › Login Items." : nil
    }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            refreshLoginItem()
        } catch {
            refreshLoginItem()
            loginNote = "macOS didn't accept that: \(error.localizedDescription)"
        }
    }

    nonisolated static func makeMouseWorker() -> DeviceWorker {
        DeviceWorker(label: "mouse", transactionIDs: [0x1F]) {
            RazerUSB.open { pid, name in pid == 0x00C5 || pid == 0x00C4 || name.hasPrefix("Razer DeathAdder V3 HyperSpeed") }
        }
    }

    nonisolated static func makeKeyboardWorker() -> DeviceWorker {
        DeviceWorker(label: "keyboard", transactionIDs: [0x80, 0x9F, 0x1F]) {
            RazerUSB.open { pid, name in pid == 0x02F5 || name.hasPrefix("Razer Reclusa Mini") }
        }
    }

    // MARK: Previews

    /// Made-up values for `--snapshots`. Never talks to a device.
    static func preview(keyboard: DeviceState, mouse: DeviceState, look: Look, waiting: Bool = false, macRazer: Bool = false, scrollingBlocked: Bool = false, borrower: String? = nil) -> AppModel {
        let model = AppModel()
        model.isPreview = true
        (model.keyboard, model.mouse, model.look) = (keyboard, mouse, look)
        (model.lightsWaiting, model.macRazerRunning, model.scrollingBlocked) = (waiting, macRazer, scrollingBlocked)
        model.borrower = borrower
        model.modes = Mode.starting(with: look) + [Mode(name: "Focus", look: look, trigger: .apps(["com.apple.Terminal", "com.microsoft.VSCode"]))]
        model.chosenMode = nil
        model.keyboardSleep = 900
        model.depths.set(120, for: ["caps", "a"])
        model.exercise = KeyExercise()
        for _ in 0..<23 { model.exercise?.skip() }
        model.apps = ["claude-code": true]
        (model.dpi, model.sleepTime) = (1600, 300)
        var steps = [UInt8](repeating: 0, count: 80)
        for (i, v) in [400, 800, 1600].enumerated() { steps[3 + i * 7] = UInt8(i + 1); steps[4 + i * 7] = UInt8(v >> 8); steps[5 + i * 7] = UInt8(v & 0xFF) }
        (steps[1], steps[2]) = (3, 3)
        model.dpiSteps = DPISteps(reply: steps)
        return model
    }
}
