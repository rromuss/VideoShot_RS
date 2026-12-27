import AppKit
import Carbon.HIToolbox

@MainActor
func markupChecks(store: Storage, now: Date) throws {
    let shortcut = Shortcut.markup
    try check(shortcut.code == kVK_ANSI_C && shortcut.title == "⇧⌘C")
    try check(!shortcut.matches(.initial))
    let otherLabel = Shortcut(code: shortcut.code, modifiers: shortcut.modifiers, label: "С")
    var active: Int? = 7
    try check(!shortcut.install(reserved: shortcut.matches(otherLabel), current: &active,
                                register: { 8 }, release: { _ in fatalError() }))
    try check(active == 7)
    try check(try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(shortcut)).matches(shortcut))

    var key = Trigger()
    try check(key.markupPress(in: .idle) == .begin)
    try check(key.markupPress(in: .selecting) == .ignore)
    try check(key.markupPress(in: .marking) == .ignore)
    key.release()
    try check(key.markupPress(in: .selecting) == .ignore)
    try check(key.markupPress(in: .marking) == .ignore)
    for busy in [CaptureState.recording(voice: true), .recording(voice: false), .finishing] {
        key.release()
        try check(key.markupPress(in: busy) == .ignore)
    }
    key.release()
    try check(key.markupPress(in: .idle) == .begin)
    let safe = CGRect(x: 0, y: 24, width: 1280, height: 740)
    let areas = [CGRect(x: 10, y: 30, width: 180, height: 80),
                 CGRect(x: 1190, y: 700, width: 90, height: 64),
                 CGRect(x: 0, y: 0, width: 80, height: 800),
                 CGRect(x: 1200, y: 0, width: 80, height: 800),
                 CGRect(x: 0, y: 0, width: 1280, height: 800)]
    for rect in areas {
        let layout = MarkupLayout(rect: rect, screen: safe)
        try check(safe.contains(layout.bar) && !layout.canvas.intersects(layout.bar))
        let corner = layout.local(CGPoint(x: layout.canvas.maxX, y: layout.canvas.maxY))
        try check(abs(corner.x - rect.width) < 0.001 && abs(corner.y - rect.height) < 0.001)
    }
    try check(MarkupLayout(rect: areas[0], screen: safe).bar.minY > areas[0].maxY)
    try check(MarkupLayout(rect: areas[1], screen: safe).bar.maxY < areas[1].minY)

    for factor in [1, 2] {
        let scale = CGFloat(factor)
        let ctx = CGContext(data: nil, width: 240 * factor, height: 160 * factor, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(CGRect(x: 30, y: 132, width: 8, height: 8))
        let frozen = FrozenDisplay(image: ctx.makeImage()!, scale: scale)
        let rect = CGRect(x: 30, y: 20, width: 140, height: 100)
        var doc = Markup()
        try check(doc.tool == .arrow && doc.color == .red && doc.marks.isEmpty)
        doc.add(doc.stroke(CGPoint(x: 12, y: 15), CGPoint(x: 90, y: 15)))
        doc.tool = .line
        doc.color = .blue
        doc.add(doc.stroke(CGPoint(x: 10, y: 40), CGPoint(x: 130, y: 40)))
        let before = try Capture.screenshot(rect, from: frozen, markup: doc)
        doc.add(.init(tool: .text, color: .black, start: CGPoint(x: 10, y: 60), end: .zero, text: "Тест"))
        let result = try Capture.screenshot(rect, from: frozen, markup: doc)
        let bitmap = NSBitmapImageRep(data: result.png)!
        func pixel(_ x: Int, _ y: Int) -> NSColor {
            bitmap.colorAt(x: x * factor, y: y * factor)!.usingColorSpace(.sRGB)!
        }
        try check(bitmap.pixelsWide == 140 * factor && bitmap.pixelsHigh == 100 * factor)
        try check(pixel(2, 2).redComponent < 0.1 && pixel(139, 99).greenComponent > 0.9)
        try check(pixel(40, 15).greenComponent < 0.25 && pixel(40, 15).redComponent > 0.9)
        try check(pixel(40, 40).redComponent < 0.1 && pixel(40, 40).blueComponent > 0.9)
        try check((60..<85).contains { y in (10..<70).contains { x in pixel(x,y).blueComponent < 0.5 } })
        doc.undo()
        try check(try Capture.screenshot(rect, from: frozen, markup: doc).png == before.png)
        doc.undo()
        doc.undo()
        doc.undo()
        try check(try Capture.screenshot(rect, from: frozen, markup: doc).png == Capture.screenshot(rect, from: frozen).png)
        doc.cancel()
        try fails { _ = try store.savePNG(Capture.screenshot(rect, from: frozen, markup: doc).png, now: now) }
        try check(!FileManager.default.fileExists(atPath: store.folder.path) ||
                  (try FileManager.default.contentsOfDirectory(atPath: store.folder.path)).isEmpty)
        // A new press copies once. Autorepeat can arrive both before and after closing the overlay.
        key.release()
        var outputs: [URL] = []
        for phase in [CaptureState.marking, .marking, .idle, .idle] {
            switch key.markupPress(in: phase) {
            case .copy: outputs.append(try store.savePNG(result.png, now: now))
            case .begin: throw Failure.assertion(#line)
            case .ignore: break
            }
        }
        try check(outputs.count == 1)
        try check(try FileManager.default.contentsOfDirectory(atPath: store.folder.path).count == 1)
        let saved = outputs[0]
        try check(try Data(contentsOf: saved) == result.png)
        try check(try store.clean(now: now.addingTimeInterval(86400)) == 0 && !FileManager.default.fileExists(atPath: saved.path))
    }
}
