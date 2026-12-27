import AppKit
import Carbon.HIToolbox
import os
import ServiceManagement

let log = Logger(subsystem: "io.github.rromuss.videoshot-rs", category: "app")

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

    init?(keyCode: Int, modifiers: Int = 0, onPress: @escaping () -> Void, onRelease: @escaping () -> Void = {}) {
        self.onPress = onPress
        self.onRelease = onRelease
        id = Self.nextID
        Self.nextID += 1
        Self.installHandler()
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(), UInt32(kEventHotKeyExclusive), &ref)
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
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var state: CaptureState = .idle { didSet { updateIcon() } }
    private var trigger = Trigger()
    private var markupTrigger = Trigger()
    private var stopRequested = false

    private var statusItem: NSStatusItem!
    private let storage = Storage()
    private var output: Output?
    private var shortcut = Shortcut.initial
    private var markupShortcut = Shortcut.markup
    private var markupKey: HotKey?
    private var wantsMarkup = false
    private var configuring = false
    private var recordExisting: ((Shortcut) -> Void)?
    private var cleanupFailed = false
    private var triggerKey: HotKey?
    private var escapeKey: HotKey?
    private var overlay: SelectionOverlay?
    /// The displays as they were when the key was pressed, kept only during the selection.
    private var frozen: [CGDirectDisplayID: FrozenDisplay] = [:]
    private var frame: RecordingFrame?
    private var recorder: Recorder?
    private var mouseMonitors: [Any] = []
    private var cleanupTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon()
        if let data = UserDefaults.standard.data(forKey: "shortcut"),
           let saved = try? JSONDecoder().decode(Shortcut.self, from: data), saved.valid {
            shortcut = saved
        }
        register(shortcut, markup: false)
        if let data = UserDefaults.standard.data(forKey: "markupShortcut"),
           let saved = try? JSONDecoder().decode(Shortcut.self, from: data), saved.valid {
            markupShortcut = saved
        }
        register(markupShortcut, markup: true)
        clean()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.clean() }
        }

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        if Bundle.main.bundlePath.hasPrefix("/Applications/"), SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() } catch {
                log.error("Cannot enable start at login")
            }
        }
        log.notice("Started")
    }

    private func clean() {
        do { cleanupFailed = try storage.clean() > 0 }
        catch { cleanupFailed = true }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        menu.removeAllItems()
        var available = false
        if case .idle = state { available = !trigger.held && !configuring }
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = available
            return item
        }
        let suffix = triggerKey == nil ? " (недоступно)" : ""
        _ = add("Быстрый захват · \(shortcut.title)\(suffix)…", #selector(chooseKey(_:)))
        let unavailable = markupKey == nil ? " (недоступно)" : ""
        add("Разметка · \(markupShortcut.title)\(unavailable)…", #selector(chooseKey(_:))).tag = 1
        let folder = add("Папка · \(storage.folder.lastPathComponent)…", #selector(chooseFolder))
        folder.toolTip = storage.folder.path
        let retention = add("Хранить · \(storage.hours) ч", #selector(changeHours(_:)))
        let options = NSMenu()
        for hours in Storage.intervals {
            let item = options.addItem(withTitle: "\(hours) ч", action: #selector(changeHours(_:)), keyEquivalent: "")
            item.tag = hours
            item.target = self
            item.state = storage.hours == hours ? .on : .off
        }
        retention.submenu = options
        if cleanupFailed {
            menu.addItem(withTitle: "Очистка неполная · повтор через час", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    @objc private func changeHours(_ sender: NSMenuItem) {
        storage.hours = sender.tag
        clean()
    }

    @objc private func chooseFolder() {
        configuring = true
        defer { configuring = false }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = false
        panel.prompt = "Выбрать"
        panel.directoryURL = storage.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try storage.select(url) }
        catch { showError("Папка недоступна для записи. Выбери обычную папку без символических ссылок.") }
    }

    @objc private func chooseKey(_ sender: NSMenuItem) {
        configuring = true
        defer { configuring = false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Нажми новое сочетание"
        alert.informativeText = "Используй ⌘, ⌥ или ⌃ с клавишей либо F1–F20. Esc отменяет выбор."
        alert.addButton(withTitle: "Отмена")
        var choice: Shortcut?
        // Carbon consumes shortcuts that are already registered before the local monitor sees them.
        recordExisting = { shortcut in
            choice = shortcut
            NSApp.stopModal()
        }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !event.isARepeat else { return nil }
            if event.keyCode != kVK_Escape { choice = .from(event) }
            NSApp.stopModal()
            return nil
        }
        alert.runModal()
        recordExisting = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let choice { register(choice, markup: sender.tag == 1) }
    }

    private func register(_ next: Shortcut, markup: Bool) {
        var current = markup ? markupKey : triggerKey
        if current != nil, next.matches(markup ? markupShortcut : shortcut) { return }
        let overlaps = markup ? triggerKey != nil && next.matches(shortcut)
                              : markupKey != nil && next.matches(markupShortcut)
        var list: Unmanaged<CFArray>?
        let system = CopySymbolicHotKeys(&list) == noErr ? list?.takeRetainedValue() as? [[String: Any]] : nil
        let ok = next.install(reserved: overlaps || next.reserved(in: system ?? []), current: &current, register: {
            HotKey(keyCode: next.code, modifiers: next.modifiers, onPress: { [weak self] in
                guard let self else { return }
                if let record = self.recordExisting { record(next); return }
                if !markup, case .marking = self.state, next.code == kVK_ANSI_Z, next.modifiers == cmdKey {
                    self.overlay?.undoMark()
                    return
                }
                if markup { self.markupPressed() } else { self.keyPressed() }
            }, onRelease: { [weak self] in
                if markup { self?.markupTrigger.release() } else { self?.keyReleased() }
            })
        }, release: { $0.unregister() })
        guard ok else {
            let title = markup ? "Разметка" : "Быстрый захват"
            showError("Сочетание \(next.title) занято или недоступно. Выбери другое в меню «\(title)».")
            return
        }
        if markup { markupTrigger.release(); markupKey = current; markupShortcut = next }
        else { triggerKey = current; shortcut = next }
        UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: markup ? "markupShortcut" : "shortcut")
    }

    private func markupPressed() {
        guard !configuring else { return }
        switch markupTrigger.markupPress(in: state) {
        case .begin where !trigger.held: beginSelection(markup: true)
        case .copy: overlay?.copyMarkup()
        default: break
        }
    }

    // MARK: Key

    private func keyPressed() {
        log.notice("Key down")
        guard !wantsMarkup, !configuring, trigger.press() else { return }
        switch state {
        case .idle: beginSelection()
        case .selecting: overlay?.mode = .video
        case .marking, .recording, .finishing: break
        }
    }

    private func keyReleased() {
        log.notice("Key up")
        trigger.release()
        if case .recording(voice: true) = state { stopRecording() }
    }

    // MARK: Selection

    private func beginSelection(markup: Bool = false) {
        wantsMarkup = markup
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
        wantsMarkup = false
        escapeKey?.unregister()
        escapeKey = nil
        overlay?.close()
        overlay = nil
        frozen = [:]
    }

    private func cancelSelection() {
        switch state { case .selecting, .marking: break; default: return }
        closeOverlay()
        state = .idle
    }

    private func selected(_ area: CaptureArea, _ globalRect: NSRect) {
        guard case .selecting = state, let mode = overlay?.mode else { return }
        let picture = frozen[area.displayID]
        if wantsMarkup {
            guard let picture, let overlay else {
                cancelSelection()
                showError("Снимок экрана недоступен")
                return
            }
            state = .marking
            do {
                try overlay.edit(area, picture: picture) { [weak self] document in
                    guard let self, case .marking = self.state else { return }
                    self.closeOverlay()
                    self.takeScreenshot(area, from: picture, markup: document)
                }
            } catch {
                cancelSelection()
                showError(error.localizedDescription)
            }
            return
        }
        closeOverlay()
        switch trigger.mode(secondPress: mode == .video) {
        case .silent:
            startRecording(area, globalRect, voice: false)
        case .voice:
            startRecording(area, globalRect, voice: true)
        case .snapshot:
            takeScreenshot(area, from: picture)
        }
    }

    private func takeScreenshot(_ area: CaptureArea, from picture: FrozenDisplay?, markup: Markup? = nil) {
        state = .idle
        do {
            guard let picture else {
                throw CaptureError(message: "Display \(area.displayID) is not available for capture")
            }
            let image = try Capture.screenshot(area.rect, from: picture, markup: markup)
            let copy = Result { try Capture.copyScreenshot(png: image.png, tiff: image.tiff) }
            do { _ = try storage.savePNG(image.png) }
            catch {
                let status = (try? copy.get()) == nil ? "Буфер обмена недоступен." : "Снимок остался в буфере обмена."
                throw CaptureError(message: "Не удалось сохранить PNG. " + status + " Проверь папку в меню.")
            }
            try copy.get()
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
                let destination: Output
                do { destination = try storage.begin(.mp4) }
                catch { throw CaptureError(message: "Не удалось создать видео. Проверь папку в меню.") }
                self.output = destination
                try await recorder.start(area, withVoice: voice, output: destination)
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
                _ = try await recorder.stop()
                guard let output else { throw POSIXError(.EINVAL) }
                let url = try storage.finish(output)
                try VideoStore.copyToClipboard(url)
                log.notice("Video in the clipboard")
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
        output = nil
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
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VideoShot_RS")
    }

    private func showError(_ message: String) {
        log.error("\(message, privacy: .private)")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "VideoShot_RS"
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
