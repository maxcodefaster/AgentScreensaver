import AppKit
import Carbon
import Combine
import IOKit.pwr_mgt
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

final class HardwareBrightness {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private let getFn: GetFn?
    private let setFn: SetFn?
    private var saved: Float?

    var targetBrightness: Float {
        get { (UserDefaults.standard.object(forKey: "ambientBrightness") as? Float) ?? 0.22 }
        set {
            let v = min(1.0, max(0.03, newValue))
            UserDefaults.standard.set(v, forKey: "ambientBrightness")
            _ = setFn?(CGMainDisplayID(), v)
        }
    }

    init() {
        let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        getFn = h.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
        setFn = h.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }
    }

    func dim() {
        guard saved == nil, let getFn else { return }
        var cur: Float = 0
        if getFn(CGMainDisplayID(), &cur) == 0 {
            saved = cur
            if cur > targetBrightness { _ = setFn?(CGMainDisplayID(), targetBrightness) }
        }
    }

    func restore() {
        guard let prev = saved else { return }
        saved = nil
        _ = setFn?(CGMainDisplayID(), prev)
    }
}

/// Optional local Philips Hue Bridge v2 beacon: fluid rhythmic breathing + real work-phase hue encoding.
final class HueBeacon: NSObject, URLSessionDelegate {
    private struct Config: Decodable {
        let bridgeHost, appKey, lightId: String
        let referenceLightId: String?
        let allowTurnOnWhenOff: Bool?
    }
    private struct LightState { let isOn: Bool; let brightness: Double; let mirek: Int?; let xy: (Double, Double)? }
    private enum Mode: Equatable {
        case idle
        case emberBlocked            // Prio 1: Pending question / approval / unseen failure -> Coral-Ember breathing
        case jadeUnseenDone          // Prio 2: Finished & unread in T3 -> Steady Jade-Moss (beats working!)
        case working(WorkPhase, multi: Bool) // Prio 3: Everything seen, agents working -> Water Indigo/Amethyst/Teal breathing
    }

    private let config: Config?
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 4
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    private var mode: Mode = .idle
    private var savedState: LightState?
    private var breathTimer: DispatchSourceTimer?
    private var introWorkItems: [DispatchWorkItem] = []
    private var breathHigh = true

    override init() {
        let path = "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Application Support/AgentScreensaver/hue.json"
        let parsed = (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
        config = (parsed?.lightId.isEmpty == false) ? parsed : nil
        super.init()
    }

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

        // 4-Element Feng-Shui Priority: Ember (blocked) > Jade (unseen done) > Water (working) > Earth (idle/room light)
        let next: Mode
        if snapshot.sessions.contains(where: { $0.status == .attention || $0.status == .failed }) {
            next = .emberBlocked
        } else if snapshot.sessions.contains(where: { $0.status == .unseenDone }) {
            next = .jadeUnseenDone
        } else if let lead = snapshot.activeSessions.first {
            next = .working(lead.phase, multi: snapshot.activeSessions.count > 1)
        } else {
            next = .idle
        }

        guard next != mode else { return }
        if next == .idle {
            restoreNow()
            return
        }

        let wasIdle = (mode == .idle)
        mode = next

        if wasIdle && savedState == nil {
            let sourceId = (config?.referenceLightId?.isEmpty == false) ? config!.referenceLightId! : config!.lightId
            fetchState(lightId: sourceId) { [weak self] state in
                self?.savedState = state
                self?.applyMode(next)
            }
        } else {
            applyMode(next)
        }
    }

    private func applyMode(_ next: Mode) {
        mode = next
        if let s = savedState, !s.isOn, config?.allowTurnOnWhenOff != true {
            mode = .idle
            savedState = nil
            stopBreath()
            return
        }
        switch next {
        case .emberBlocked:
            // Prio 1: Warm hearth-ember coral-red, clear breathing
            startBreathing(
                lowXY: (0.640, 0.315), highXY: (0.665, 0.305),
                lowBri: 44, highBri: 88, interval: 1.7
            )
        case .jadeUnseenDone:
            // Prio 2: Unmistakable 3x soft botanical green blink ("Anklopfen"), then calm slow green pulse
            stopBreath()
            let jade: (Double, Double) = (0.300, 0.590)
            let steps: [(delay: Double, bri: Double, ms: Int)] = [
                (0.00, 95, 380),
                (0.48, 16, 380),
                (0.96, 95, 380),
                (1.44, 16, 380),
                (1.92, 95, 380),
                (2.45, 38, 600)
            ]
            for s in steps {
                let item = DispatchWorkItem { [weak self] in
                    guard let self, self.mode == .jadeUnseenDone else { return }
                    self.put(on: true, bri: s.bri, xy: jade, ms: s.ms)
                }
                introWorkItems.append(item)
                DispatchQueue.main.asyncAfter(deadline: .now() + s.delay, execute: item)
            }
            let startSteadyPulse = DispatchWorkItem { [weak self] in
                guard let self, self.mode == .jadeUnseenDone else { return }
                self.startBreathing(lowXY: (0.290, 0.580), highXY: (0.320, 0.595), lowBri: 36, highBri: 76, interval: 2.6)
            }
            introWorkItems.append(startSteadyPulse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.15, execute: startSteadyPulse)

        case .working(let phase, let multi):
            // Prio 3: Fluid Sapphire-Indigo <-> Warm Amethyst-Violet breathing (distinct Blue <-> Purple flow!)
            let (lowXY, highXY): ((Double, Double), (Double, Double)) = switch phase {
            case .thinking: ((0.160, 0.125), (0.265, 0.140)) // Deep sapphire blue <-> warm amethyst purple
            case .editing:  ((0.235, 0.135), (0.325, 0.155)) // Amethyst purple <-> velvet plum-violet
            case .running:  ((0.155, 0.245), (0.235, 0.145)) // Deep ocean teal <-> amethyst indigo
            }
            startBreathing(lowXY: lowXY, highXY: highXY, lowBri: 34, highBri: 78, interval: multi ? 1.9 : 2.5)
        case .idle:
            restoreNow()
        }
    }

    func restoreNow() {
        stopBreath()
        guard mode != .idle || savedState != nil else { return }
        mode = .idle
        if let refId = config?.referenceLightId, !refId.isEmpty {
            savedState = nil
            fetchState(lightId: refId) { [weak self] s in
                if let s { self?.applyRestore(s) }
            }
        } else if let s = savedState {
            savedState = nil
            applyRestore(s)
        }
    }

    private func startBreathing(lowXY: (Double, Double), highXY: (Double, Double), lowBri: Double, highBri: Double, interval: Double) {
        stopBreath()
        breathHigh = true
        let ms = Int(interval * 920)
        put(on: true, bri: highBri, xy: highXY, ms: min(1400, ms))

        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.breathHigh.toggle()
            self.put(
                on: true,
                bri: self.breathHigh ? highBri : lowBri,
                xy: self.breathHigh ? highXY : lowXY,
                ms: ms
            )
        }
        breathTimer = t
        t.resume()
    }

    private func stopBreath() {
        breathTimer?.cancel()
        breathTimer = nil
        introWorkItems.forEach { $0.cancel() }
        introWorkItems.removeAll()
    }

    private func fetchState(lightId: String, completion: @escaping (LightState?) -> Void) {
        guard let cfg = config, let url = URL(string: "https://\(cfg.bridgeHost)/clip/v2/resource/light/\(lightId)") else {
            DispatchQueue.main.async { completion(nil) }; return
        }
        var req = URLRequest(url: url)
        req.setValue(cfg.appKey, forHTTPHeaderField: "hue-application-key")
        session.dataTask(with: req) { data, _, _ in
            var out: LightState?
            if let data,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let light = (root["data"] as? [[String: Any]])?.first {
                let on = (light["on"] as? [String: Any])?["on"] as? Bool ?? false
                let bri = (light["dimming"] as? [String: Any])?["brightness"] as? Double ?? 50
                let ct = light["color_temperature"] as? [String: Any]
                let mirek = (ct?["mirek_valid"] as? Bool == true) ? (ct?["mirek"] as? Int) : nil
                let xyD = (light["color"] as? [String: Any])?["xy"] as? [String: Any]
                let xy = (xyD?["x"] as? Double).flatMap { x in (xyD?["y"] as? Double).map { (x, $0) } }
                out = LightState(isOn: on, brightness: bri, mirek: mirek, xy: xy)
            }
            DispatchQueue.main.async { completion(out) }
        }.resume()
    }

    private func put(on: Bool, bri: Double, xy: (Double, Double), ms: Int) {
        if config?.allowTurnOnWhenOff == true {
            sendPut(["on": ["on": on], "dimming": ["brightness": bri], "color": ["xy": ["x": xy.0, "y": xy.1]], "dynamics": ["duration": ms]])
            return
        }
        // Respect physical remote / manual light-off: verify light is still ON before every PUT
        guard let cfg = config else { return }
        fetchState(lightId: cfg.lightId) { [weak self] state in
            guard let self, let state else { return }
            guard state.isOn else {
                // User turned off the light (e.g. via Hue remote) -> immediately yield & stop breathing!
                self.stopBreath()
                self.savedState = nil
                self.mode = .idle
                return
            }
            self.sendPut(["dimming": ["brightness": bri], "color": ["xy": ["x": xy.0, "y": xy.1]], "dynamics": ["duration": ms]])
        }
    }

    private func applyRestore(_ s: LightState) {
        guard s.isOn else { sendPut(["on": ["on": false], "dynamics": ["duration": 2200]]); return }
        var body: [String: Any] = ["dimming": ["brightness": s.brightness], "dynamics": ["duration": 2200]]
        if let m = s.mirek { body["color_temperature"] = ["mirek": m] }
        else if let xy = s.xy { body["color"] = ["xy": ["x": xy.0, "y": xy.1]] }

        if config?.allowTurnOnWhenOff == true {
            body["on"] = ["on": true]
            sendPut(body)
        } else if let lid = config?.lightId {
            fetchState(lightId: lid) { [weak self] cur in
                guard cur?.isOn == true else { return }
                self?.sendPut(body)
            }
        }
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
        session.dataTask(with: req).resume()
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

/// Minimal non-activating floating HUD pill to visualize toggling the screensaver on/off via ⌘⇧A.
private final class StatusHUD {
    private var panel: NSPanel?
    private var dismissItem: DispatchWorkItem?

    func show(enabled: Bool) {
        dismissItem?.cancel()
        panel?.orderOut(nil)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let size = NSSize(width: 210, height: 42)
        let origin: NSPoint
        if let f = screen?.visibleFrame {
            origin = NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 28)
        } else {
            origin = NSPoint(x: 600, y: 700)
        }

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let pill = HStack(spacing: 10) {
            Circle()
                .fill(enabled ? Color(red: 0.25, green: 0.80, blue: 1.0) : Color(red: 1.0, green: 0.44, blue: 0.36))
                .frame(width: 8, height: 8)
                .shadow(color: (enabled ? Color.cyan : Color.red).opacity(0.75), radius: 5)
            Text(enabled ? "Screensaver On" : "Screensaver Off")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .padding(.horizontal, 18)
        .frame(width: size.width, height: size.height)
        .background(
            Capsule()
                .fill(Color(red: 0.06, green: 0.06, blue: 0.08).opacity(0.92))
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        )

        let host = NSHostingView(rootView: pill)
        host.frame = NSRect(origin: .zero, size: size)
        p.contentView = host
        p.alphaValue = 0
        p.orderFrontRegardless()
        self.panel = p

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            p.animator().alphaValue = 1
        }

        let item = DispatchWorkItem { [weak self] in
            guard let self, let current = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                current.animator().alphaValue = 0
            }, completionHandler: {
                current.orderOut(nil)
                if self.panel === current { self.panel = nil }
            })
        }
        dismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: item)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = OpenCodeMonitor()
    private let uiState = UIState()
    private let brightness = HardwareBrightness()
    private let hue = HueBeacon()
    private let hud = StatusHUD()

    private var windows: [VeilWindow] = []
    private var bag = Set<AnyCancellable>()
    private var hotKeyRef: EventHotKeyRef?
    private var idleTimer: Timer?
    private var hideCursorItem: DispatchWorkItem?
    private var cursorHidden = false
    private var shownAt: Date = .distantPast
    private var isShowing = false

    private var idleTimeoutMinutes: Int { (UserDefaults.standard.object(forKey: "idleMinutes") as? Int) ?? 3 }

    private var isScreensaverEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: "screensaverEnabled") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "screensaverEnabled") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        registerHotKey()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.isScreensaverEnabled, !self.isShowing, self.idleTimeoutMinutes > 0 else { return }
            guard !self.isMediaPreventingDisplaySleep() else { return }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null)
            if idle >= Double(self.idleTimeoutMinutes * 60) { self.show() }
        }
        monitor.$snapshot.receive(on: DispatchQueue.main).sink { [weak self] in self?.hue.update(snapshot: $0) }.store(in: &bag)
        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        brightness.restore()
        hue.restoreNow()
        monitor.stop()
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
    }

    func toggleScreensaverEnabled() {
        let next = !isScreensaverEnabled
        isScreensaverEnabled = next
        if !next && isShowing { hide() }
        hud.show(enabled: next)
    }

    /// Detects active video playback or calls (Safari, Chrome, VLC, IINA, Zoom, etc.) via macOS display-sleep assertions,
    /// while ignoring generic keep-awake tools like Amphetamine so auto-screensaver still works with Amphetamine running.
    private func isMediaPreventingDisplaySleep() -> Bool {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let byPid = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return false
        }
        let ignoredProcs: Set<String> = ["Amphetamine", "caffeinate", "powerd", "WindowServer", "loginwindow"]
        let displayTypes: Set<String> = [
            "PreventUserIdleDisplaySleep",
            "NoDisplaySleepAssertion",
            "PreventDisplaySleep"
        ]
        for (_, assertions) in byPid {
            for a in assertions {
                let level = (a["AssertLevel"] as? Int) ?? 255
                guard level > 0 else { continue }
                let type = (a["AssertType"] as? String) ?? (a["AssertionType"] as? String) ?? ""
                guard displayTypes.contains(type) else { continue }
                let proc = (a["Process Name"] as? String) ?? ""
                let name = (a["AssertName"] as? String) ?? ""
                if ignoredProcs.contains(proc) || name.localizedCaseInsensitiveContains("Amphetamine") {
                    continue
                }
                return true
            }
        }
        return false
    }

    func show() {
        guard !isShowing else { return }
        isShowing = true
        shownAt = Date()
        monitor.isOverlayVisible = true
        brightness.dim()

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
            win.onMouseMove = { [weak self] in self?.revealCursor() }

            if screen == primary {
                let host = NSHostingView(rootView: NeuralFieldView(
                    monitor: monitor, uiState: uiState,
                    onSelectSession: { [weak self] _ in self?.openT3Code() },
                    onDismiss: { [weak self] in if let self, Date().timeIntervalSince(self.shownAt) > 0.6 { self.hide() } }
                ))
                host.frame = CGRect(origin: .zero, size: screen.frame.size)
                host.autoresizingMask = [.width, .height]
                win.contentView = host
            } else {
                let v = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
                v.wantsLayer = true
                v.layer?.backgroundColor = NSColor.black.cgColor
                win.contentView = v
            }

            win.alphaValue = 0
            win.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; win.animator().alphaValue = 1 }
            windows.append(win)
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()
        scheduleCursorHide(after: 1.5)
    }

    func hide() {
        guard isShowing else { return }
        isShowing = false
        monitor.isOverlayVisible = false
        hideCursorItem?.cancel()
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        brightness.restore()
    }

    private func handleKey(_ event: NSEvent) {
        if event.keyCode == 126 {
            brightness.targetBrightness += 0.05
            uiState.flashToast("Backlight \(Int(round(brightness.targetBrightness * 100)))%")
        } else if event.keyCode == 125 {
            brightness.targetBrightness -= 0.05
            uiState.flashToast("Backlight \(Int(round(brightness.targetBrightness * 100)))%")
        } else if Date().timeIntervalSince(shownAt) > 0.6 {
            hide()
        }
    }

    private func revealCursor() {
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
        scheduleCursorHide(after: 2.2)
    }

    private func scheduleCursorHide(after delay: TimeInterval) {
        hideCursorItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isShowing, !self.cursorHidden else { return }
            NSCursor.hide(); self.cursorHidden = true
        }
        hideCursorItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func openT3Code() {
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.t3tools.t3code" || ($0.localizedName?.localizedCaseInsensitiveContains("T3 Code") == true) }) {
                app.activate(options: [.activateAllWindows])
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        }
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ptr -> OSStatus in
            guard let ptr else { return noErr }
            let me = Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue()
            DispatchQueue.main.async { me.toggleScreensaverEnabled() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x41475356, id: 1), GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
