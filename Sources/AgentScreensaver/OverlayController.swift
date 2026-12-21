import AppKit
import SwiftUI

final class AppSettings: ObservableObject {
    @Published var dimness: Double {
        didSet {
            UserDefaults.standard.set(dimness, forKey: "agentscreensaver.dimness")
        }
    }
    @Published var showDimToast: Bool = false
    @Published var hoveredSessionId: String? = nil
    @Published var autoStartIdleMinutes: Int {
        didSet {
            UserDefaults.standard.set(autoStartIdleMinutes, forKey: "agentscreensaver.idleMinutes")
        }
    }
    @Published var keepAwakeWhileWorking: Bool {
        didSet {
            UserDefaults.standard.set(keepAwakeWhileWorking, forKey: "agentscreensaver.keepAwake")
        }
    }

    private var toastWorkItem: DispatchWorkItem?

    init() {
        let savedDim = UserDefaults.standard.object(forKey: "agentscreensaver.dimness") as? Double
        self.dimness = savedDim ?? 0.85
        self.autoStartIdleMinutes = UserDefaults.standard.integer(forKey: "agentscreensaver.idleMinutes")
        self.keepAwakeWhileWorking = UserDefaults.standard.bool(forKey: "agentscreensaver.keepAwake")
    }

    func adjustDimness(delta: Double) {
        dimness = min(1.0, max(0.25, dimness + delta))
        withAnimation(.easeOut(duration: 0.12)) {
            showDimToast = true
        }
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeIn(duration: 0.35)) {
                self?.showDimToast = false
            }
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: item)
    }
}

private final class VeilWindow: NSWindow {
    var onKeyEvent: ((NSEvent) -> Void)?
    var onMouseMoved: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        onKeyEvent?(event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onMouseMoved?()
    }
}

final class OverlayController {
    private let monitor: OpenCodeMonitor
    private let settings: AppSettings
    private var windows: [VeilWindow] = []
    private var isVisible = false
    private var activatedAt: Date = .distantPast
    private var cursorHidden = false
    private var hideCursorWorkItem: DispatchWorkItem?
    private var screenObserver: Any?

    var isShowing: Bool { isVisible }

    init(monitor: OpenCodeMonitor, settings: AppSettings) {
        self.monitor = monitor
        self.settings = settings
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard !isVisible else { return }
        isVisible = true
        activatedAt = Date()

        buildWindows()
        scheduleCursorHide(after: 1.8)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.teardownWindows()
            self.buildWindows()
        }
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        hideCursorWorkItem?.cancel()
        hideCursorWorkItem = nil
        unhideCursor()

        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }

        teardownWindows()
    }

    private func buildWindows() {
        let screens = NSScreen.screens
        let primaryScreen = NSScreen.main ?? screens.first

        for screen in screens {
            let win = VeilWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.setFrame(screen.frame, display: true)
            win.backgroundColor = .black
            win.isOpaque = true
            win.hasShadow = false
            win.level = .screenSaver
            win.acceptsMouseMovedEvents = true
            win.ignoresMouseEvents = false
            win.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle
            ]

            win.onKeyEvent = { [weak self] event in
                self?.handleKey(event)
            }
            win.onMouseMoved = { [weak self] in
                self?.handleMouseActivity()
            }

            if screen == primaryScreen {
                let rootView = NeuralFieldView(
                    monitor: monitor,
                    settings: settings,
                    onSelectSession: { [weak self] session in
                        self?.openT3Code(for: session)
                    },
                    onDismissBackground: { [weak self] in
                        self?.dismissIfPastGracePeriod()
                    }
                )
                let hosting = NSHostingView(rootView: rootView)
                hosting.frame = CGRect(origin: .zero, size: screen.frame.size)
                hosting.autoresizingMask = [.width, .height]
                win.contentView = hosting
            } else {
                // Keep external displays 100% pure black
                let blackView = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
                blackView.wantsLayer = true
                blackView.layer?.backgroundColor = NSColor.black.cgColor
                win.contentView = blackView
            }

            win.alphaValue = 0.0
            win.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                win.animator().alphaValue = 1.0
            }

            windows.append(win)
        }

        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()
    }

    private func teardownWindows() {
        for win in windows {
            win.orderOut(nil)
        }
        windows.removeAll()
    }

    private func dismissIfPastGracePeriod() {
        guard Date().timeIntervalSince(activatedAt) > 0.6 else { return }
        hide()
    }

    private func handleKey(_ event: NSEvent) {
        switch event.keyCode {
        case 126: // Up arrow -> brighter
            settings.adjustDimness(delta: 0.10)
        case 125: // Down arrow -> dimmer
            settings.adjustDimness(delta: -0.10)
        default:
            dismissIfPastGracePeriod()
        }
    }

    private func handleMouseActivity() {
        unhideCursor()
        scheduleCursorHide(after: 2.4)
    }

    private func scheduleCursorHide(after delay: TimeInterval) {
        hideCursorWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isVisible else { return }
            if !self.cursorHidden {
                NSCursor.hide()
                self.cursorHidden = true
            }
        }
        hideCursorWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func unhideCursor() {
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }

    func openT3Code(for session: AgentSession? = nil) {
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let t3BundleIds = [
                "com.t3tools.t3code",
                "com.t3tools.t3code.beta",
                "com.t3.code"
            ]
            for app in NSWorkspace.shared.runningApplications {
                if let bid = app.bundleIdentifier, t3BundleIds.contains(bid) {
                    app.activate(options: [.activateAllWindows])
                    return
                }
                if let name = app.localizedName, name.localizedCaseInsensitiveContains("T3 Code") {
                    app.activate(options: [.activateAllWindows])
                    return
                }
            }
            // Fallback: try launching T3 Code if installed
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }
}
