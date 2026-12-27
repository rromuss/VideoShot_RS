import AppKit
import Carbon.HIToolbox

enum OverlayMode {
    case screenshot
    case video

    var title: String {
        switch self {
        case .screenshot: return "Выберите область"
        case .video: return "Выберите область · видео"
        }
    }

    var color: NSColor {
        switch self {
        case .screenshot: return .white
        case .video: return .systemRed
        }
    }
}

/// Stays passive until the user starts editing the frozen selection.
private final class PassivePanel: NSPanel {
    init(frame: NSRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(frame, display: false)
    }

    weak var editor: MarkupView?
    override var canBecomeKey: Bool { editor != nil }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let editor, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.keyCode == kVK_ANSI_Z {
            editor.undoMark()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if let editor, event.type == .keyDown {
            if event.keyCode == kVK_Escape { editor.cancel(); return }
            if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               event.keyCode == kVK_ANSI_Z { editor.undoMark(); return }
        }
        super.sendEvent(event)
    }
    override var canBecomeMain: Bool { false }
}

/// The selection overlay: one transparent panel per display.
@MainActor
final class SelectionOverlay {
    /// The second argument is the selected rectangle in global AppKit coordinates.
    var onSelect: ((CaptureArea, NSRect) -> Void)?
    var onCancel: (() -> Void)?

    private struct Display {
        let id: CGDirectDisplayID
        let panel: PassivePanel
        let still: StillView
        let selection: SelectionView
    }

    private var displays: [Display] = []

    /// Video is recorded live, so the frozen picture is shown only for a screenshot.
    var mode: OverlayMode = .screenshot {
        didSet {
            for display in displays {
                display.still.isHidden = mode == .video
                display.selection.mode = mode
            }
        }
    }

    /// Until `freeze` is called the mouse goes to the apps below, so that hover popups stay open.
    func show() {
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let panel = PassivePanel(frame: screen.frame, level: .screenSaver)
            panel.ignoresMouseEvents = true
            let bounds = NSRect(origin: .zero, size: screen.frame.size)
            let container = NSView(frame: bounds)
            container.wantsLayer = true
            let still = StillView(frame: bounds)
            still.isHidden = mode == .video
            container.addSubview(still)
            let view = SelectionView(frame: bounds)
            view.wantsLayer = true
            container.addSubview(view)
            view.mode = mode
            view.onCancel = { [weak self] in self?.onCancel?() }
            view.onSelect = { [weak self] rect in
                let global = NSRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY,
                                    width: rect.width, height: rect.height)
                self?.onSelect?(CaptureArea(displayID: displayID, rect: rect), global)
            }
            panel.contentView = container
            panel.orderFrontRegardless()
            displays.append(Display(id: displayID, panel: panel, still: still, selection: view))
        }
        NSCursor.crosshair.set()
    }

    /// Shows the frozen pictures and starts accepting the mouse.
    func freeze(_ pictures: [CGDirectDisplayID: FrozenDisplay]) {
        for display in displays {
            if let picture = pictures[display.id] { display.still.show(picture.image) }
            display.panel.ignoresMouseEvents = false
        }
        NSCursor.crosshair.set()
    }

    func copyMarkup() {
        for display in displays {
            if let editor = display.panel.editor {
                editor.copyMarkup()
                return
            }
        }
    }

    func undoMark() { displays.forEach { $0.panel.editor?.undoMark() } }

    func edit(_ area: CaptureArea, picture: FrozenDisplay, copy: @escaping (Markup) -> Void) throws {
        let rect = area.rect
        let scale = picture.scale
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                            width: rect.width * scale, height: rect.height * scale)
        guard let display = displays.first(where: { $0.id == area.displayID }),
              let crop = picture.image.cropping(to: pixels),
              let container = display.panel.contentView else {
            throw CaptureError(message: "Область снимка недоступна")
        }
        for item in displays {
            item.selection.isHidden = true
            if item.id != area.displayID {
                item.panel.contentView?.layer?.backgroundColor = NSColor.black.cgColor
                item.still.alphaValue = 0.55
            }
        }
        var safe = container.bounds
        if let screen = display.panel.screen {
            let visible = screen.visibleFrame
            safe = CGRect(x: visible.minX - screen.frame.minX, y: screen.frame.maxY - visible.maxY,
                          width: visible.width, height: visible.height)
        }
        let editor = MarkupView(frame: container.bounds, rect: rect, image: crop, safe: safe)
        editor.onCopy = copy
        editor.onCancel = onCancel
        container.addSubview(editor)
        display.panel.editor = editor
        display.panel.makeKey()
        display.panel.makeFirstResponder(editor)
        NSCursor.arrow.set()
    }

    func close() {
        displays.forEach { $0.panel.orderOut(nil) }
        displays.removeAll()
        NSCursor.arrow.set()
    }
}

/// The frozen picture below the selection. It has its own layer, so it is not redrawn while dragging.
private final class StillView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let layer = CALayer()
        layer.contentsGravity = .resize
        self.layer = layer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
    }
}

private final class SelectionView: NSView {
    var onSelect: ((NSRect) -> Void)?
    var onCancel: (() -> Void)?
    var mode: OverlayMode = .screenshot { didSet { needsDisplay = true } }

    private var start: NSPoint?
    private var selection: NSRect?

    /// Matches ScreenCaptureKit coordinates: origin at the top left.
    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, point.x), y: min(start.y, point.y),
                           width: abs(point.x - start.x), height: abs(point.y - start.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        // A click without dragging cancels, like the macOS screenshot does.
        if let rect = selection?.integral.intersection(bounds), rect.width >= 5, rect.height >= 5 {
            onSelect?(rect)
        } else {
            onCancel?()
        }
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()

        if let selection {
            // Not fully transparent: a clear pixel would let the mouse events through.
            NSColor.black.withAlphaComponent(0.01).setFill()
            selection.fill(using: .copy)
            mode.color.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
        } else {
            drawTitle()
        }
    }

    private func drawTitle() {
        let text = NSAttributedString(string: mode.title, attributes: [
            .font: NSFont.systemFont(ofSize: 22, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        let box = NSRect(x: bounds.midX - size.width / 2 - 20, y: bounds.midY - size.height / 2 - 12,
                         width: size.width + 40, height: size.height + 24)
        let background: NSColor = mode == .video ? .systemRed : .black
        background.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12).fill()
        text.draw(at: NSPoint(x: box.minX + 20, y: box.minY + 12))
    }
}

/// The border around the area being recorded. Clicks pass through it.
@MainActor
final class RecordingFrame {
    private static let thickness: CGFloat = 3
    private let panel: NSPanel

    /// `rect` is in global AppKit coordinates.
    init(around rect: NSRect) {
        let frame = rect.insetBy(dx: -Self.thickness, dy: -Self.thickness)
        panel = PassivePanel(frame: frame, level: .screenSaver)
        panel.ignoresMouseEvents = true
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.borderWidth = Self.thickness
        view.layer?.borderColor = NSColor.systemRed.cgColor
        panel.contentView = view
    }

    func show() { panel.orderFrontRegardless() }
    func close() { panel.orderOut(nil) }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
