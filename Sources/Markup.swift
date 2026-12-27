import AppKit

// Selection and marks use points from the top left. Only export uses pixels.
struct Markup {
    enum Tool: Int { case arrow, line, text }
    struct Mark {
        let tool: Tool
        let color: NSColor
        let start, end: CGPoint
        let text: String

        func draw() {
            if tool == .text {
                (text as NSString).draw(at: start, withAttributes: [
                    .font: Markup.font, .foregroundColor: color
                ])
                return
            }
            color.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 3
            path.lineCapStyle = .round
            path.move(to: start)
            path.line(to: end)
            if tool == .arrow {
                let dx = end.x - start.x, dy = end.y - start.y
                let angle = atan2(dy, dx)
                let length = min(15, hypot(dx, dy) * 0.45)
                for a in [angle - 0.48, angle + 0.48] {
                    path.move(to: end)
                    path.line(to: CGPoint(x: end.x - length * cos(a), y: end.y - length * sin(a)))
                }
            }
            path.stroke()
        }
    }

    static let font = NSFont.systemFont(ofSize: 18, weight: .semibold)
    var tool = Tool.arrow
    var color = NSColor.red
    private(set) var marks: [Mark] = []
    private(set) var cancelled = false

    func stroke(_ start: CGPoint, _ end: CGPoint) -> Mark {
        Mark(tool: tool, color: color, start: start, end: end, text: "")
    }

    mutating func add(_ mark: Mark) {
        guard !cancelled else { return }
        if mark.tool == .text {
            guard !mark.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        } else if hypot(mark.start.x - mark.end.x, mark.start.y - mark.end.y) < 2 { return }
        marks.append(mark)
    }

    mutating func undo() { _ = marks.popLast() }
    mutating func cancel() { cancelled = true; marks.removeAll() }

    func rendered(_ image: CGImage, scale: CGFloat) throws -> CGImage {
        guard !cancelled else { throw CancellationError() }
        if marks.isEmpty { return image }
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError(message: "Не удалось создать изображение")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.translateBy(x: 0, y: CGFloat(image.height))
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        marks.forEach { $0.draw() }
        guard let result = ctx.makeImage() else { throw CaptureError(message: "Ошибка разметки") }
        return result
    }
}

struct MarkupLayout {
    let canvas, bar: CGRect
    let zoom: CGFloat
    static let width: CGFloat = 258
    static let height: CGFloat = 42

    init(rect: CGRect, screen: CGRect) {
        let gap: CGFloat = 8
        let w = Self.width, h = Self.height
        let x = max(screen.minX, min(rect.midX - w/2, screen.maxX - w))
        let y = max(screen.minY, min(rect.midY - h/2, screen.maxY - h))
        let options = [
            CGRect(x: x, y: rect.maxY + gap, width: w, height: h),
            CGRect(x: x, y: rect.minY - h - gap, width: w, height: h),
            CGRect(x: rect.maxX + gap, y: y, width: w, height: h),
            CGRect(x: rect.minX - gap - w, y: y, width: w, height: h)
        ]
        if let fit = options.first(where: { screen.contains($0) }) {
            canvas = rect
            bar = fit
            zoom = 1
        } else {
            zoom = min(1, screen.width / rect.width, (screen.height - h - gap) / rect.height)
            canvas = CGRect(x: screen.midX - rect.width * zoom/2, y: screen.minY,
                            width: rect.width * zoom, height: rect.height * zoom)
            bar = CGRect(x: screen.midX - w/2, y: screen.maxY - h, width: w, height: h)
        }
    }

    func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - canvas.minX) / zoom, y: (point.y - canvas.minY) / zoom)
    }
}
