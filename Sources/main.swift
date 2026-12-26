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

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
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
    private var printScreenKey: HotKey?
    private var escapeKey: HotKey?
    private var overlay: SelectionOverlay?
    private var frame: RecordingFrame?
    private var recorder: Recorder?
    private var mouseMonitors: [Any] = []
    private var cleanupTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        statusItem.menu = menu
        updateIcon()

        // Karabiner turns Print Screen into F13.
        printScreenKey = HotKey(keyCode: kVK_F13,
                                onPress: { [weak self] in self?.keyPressed() },
                                onRelease: { [weak self] in self?.keyReleased() })
        if printScreenKey == nil { showError("Клавиша F13 занята другим приложением") }

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        VideoStore.deleteExpired()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in VideoStore.deleteExpired() }

        if Bundle.main.bundlePath.hasPrefix("/Applications/"), SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() } catch {
                log.error("Cannot enable start at login: \(error.localizedDescription, privacy: .public)")
            }
        }
        log.notice("Started")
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
        overlay.show()
        self.overlay = overlay
        escapeKey = HotKey(keyCode: kVK_Escape, onPress: { [weak self] in self?.cancelSelection() })
    }

    private func closeOverlay() {
        escapeKey?.unregister()
        escapeKey = nil
        overlay?.close()
        overlay = nil
    }

    private func cancelSelection() {
        guard case .selecting = state else { return }
        closeOverlay()
        state = .idle
    }

    private func selected(_ area: CaptureArea, _ globalRect: NSRect) {
        guard case .selecting = state, let mode = overlay?.mode else { return }
        closeOverlay()
        if mode == .video {
            startRecording(area, globalRect, voice: false)
        } else if keyHeld {
            startRecording(area, globalRect, voice: true)
        } else {
            takeScreenshot(area)
        }
    }

    private func takeScreenshot(_ area: CaptureArea) {
        state = .finishing
        Task {
            do { try await Capture.screenshotToClipboard(area) } catch { showError(error.localizedDescription) }
            state = .idle
        }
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
