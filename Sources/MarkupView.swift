import AppKit

final class MarkupView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let placement: MarkupLayout
    private let crop: NSImage
    private let bar: NSView
    private var document = Markup()
    private var draft: Markup.Mark?
    private var field: NSTextField?
    private var anchor = CGPoint.zero
    private var palette = false
    private let colors: [NSColor] = [.red, .systemOrange, .yellow, .systemGreen, .systemBlue, .white, .black]
    var onCopy: ((Markup) -> Void)?
    var onCancel: (() -> Void)?

    init(frame: CGRect, rect: CGRect, image: CGImage, safe: CGRect) {
        placement = MarkupLayout(rect: rect, screen: safe)
        crop = NSImage(cgImage: image, size: rect.size)
        bar = NSView(frame: placement.bar)
        super.init(frame: frame)
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.98).cgColor
        bar.layer?.cornerRadius = 11
        bar.layer?.borderWidth = 1
        bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        addSubview(bar)
        updateBar()
    }

    required init?(coder: NSCoder) { nil }

    private func updateBar() {
        bar.subviews.forEach { $0.removeFromSuperview() }
        let icons = ["arrow.up.right", "line.diagonal", "textformat", "circle.fill",
                     "arrow.uturn.backward", "doc.on.doc", "xmark"]
        let titles = ["Стрелка", "Линия", "Текст", "Цвет", "Отменить (⌘Z)", "Копировать", "Закрыть (Esc)"]
        let shades = ["Красный", "Оранжевый", "Жёлтый", "Зелёный", "Синий", "Белый", "Чёрный"]
        for i in icons.indices {
            let title = palette ? shades[i] : titles[i]
            let symbol = palette ? "circle.fill" : icons[i]
            let button = NSButton(title: title, target: self, action: #selector(performAction(_:)))
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
                button.image = image
                button.imagePosition = .imageOnly
            } else {
                button.title = ["↗", "╱", "T", "●", "↶", "✓", "×"][i]
            }
            button.frame = NSRect(x: 5 + i * 36, y: 5, width: 32, height: 32)
            button.tag = i
            button.toolTip = title
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.contentTintColor = palette ? colors[i] : (i == 3 ? document.color : .white)
            if palette ? colors[i] == document.color : i == document.tool.rawValue {
                button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
            }
            bar.addSubview(button)
        }
    }

    @objc private func performAction(_ sender: NSButton) {
        let i = sender.tag
        if !palette && i == 5 { copyMarkup(); return }
        commitText()
        if palette {
            document.color = colors[i]
            palette = false
        } else if let tool = Markup.Tool(rawValue: i) {
            document.tool = tool
        } else {
            switch i {
            case 3: palette = true
            case 4: undoMark(); return
            default: cancel(); return
            }
        }
        updateBar()
    }

    func copyMarkup() {
        guard let copy = onCopy else { return }
        onCopy = nil
        commitText()
        copy(document)
    }

    func cancel() {
        onCopy = nil
        document.cancel()
        onCancel?()
    }

    func undoMark() {
        if field != nil { discardText() }
        else if draft != nil { draft = nil }
        else { document.undo() }
        needsDisplay = true
    }

    private func discardText() {
        field?.removeFromSuperview()
        field = nil
        window?.makeFirstResponder(self)
    }

    @objc private func commitText() {
        guard let field else { return }
        let text = field.currentEditor()?.string ?? field.stringValue
        document.add(.init(tool: .text, color: document.color, start: anchor, end: anchor, text: text))
        discardText()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        if palette { palette = false; updateBar() }
        let point = convert(event.locationInWindow, from: nil)
        guard placement.canvas.contains(point) else { return }
        anchor = placement.local(point)
        if document.tool == .text {
            let input = NSTextField(frame: CGRect(x: point.x - 3, y: point.y - 2,
                width: max(60, min(320, bounds.maxX - point.x)), height: 26))
            input.font = NSFont.systemFont(ofSize: 18 * placement.zoom, weight: .semibold)
            input.textColor = document.color
            input.backgroundColor = document.color == .black ? .white : .black
            input.isBordered = false
            input.focusRingType = .none
            input.usesSingleLineMode = true
            input.target = self
            input.action = #selector(commitText)
            addSubview(input, positioned: .below, relativeTo: bar)
            field = input
            window?.makeFirstResponder(input)
        } else {
            draft = document.stroke(anchor, anchor)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard draft != nil else { return }
        draft = document.stroke(anchor, placement.local(convert(event.locationInWindow, from: nil)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard draft != nil else { return }
        document.add(document.stroke(anchor, placement.local(convert(event.locationInWindow, from: nil))))
        draft = nil
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) { cancel() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.48).setFill()
        bounds.fill()
        let area = placement.canvas
        crop.draw(in: area, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        NSColor.white.setStroke()
        NSBezierPath(rect: area.insetBy(dx: -0.5, dy: -0.5)).stroke()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: area).addClip()
        let transform = NSAffineTransform()
        transform.translateX(by: area.minX, yBy: area.minY)
        transform.scale(by: placement.zoom)
        transform.concat()
        document.marks.forEach { $0.draw() }
        draft?.draw()
    }
}
