import AppKit
import CoreGraphics

enum MarkupRenderer {
    static func flatten(base: CGImage, image: CGImage, annotations: [Markup]) -> CGImage? {
        if base === image, annotations.isEmpty { return image }
        let width = image.width
        let height = image.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.interpolationQuality = .high
        if base !== image { context.draw(base, in: rect) }
        context.draw(image, in: rect)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        draw(annotations, scale: 1, transform: { CGPoint(x: $0.x, y: CGFloat(height) - $0.y) }, selected: nil)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    static func draw(_ markups: [Markup], scale: CGFloat, transform: (CGPoint) -> CGPoint, selected: UUID?) {
        for markup in markups {
            stroke(markup, scale: scale, transform: transform)
            if markup.id == selected, let bounds = markup.pixelBounds() {
                let a = transform(CGPoint(x: bounds.minX, y: bounds.minY))
                let b = transform(CGPoint(x: bounds.maxX, y: bounds.maxY))
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                let path = NSBezierPath(rect: rect.insetBy(dx: -2, dy: -2))
                path.lineWidth = 1.5
                path.setLineDash([4, 3], count: 2, phase: 0)
                NSColor.systemBlue.setStroke()
                path.stroke()
                if markup.tool == .text {
                    let knob = NSRect(x: rect.maxX - 6, y: rect.minY - 6, width: 12, height: 12)
                    NSColor.systemBlue.setFill()
                    NSBezierPath(ovalIn: knob).fill()
                    NSColor.white.setStroke()
                    let ring = NSBezierPath(ovalIn: knob.insetBy(dx: 1, dy: 1))
                    ring.lineWidth = 1.5
                    ring.stroke()
                }
            }
        }
    }

    private static func stroke(_ markup: Markup, scale: CGFloat, transform: (CGPoint) -> CGPoint) {
        let width = markup.lineWidth * scale
        switch markup.tool {
        case .pen, .marker, .eraser:
            guard markup.points.count >= 2 else { return }
            let path = NSBezierPath()
            path.move(to: transform(markup.points[0]))
            for point in markup.points.dropFirst() { path.line(to: transform(point)) }
            path.lineWidth = markup.tool == .marker ? width * 3.2 : max(width, markup.tool == .eraser ? 8 * scale : width)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            let color = markup.tool == .marker ? markup.color.withAlpha(markup.color.a * 0.45) : markup.color
            if markup.tool == .eraser {
                NSColor.white.withAlphaComponent(0.85).setStroke()
            } else {
                color.ns.setStroke()
            }
            if markup.dashed { path.setLineDash([7 * scale, 4 * scale], count: 2, phase: 0) }
            path.stroke()
        case .line, .arrow:
            guard markup.points.count >= 2 else { return }
            let start = transform(markup.points[0])
            let end = transform(markup.points[1])
            let path = NSBezierPath()
            if markup.tool == .arrow {
                let angle = atan2(end.y - start.y, end.x - start.x)
                let length = max(12, width * 4)
                let tip = end
                let lineEnd = CGPoint(x: end.x - cos(angle) * length * 0.72, y: end.y - sin(angle) * length * 0.72)
                path.move(to: start)
                path.line(to: lineEnd)
                path.lineWidth = width
                path.lineCapStyle = .round
                markup.color.ns.setStroke()
                if markup.dashed { path.setLineDash([7 * scale, 4 * scale], count: 2, phase: 0) }
                path.stroke()
                let wing = NSBezierPath()
                wing.move(to: tip)
                wing.line(to: CGPoint(x: tip.x - length * cos(angle - 0.42), y: tip.y - length * sin(angle - 0.42)))
                wing.line(to: CGPoint(x: tip.x - length * cos(angle + 0.42), y: tip.y - length * sin(angle + 0.42)))
                wing.close()
                markup.color.ns.setFill()
                wing.fill()
            } else {
                path.move(to: start)
                path.line(to: end)
                path.lineWidth = width
                path.lineCapStyle = .round
                markup.color.ns.setStroke()
                if markup.dashed { path.setLineDash([7 * scale, 4 * scale], count: 2, phase: 0) }
                path.stroke()
            }
        case .rectangle, .roundRect, .ellipse:
            guard let box = viewBox(markup.points, transform: transform) else { return }
            let path: NSBezierPath
            if markup.tool == .ellipse {
                path = NSBezierPath(ovalIn: box)
            } else if markup.tool == .roundRect {
                path = NSBezierPath(roundedRect: box, xRadius: min(16, box.width / 4), yRadius: min(16, box.height / 4))
            } else {
                path = NSBezierPath(rect: box)
            }
            path.lineWidth = width
            markup.color.ns.setStroke()
            if markup.dashed { path.setLineDash([7 * scale, 4 * scale], count: 2, phase: 0) }
            path.stroke()
        case .text:
            guard let pixel = markup.points.first else { return }
            let layout = AnnotationTextLayout(text: markup.text, fontSize: markup.fontSize, width: markup.textWidth, color: markup.color.ns)
            let size = CGSize(width: layout.size.width * scale, height: layout.size.height * scale)
            let topLeft = transform(pixel)
            let rect = CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width + 8, height: size.height + 2)
            if markup.textBackground {
                let fill = markup.color.isBright ? NSColor.black.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.92)
                fill.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: -6, dy: -4), xRadius: 6, yRadius: 6).fill()
            }
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: topLeft.x, y: topLeft.y)
            context.scaleBy(x: scale, y: scale)
            layout.text.draw(with: CGRect(x: 0, y: -layout.size.height, width: markup.textWidth ?? layout.size.width + 8, height: layout.size.height + 2),
                             options: AnnotationTextLayout.options)
            context.restoreGState()
        case .number:
            guard let pixel = markup.points.first else { return }
            let center = transform(pixel)
            let radius = max(12, markup.lineWidth * 3) * scale
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            markup.color.ns.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let font = NSFont.systemFont(ofSize: radius, weight: .bold)
            let ink: NSColor = markup.color.isBright ? .black : .white
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let text = markup.text as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(
                at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2),
                withAttributes: attributes
            )
        case .mosaic, .blur:
            guard let box = viewBox(markup.points, transform: transform) else { return }
            let path = markup.ellipse ? NSBezierPath(ovalIn: box) : NSBezierPath(rect: box)
            path.lineWidth = 1
            NSColor.white.setStroke()
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.stroke()
        }
    }

    private static func viewBox(_ points: [CGPoint], transform: (CGPoint) -> CGPoint) -> CGRect? {
        guard points.count >= 2 else { return nil }
        let a = transform(points[0])
        let b = transform(points[1])
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return rect
    }
}
