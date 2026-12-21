import AppKit
import Carbon
import Combine
import SwiftUI

final class UIState: ObservableObject {
    @Published var hoveredSessionId: String?
    @Published var brightnessToast: String?
    private var toastItem: DispatchWorkItem?

    func flashToast(_ text: String) {
        brightnessToast = text
        toastItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.brightnessToast = nil }
        toastItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: item)
    }
}

/// Dims the real hardware display backlight while the screensaver is active and restores it on exit.
final class HardwareBrightness {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32

    private let getFn: GetFn?
    private let setFn: SetFn?
    private var savedBrightness: Float?

    var targetBrightness: Float {
        get {
            let stored = UserDefaults.standard.object(forKey: "ambientBrightness") as? Float
            return stored ?? 0.22
        }
        set {
            let clamped = min(1.0, max(0.03, newValue))
            UserDefaults.standard.set(clamped, forKey: "ambientBrightness")
            apply(clamped)
        }
    }

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        self.getFn = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
        self.setFn = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }
    }

    func dimForScreensaver() {
        guard savedBrightness == nil, let getFn else { return }
        var current: Float = 0
        if getFn(CGMainDisplayID(), &current) == 0 {
            savedBrightness = current
            if current > targetBrightness { apply(targetBrightness) }
        }
    }

    func restore() {
        guard let prev = savedBrightness else { return }
        savedBrightness = nil
        apply(prev)
    }

    private func apply(_ level: Float) {
        _ = setFn?(CGMainDisplayID(), level)
    }
}

/// Optional local Philips Hue Bridge v2 beacon ("Feng Shui Leuchtturm").
/// Reads ~/Library/Application Support/AgentScreensaver/hue.json if present.
final class HueBeacon: NSObject, URLSessionDelegate {
    private struct Config: Decodable {
        let bridgeHost: String
        let appKey: String
        let lightId: String
        let referenceLightId: String?
        let allowTurnOnWhenOff: Bool?
    }

    private struct SavedLightState {
        let isOn: Bool
        let brightness: Double
        let mirek: Int?
        let xy: (Double, Double)?
    }

    private enum Mode: Equatable { case idle, working, attention, done, failed }

    private let config: Config?
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    private var currentMode: Mode = .idle
    private var savedState: SavedLightState?
    private var restoreWorkItem: DispatchWorkItem?
    private var animTimer: DispatchSourceTimer?
    private var animStep: Int = 0

    override init() {
        let path = "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Application Support/AgentScreensaver/hue.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let parsed = try? JSONDecoder().decode(Config.self, from: data),
           !parsed.lightId.isEmpty {
            self.config = parsed
        } else {
            self.config = nil
        }
        super.init()
    }

    // Accept local Hue Bridge self-signed TLS certificate
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func update(snapshot: MonitorSnapshot) {
        guard config != nil else { return }

        let nextMode: Mode
        if snapshot.sessions.contains(where: { $0.status == .attention }) {
            nextMode = .attention
        } else if snapshot.sessions.contains(where: { $0.status == .working }) {
            nextMode = .working
        } else if currentMode == .working || currentMode == .attention {
            // Just finished an active run -> calm 15s emerald/terracotta glow, then restore original room light
            nextMode = snapshot.sessions.first?.status == .failed ? .failed : .done
        } else {
            return
        }

        guard nextMode != currentMode else { return }
        let wasIdle = (currentMode == .idle)
        currentMode = nextMode
        restoreWorkItem?.cancel()
        stopAnimation()

        let applyTransition = { [weak self] in
            guard let self else { return }
            if let saved = self.savedState, !saved.isOn, self.config?.allowTurnOnWhenOff != true {
                self.currentMode = .idle
                self.savedState = nil
                return
            }
            switch nextMode {
            case .working:
                // Rich jewel-toned slow Aurora drift tuned for warm rooms & rattan diffuser
                let palette: [(x: Double, y: Double, bri: Double)] = [
                    (0.165, 0.135, 68), // Deep sapphire indigo
                    (0.255, 0.145, 72), // Warm amethyst violet
                    (0.345, 0.175, 66), // Velvet twilight plum
                    (0.165, 0.275, 64)  // Deep ocean teal
                ]
                self.startCycle(palette: palette, intervalSeconds: 4.5, transitionMs: 4200)

            case .attention:
                // Warm lantern amber <-> copper gentle breath
                let palette: [(x: Double, y: Double, bri: Double)] = [
                    (0.595, 0.382, 86), // Rich sunset gold-amber
                    (0.635, 0.352, 54)  // Deep glowing copper
                ]
                self.startCycle(palette: palette, intervalSeconds: 2.8, transitionMs: 2500)

            case .done:
                // Warm botanical moss-jade -> golden sage (natural in warm rooms, never neon)
                self.putLight(on: true, brightness: 66, x: 0.34, y: 0.56, durationMs: 1600)
                let warmShift = DispatchWorkItem { [weak self] in
                    guard let self, self.currentMode == .done else { return }
                    self.putLight(on: true, brightness: 58, x: 0.40, y: 0.51, durationMs: 6000)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: warmShift)
                self.scheduleRestore(after: 15)

            case .failed:
                // Warm ember terracotta
                self.putLight(on: true, brightness: 72, x: 0.66, y: 0.315, durationMs: 1400)
                self.scheduleRestore(after: 15)

            case .idle:
                break
            }
        }

        if wasIdle && savedState == nil {
            captureCurrentState { applyTransition() }
        } else {
            applyTransition()
        }
    }

    func restoreNow() {
        restoreWorkItem?.cancel()
        stopAnimation()
        currentMode = .idle

        // If a reference room light (e.g. Heizungslicht) is configured, always match its current state
        if let refId = config?.referenceLightId, !refId.isEmpty {
            savedState = nil
            fetchLightState(lightId: refId) { [weak self] refState in
                guard let self, let refState else { return }
                self.restoreLight(refState, durationMs: 2400)
            }
            return
        }

        guard let saved = savedState else { return }
        savedState = nil
        restoreLight(saved, durationMs: 2400)
    }

    private func startCycle(palette: [(x: Double, y: Double, bri: Double)], intervalSeconds: Double, transitionMs: Int) {
        stopAnimation()
        animStep = 0
        guard !palette.isEmpty else { return }
        let first = palette[0]
        putLight(on: true, brightness: first.bri, x: first.x, y: first.y, durationMs: 1800)

        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + intervalSeconds, repeating: intervalSeconds, leeway: .milliseconds(150))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.animStep = (self.animStep + 1) % palette.count
            let c = palette[self.animStep]
            self.putLight(on: true, brightness: c.bri, x: c.x, y: c.y, durationMs: transitionMs)
        }
        animTimer = t
        t.resume()
    }

    private func stopAnimation() {
        animTimer?.cancel()
        animTimer = nil
    }

    private func scheduleRestore(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.restoreNow() }
        restoreWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func captureCurrentState(completion: @escaping () -> Void) {
        guard let cfg = config else { completion(); return }
        let sourceId = (cfg.referenceLightId?.isEmpty == false) ? cfg.referenceLightId! : cfg.lightId
        fetchLightState(lightId: sourceId) { [weak self] state in
            self?.savedState = state
            completion()
        }
    }

    private func fetchLightState(lightId: String, completion: @escaping (SavedLightState?) -> Void) {
        guard let cfg = config,
              let url = URL(string: "https://\(cfg.bridgeHost)/clip/v2/resource/light/\(lightId)") else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var req = URLRequest(url: url)
        req.setValue(cfg.appKey, forHTTPHeaderField: "hue-application-key")
        session.dataTask(with: req) { data, _, err in
            if let err { NSLog("AgentScreensaver Hue GET error: %@", err.localizedDescription) }
            var result: SavedLightState?
            if let data,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let arr = root["data"] as? [[String: Any]],
               let light = arr.first {
                let isOn = (light["on"] as? [String: Any])?["on"] as? Bool ?? false
                let bri = (light["dimming"] as? [String: Any])?["brightness"] as? Double ?? 50
                let ct = light["color_temperature"] as? [String: Any]
                let mirek = (ct?["mirek_valid"] as? Bool == true) ? (ct?["mirek"] as? Int) : nil
                let xyDict = (light["color"] as? [String: Any])?["xy"] as? [String: Any]
                let xy: (Double, Double)? = (xyDict?["x"] as? Double).flatMap { x in (xyDict?["y"] as? Double).map { (x, $0) } }
                result = SavedLightState(isOn: isOn, brightness: bri, mirek: mirek, xy: xy)
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    private func putLight(on: Bool, brightness: Double, x: Double, y: Double, durationMs: Int) {
        sendPut([
            "on": ["on": on],
            "dimming": ["brightness": brightness],
            "color": ["xy": ["x": x, "y": y]],
            "dynamics": ["duration": durationMs]
        ])
    }

    private func restoreLight(_ s: SavedLightState, durationMs: Int) {
        if !s.isOn {
            sendPut(["on": ["on": false], "dynamics": ["duration": durationMs]])
            return
        }
        var body: [String: Any] = [
            "on": ["on": true],
            "dimming": ["brightness": s.brightness],
            "dynamics": ["duration": durationMs]
        ]
        if let mirek = s.mirek {
            body["color_temperature"] = ["mirek": mirek]
        } else if let xy = s.xy {
            body["color"] = ["xy": ["x": xy.0, "y": xy.1]]
        }
        sendPut(body)
    }

    private func sendPut(_ body: [String: Any]) {
        guard let cfg = config,
              let url = URL(string: "https://\(cfg.bridgeHost)/clip/v2/resource/light/\(cfg.lightId)"),
              let payload = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue(cfg.appKey, forHTTPHeaderField: "hue-application-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload
        session.dataTask(with: req) { _, _, err in
            if let err { NSLog("AgentScreensaver Hue PUT error: %@", err.localizedDescription) }
        }.resume()
    }
}

private final class VeilWindow: NSWindow {
    var onKey: ((NSEvent) -> Void)?
    var onMouseMove: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with event: NSEvent) { onKey?(event) }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); onMouseMove?() }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = OpenCodeMonitor()
    private let uiState = UIState()
    private let brightness = HardwareBrightness()
    private let hue = HueBeacon()

    private var windows: [VeilWindow] = []
    private var cancellables = Set<AnyCancellable>()
    private var hotKeyRef: EventHotKeyRef?
    private var idleTimer: Timer?
    private var hideCursorItem: DispatchWorkItem?
    private var cursorHidden = false
    private var shownAt: Date = .distantPast
    private var isShowing = false

    private var idleTimeoutMinutes: Int {
        if let val = UserDefaults.standard.object(forKey: "idleMinutes") as? Int { return val }
        return 3
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        registerHotKey()
        startIdleWatcher()

        monitor.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snap in
                self?.hue.update(snapshot: snap)
            }
            .store(in: &cancellables)

        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        brightness.restore()
        hue.restoreNow()
        monitor.stop()
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
    }

    // MARK: - Overlay

    func toggle() { isShowing ? hide() : show() }

    func show() {
        guard !isShowing else { return }
        isShowing = true
        shownAt = Date()
        brightness.dimForScreensaver()

        let primary = NSScreen.main ?? NSScreen.screens.first
        for screen in NSScreen.screens {
            let win = VeilWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.setFrame(screen.frame, display: true)
            win.backgroundColor = .black
            win.isOpaque = true
            win.hasShadow = false
            win.level = .screenSaver
            win.acceptsMouseMovedEvents = true
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.onKey = { [weak self] in self?.handleKey($0) }
            win.onMouseMove = { [weak self] in self?.revealCursorTemporarily() }

            if screen == primary {
                let view = NeuralFieldView(
                    monitor: monitor,
                    uiState: uiState,
                    onSelectSession: { [weak self] _ in self?.openT3Code() },
                    onDismiss: { [weak self] in self?.dismissIfReady() }
                )
                let host = NSHostingView(rootView: view)
                host.frame = CGRect(origin: .zero, size: screen.frame.size)
                host.autoresizingMask = [.width, .height]
                win.contentView = host
            } else {
                let black = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
                black.wantsLayer = true
                black.layer?.backgroundColor = NSColor.black.cgColor
                win.contentView = black
            }

            win.alphaValue = 0
            win.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                win.animator().alphaValue = 1
            }
            windows.append(win)
        }

        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()
        scheduleCursorHide(after: 1.5)
    }

    func hide() {
        guard isShowing else { return }
        isShowing = false
        hideCursorItem?.cancel()
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
        for win in windows { win.orderOut(nil) }
        windows.removeAll()
        brightness.restore()
    }

    private func dismissIfReady() {
        if Date().timeIntervalSince(shownAt) > 0.6 { hide() }
    }

    private func handleKey(_ event: NSEvent) {
        switch event.keyCode {
        case 126:
            brightness.targetBrightness += 0.05
            uiState.flashToast("Backlight \(Int(round(brightness.targetBrightness * 100)))%")
        case 125:
            brightness.targetBrightness -= 0.05
            uiState.flashToast("Backlight \(Int(round(brightness.targetBrightness * 100)))%")
        default:
            dismissIfReady()
        }
    }

    private func revealCursorTemporarily() {
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
        scheduleCursorHide(after: 2.2)
    }

    private func scheduleCursorHide(after delay: TimeInterval) {
        hideCursorItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isShowing, !self.cursorHidden else { return }
            NSCursor.hide()
            self.cursorHidden = true
        }
        hideCursorItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func openT3Code() {
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            for app in NSWorkspace.shared.runningApplications {
                let bid = app.bundleIdentifier ?? ""
                let name = app.localizedName ?? ""
                if bid == "com.t3tools.t3code" || name.localizedCaseInsensitiveContains("T3 Code") {
                    app.activate(options: [.activateAllWindows])
                    return
                }
            }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        }
    }

    // MARK: - Global Hotkey (⌘⇧A) & Idle Auto-Start

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, ptr -> OSStatus in
                guard let ptr else { return noErr }
                let me = Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue()
                DispatchQueue.main.async { me.toggle() }
                return noErr
            },
            1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil
        )
        RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x41475356, id: 1), GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private func startIdleWatcher() {
        idleTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self, !self.isShowing, self.idleTimeoutMinutes > 0 else { return }
            let anyInput = CGEventType(rawValue: ~0) ?? .null
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            if idle >= Double(self.idleTimeoutMinutes * 60) {
                self.show()
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
