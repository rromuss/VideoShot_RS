import AppKit
import Carbon.HIToolbox
import os
import ServiceManagement

let log = Logger(subsystem: "pro.ivol.videoshot", category: "app")

/// System-wide hotkey with press and release events. Needs no extra permissions.
@MainActor
final class HotKey {
    private static var active: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false
    private static let signature: OSType = 0x5653_4854 // "VSHT"

    private let id: UInt32
    private var ref: EventHotKeyRef?
    private let onPress: () -> Void
    private let onRelease: () -> Void

    init?(keyCode: Int, onPress: @escaping () -> Void, onRelease: @escaping () -> Void = {}) {
        self.onPress = onPress
        self.onRelease = onRelease
        id = Self.nextID
        Self.nextID += 1
        Self.installHandler()
        let status = RegisterEventHotKey(UInt32(keyCode), 0, EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr else {
            log.error("Cannot register key \(keyCode), status \(status)")
            return nil
        }
        Self.active[id] = self
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.active[id] = nil
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                guard let hotKey = HotKey.active[id] else { return }
                if pressed { hotKey.onPress() } else { hotKey.onRelease() }
            }
            return noErr
        }, types.count, &types, nil, nil)
    }
}

/// The function key that controls VideoShot, chosen in the menu bar menu.
enum TriggerKey {
    static let all: [(name: String, code: Int)] = [
        ("F1", kVK_F1), ("F2", kVK_F2), ("F3", kVK_F3), ("F4", kVK_F4), ("F5", kVK_F5),
        ("F6", kVK_F6), ("F7", kVK_F7), ("F8", kVK_F8), ("F9", kVK_F9), ("F10", kVK_F10),
        ("F11", kVK_F11), ("F12", kVK_F12), ("F13", kVK_F13), ("F14", kVK_F14), ("F15", kVK_F15),
        ("F16", kVK_F16), ("F17", kVK_F17), ("F18", kVK_F18), ("F19", kVK_F19), ("F20", kVK_F20),
    ]
    private static let defaultsKey = "triggerKeyCode"

    static var saved: Int {
        get {
            guard let code = UserDefaults.standard.object(forKey: defaultsKey) as? Int,
                  all.contains(where: { $0.code == code }) else { return kVK_F13 }
            return code
        }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    static func name(_ code: Int) -> String { all.first { $0.code == code }?.name ?? "\(code)" }

    /// Keys taken by enabled macOS shortcuts without modifiers: macOS handles those itself.
    static func usedBySystem() -> Set<Int> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let hotKeys = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let modifierMask = cmdKey | shiftKey | optionKey | controlKey
        return Set(hotKeys.compactMap { hotKey in
            guard hotKey[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = hotKey[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = hotKey[kHISymbolicHotKeyModifiers as String] as? Int,
                  modifiers & modifierMask == 0 else { return nil }
            return code
        })
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum State {
        case idle
        case selecting
        case recording(voice: Bool)
        case finishing
    }

    private var state: State = .idle { didSet { updateIcon() } }
    private var keyHeld = false
    private var stopRequested = false

    private var statusItem: NSStatusItem!
    private let keyMenu = NSMenu()
    private var triggerKey: HotKey?
    private var escapeKey: HotKey?
    private var overlay: SelectionOverlay?
    /// The displays as they were when the key was pressed, kept only during the selection.
    private var frozen: [CGDirectDisplayID: FrozenDisplay] = [:]
    private var frame: RecordingFrame?
    private var recorder: Recorder?
    private var mouseMonitors: [Any] = []
    private var cleanupTimer: Timer?
    private lazy var updater = Updater(isBusy: { [weak self] in self?.isBusy ?? false })

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        let keyItem = NSMenuItem(title: "Клавиша", action: nil, keyEquivalent: "")
        keyMenu.delegate = self
        keyMenu.autoenablesItems = false
        keyItem.submenu = keyMenu
        menu.addItem(keyItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        statusItem.menu = menu
        updateIcon()

        let keyCode = TriggerKey.saved
        if !registerTrigger(keyCode) { showError("Клавиша \(TriggerKey.name(keyCode)) занята другим приложением") }

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        VideoStore.deleteExpired()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in VideoStore.deleteExpired() }

        if Bundle.main.bundlePath.hasPrefix("/Applications/"), SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() } catch {
                log.error("Cannot enable start at login: \(error.localizedDescription, privacy: .public)")
            }
        }
        updater.start()
        log.notice("Started")
    }

    private var isBusy: Bool {
        if case .idle = state { return keyHeld }
        return true
    }

    // MARK: Key choice

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === keyMenu else { return }
        var idle = false
        if case .idle = state { idle = true }
        let current = TriggerKey.saved
        let used = TriggerKey.usedBySystem()
        menu.removeAllItems()
        for key in TriggerKey.all {
            let taken = used.contains(key.code)
            let item = NSMenuItem(title: taken ? "\(key.name) · занята macOS" : key.name,
                                  action: #selector(chooseKey(_:)), keyEquivalent: "")
            item.target = self
            item.tag = key.code
            item.state = key.code == current ? .on : .off
            item.isEnabled = idle && !taken
            menu.addItem(item)
        }
    }

    @objc private func chooseKey(_ sender: NSMenuItem) {
        guard case .idle = state else { return }
        let previous = TriggerKey.saved
        if registerTrigger(sender.tag) {
            TriggerKey.saved = sender.tag
            log.notice("Key changed to \(TriggerKey.name(sender.tag), privacy: .public)")
        } else {
            _ = registerTrigger(previous)
            showError("Клавиша \(TriggerKey.name(sender.tag)) занята другим приложением")
        }
    }

    private func registerTrigger(_ keyCode: Int) -> Bool {
        triggerKey?.unregister()
        keyHeld = false
        triggerKey = HotKey(keyCode: keyCode,
                            onPress: { [weak self] in self?.keyPressed() },
                            onRelease: { [weak self] in self?.keyReleased() })
        return triggerKey != nil
    }

    // MARK: Key

    private func keyPressed() {
        log.notice("Key down")
        guard !keyHeld else { return }
        keyHeld = true
        switch state {
        case .idle: beginSelection()
        case .selecting: overlay?.mode = .video
        case .recording, .finishing: break
        }
    }

    private func keyReleased() {
        log.notice("Key up")
        keyHeld = false
        if case .recording(voice: true) = state { stopRecording() }
    }

    // MARK: Selection

    private func beginSelection() {
        state = .selecting
        let overlay = SelectionOverlay()
        overlay.onCancel = { [weak self] in self?.cancelSelection() }
        overlay.onSelect = { [weak self] area, globalRect in self?.selected(area, globalRect) }
        // On screen before the capture starts, so that it gets excluded from the pictures.
        overlay.show()
        self.overlay = overlay
        escapeKey = HotKey(keyCode: kVK_Escape, onPress: { [weak self] in self?.cancelSelection() })

        Task {
            do {
                let pictures = try await Capture.freezeDisplays()
                // The selection may have been cancelled, or even started again, in the meantime.
                guard self.overlay === overlay else { return }
                frozen = pictures
                overlay.freeze(pictures)
                log.notice("Screen frozen")
            } catch {
                guard self.overlay === overlay else { return }
                cancelSelection()
                showError(error.localizedDescription)
            }
        }
    }

    private func closeOverlay() {
        escapeKey?.unregister()
        escapeKey = nil
        overlay?.close()
        overlay = nil
        frozen = [:]
    }

    private func cancelSelection() {
        guard case .selecting = state else { return }
        closeOverlay()
        state = .idle
    }

    private func selected(_ area: CaptureArea, _ globalRect: NSRect) {
        guard case .selecting = state, let mode = overlay?.mode else { return }
        let picture = frozen[area.displayID]
        closeOverlay()
        if mode == .video {
            startRecording(area, globalRect, voice: false)
        } else if keyHeld {
            startRecording(area, globalRect, voice: true)
        } else {
            takeScreenshot(area, from: picture)
        }
    }

    private func takeScreenshot(_ area: CaptureArea, from picture: FrozenDisplay?) {
        state = .idle
        do {
            guard let picture else {
                throw CaptureError(message: "Display \(area.displayID) is not available for capture")
            }
            try Capture.screenshotToClipboard(area.rect, from: picture)
            log.notice("Screenshot in the clipboard")
        } catch { showError(error.localizedDescription) }
    }

    // MARK: Recording

    private func startRecording(_ area: CaptureArea, _ globalRect: NSRect, voice: Bool) {
        state = .recording(voice: voice)
        stopRequested = false

        // On screen before the capture starts, so that it gets excluded from the video.
        let frame = RecordingFrame(around: globalRect)
        frame.show()
        self.frame = frame
        if !voice { watchClicks(outside: globalRect) }

        let recorder = Recorder()
        recorder.onInterrupted = { [weak self] error in
            log.error("Recording interrupted: \(error?.localizedDescription ?? "no error", privacy: .public)")
            self?.stopRecording()
        }
        Task {
            do {
                try await recorder.start(area, withVoice: voice)
                log.notice("Recording started, voice: \(voice)")
                self.recorder = recorder
                // The key or the mouse may have asked to stop while the capture was starting.
                if stopRequested { finishRecording(recorder) }
            } catch {
                endRecording()
                showError(error.localizedDescription)
            }
        }
    }

    private func stopRecording() {
        guard case .recording = state, !stopRequested else { return }
        stopRequested = true
        if let recorder { finishRecording(recorder) }
    }

    private func finishRecording(_ recorder: Recorder) {
        state = .finishing
        Task {
            do {
                let url = try await recorder.stop()
                try VideoStore.copyToClipboard(url)
                log.notice("Video in the clipboard: \(url.path, privacy: .public)")
                endRecording()
            } catch {
                endRecording()
                showError(error.localizedDescription)
            }
        }
    }

    private func endRecording() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
        frame?.close()
        frame = nil
        recorder = nil
        state = .idle
    }

    private func watchClicks(outside rect: NSRect) {
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let check: () -> Void = { [weak self] in
            if !rect.contains(NSEvent.mouseLocation) { self?.stopRecording() }
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { _ in check() }) {
            mouseMonitors.append(monitor)
        }
        // Clicks on VideoShot's own menu bar icon are not seen by the global monitor.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: events, handler: { check(); return $0 }) {
            mouseMonitors.append(monitor)
        }
    }

    // MARK: Status

    private func updateIcon() {
        var symbol = "camera.viewfinder"
        if case .recording = state { symbol = "record.circle.fill" }
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VideoShot")
    }

    private func showError(_ message: String) {
        log.error("\(message, privacy: .public)")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "VideoShot"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // NSApplication keeps only a weak reference to its delegate.
    withExtendedLifetime(delegate) { app.run() }
}
