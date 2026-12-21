import AppKit
import Carbon
import Combine
import IOKit.pwr_mgt

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = OpenCodeMonitor()
    private let settings = AppSettings()
    private lazy var overlay = OverlayController(monitor: monitor, settings: settings)

    private var statusItem: NSStatusItem!
    private var cancellables = Set<AnyCancellable>()
    private var hotKeyRef: EventHotKeyRef?
    private var idleCheckTimer: Timer?
    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupMenuBar()
        registerGlobalHotKey()
        observeMonitor()
        startIdleWatcher()

        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        releaseSleepAssertion()
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(snapshot: .empty)
        rebuildMenu(snapshot: .empty)
    }

    private func observeMonitor() {
        monitor.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snap in
                guard let self else { return }
                self.updateStatusIcon(snapshot: snap)
                self.rebuildMenu(snapshot: snap)
                self.syncSleepAssertion(snapshot: snap)
            }
            .store(in: &cancellables)

        settings.$keepAwakeWhileWorking
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.syncSleepAssertion(snapshot: self.monitor.snapshot)
                self.rebuildMenu(snapshot: self.monitor.snapshot)
            }
            .store(in: &cancellables)

        settings.$autoStartIdleMinutes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rebuildMenu(snapshot: self.monitor.snapshot)
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon(snapshot: MonitorSnapshot) {
        guard let button = statusItem.button else { return }

        let dotColor: NSColor
        switch snapshot.globalStatus {
        case .attention:
            dotColor = NSColor(red: 1.0, green: 0.65, blue: 0.12, alpha: 1.0)
        case .working:
            dotColor = NSColor(red: 0.25, green: 0.78, blue: 0.98, alpha: 1.0)
        case .failed:
            dotColor = NSColor(red: 1.0, green: 0.35, blue: 0.33, alpha: 1.0)
        case .done:
            dotColor = NSColor(red: 0.22, green: 0.82, blue: 0.56, alpha: 1.0)
        case nil:
            dotColor = NSColor.labelColor.withAlphaComponent(0.45)
        }

        let image = makeStatusDotImage(color: dotColor, filled: snapshot.globalStatus != nil)
        image.isTemplate = false
        button.image = image
        button.imagePosition = .imageLeading

        let liveCount = snapshot.attentionCount + snapshot.activeCount
        button.title = liveCount > 0 ? " \(liveCount)" : ""
    }

    private func makeStatusDotImage(color: NSColor, filled: Bool) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(x: 2.5, y: 2.5, width: 7, height: 7)
        let path = NSBezierPath(ovalIn: rect)
        if filled {
            color.setFill()
            path.fill()
        } else {
            color.setStroke()
            path.lineWidth = 1.3
            path.stroke()
        }
        img.unlockFocus()
        return img
    }

    private func rebuildMenu(snapshot: MonitorSnapshot) {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: overlay.isShowing ? "Ambient-Modus beenden" : "Ambient-Modus starten",
            action: #selector(toggleOverlay),
            keyEquivalent: "A"
        )
        toggleItem.keyEquivalentModifierMask = [.command, .shift]
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        if snapshot.sessions.isEmpty {
            let empty = NSMenuItem(title: "Keine aktiven Agents", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for session in snapshot.sessions {
                let icon: String
                switch session.status {
                case .attention: icon = "🟠"
                case .working:   icon = "🔵"
                case .failed:    icon = "🔴"
                case .done:      icon = "🟢"
                }
                let item = NSMenuItem(
                    title: "\(icon) \(session.displayPrimaryName) — \(session.currentStep)",
                    action: #selector(openT3FromMenu),
                    keyEquivalent: ""
                )
                item.target = self
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        // Auto-start after idle submenu
        let idleParent = NSMenuItem(title: "Auto-Start nach Inaktivität", action: nil, keyEquivalent: "")
        let idleMenu = NSMenu()
        for mins in [0, 1, 2, 5, 10] {
            let label = mins == 0 ? "Aus" : "\(mins) Min."
            let item = NSMenuItem(title: label, action: #selector(selectIdleMinutes(_:)), keyEquivalent: "")
            item.tag = mins
            item.target = self
            item.state = settings.autoStartIdleMinutes == mins ? .on : .off
            idleMenu.addItem(item)
        }
        idleParent.submenu = idleMenu
        menu.addItem(idleParent)

        // Dimness submenu
        let dimParent = NSMenuItem(title: "Helligkeit (↑↓ im Modus)", action: nil, keyEquivalent: "")
        let dimMenu = NSMenu()
        for pct in [35, 55, 75, 90, 100] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(selectDimness(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            item.state = abs(Int(round(settings.dimness * 100)) - pct) <= 5 ? .on : .off
            dimMenu.addItem(item)
        }
        dimParent.submenu = dimMenu
        menu.addItem(dimParent)

        // Optional Keep Awake (off by default, e.g. if user already uses Amphetamine)
        let awakeItem = NSMenuItem(
            title: "Mac wach halten solange Agents laufen",
            action: #selector(toggleKeepAwake),
            keyEquivalent: ""
        )
        awakeItem.target = self
        awakeItem.state = settings.keepAwakeWhileWorking ? .on : .off
        menu.addItem(awakeItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "AgentScreensaver beenden", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggleOverlay() {
        overlay.toggle()
        rebuildMenu(snapshot: monitor.snapshot)
    }

    @objc private func openT3FromMenu() {
        overlay.openT3Code()
    }

    @objc private func selectIdleMinutes(_ sender: NSMenuItem) {
        settings.autoStartIdleMinutes = sender.tag
    }

    @objc private func selectDimness(_ sender: NSMenuItem) {
        settings.dimness = Double(sender.tag) / 100.0
        rebuildMenu(snapshot: monitor.snapshot)
    }

    @objc private func toggleKeepAwake() {
        settings.keepAwakeWhileWorking.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Global Hotkey (Cmd + Shift + A) via Carbon (no Accessibility prompt needed)

    private func registerGlobalHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return noErr }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    delegate.toggleOverlay()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            nil
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x41504C53), id: 1) // 'APLS'
        // Virtual keycode 0 = 'A' on macOS
        RegisterEventHotKey(
            UInt32(kVK_ANSI_A),
            UInt32(cmdKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    // MARK: - Optional Auto-Start on Idle

    private func startIdleWatcher() {
        idleCheckTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let mins = self.settings.autoStartIdleMinutes
            guard mins > 0, !self.overlay.isShowing else { return }
            let anyInput = CGEventType(rawValue: ~0) ?? .null
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            if idle >= Double(mins * 60) {
                self.overlay.show()
                self.rebuildMenu(snapshot: self.monitor.snapshot)
            }
        }
    }

    // MARK: - Optional Sleep Assertion

    private func syncSleepAssertion(snapshot: MonitorSnapshot) {
        let shouldHold = settings.keepAwakeWhileWorking && (snapshot.activeCount > 0 || snapshot.attentionCount > 0)
        if shouldHold && !hasSleepAssertion {
            let reason = "AgentScreensaver: AI coding agents are running" as CFString
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &sleepAssertionID
            )
            if result == kIOReturnSuccess {
                hasSleepAssertion = true
            }
        } else if !shouldHold && hasSleepAssertion {
            releaseSleepAssertion()
        }
    }

    private func releaseSleepAssertion() {
        if hasSleepAssertion {
            IOPMAssertionRelease(sleepAssertionID)
            hasSleepAssertion = false
            sleepAssertionID = 0
        }
    }
}
