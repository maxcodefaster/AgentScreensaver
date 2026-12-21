import AppKit
import Carbon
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
            return stored ?? 0.14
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
            if current > targetBrightness {
                apply(targetBrightness)
            }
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

    private var windows: [VeilWindow] = []
    private var hotKeyRef: EventHotKeyRef?
    private var idleTimer: Timer?
    private var hideCursorItem: DispatchWorkItem?
    private var cursorHidden = false
    private var shownAt: Date = .distantPast
    private var isShowing = false

    /// Idle auto-start in minutes (default: 3 min; override via `defaults write com.maxcodefaster.agentscreensaver idleMinutes <N>`).
    private var idleTimeoutMinutes: Int {
        if let val = UserDefaults.standard.object(forKey: "idleMinutes") as? Int { return val }
        return 3
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // Invisible background daemon — no Dock icon, no Menu Bar icon
        registerHotKey()
        startIdleWatcher()
        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        brightness.restore()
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
        case 126: // Up arrow -> brighter backlight
            brightness.targetBrightness += 0.05
            uiState.flashToast("Backlight \(Int(round(brightness.targetBrightness * 100)))%")
        case 125: // Down arrow -> darker backlight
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
