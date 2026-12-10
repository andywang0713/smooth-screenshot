import AppKit
import CoreGraphics

enum AnnotTool: Int, CaseIterable {
    case rectangle, roundRect, ellipse, line, arrow, pen, marker, text, mosaic, blur, eraser, number

    var title: String {
        switch self {
        case .rectangle: "矩形"
        case .roundRect: "圆角矩形"
        case .ellipse: "椭圆"
        case .line: "直线"
        case .arrow: "箭头"
        case .pen: "画笔"
        case .marker: "记号笔"
        case .text: "文字"
        case .mosaic: "马赛克"
        case .blur: "模糊"
        case .eraser: "橡皮"
        case .number: "序号"
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .roundRect: "rectangle.roundedtop"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .pen: "pencil.tip"
        case .marker: "highlighter"
        case .text: "text.cursor"
        case .mosaic: "square.grid.3x3.fill"
        case .blur: "drop.halffull"
        case .eraser: "eraser"
        case .number: "1.circle"
        }
    }

    var bakesIntoImage: Bool {
        self == .mosaic || self == .blur || self == .eraser
    }
}

struct AnnotColor: Equatable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat

    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    func sameRGB(as other: AnnotColor) -> Bool {
        abs(r - other.r) < 0.02 && abs(g - other.g) < 0.02 && abs(b - other.b) < 0.02
    }

    func withAlpha(_ alpha: CGFloat) -> AnnotColor {
        AnnotColor(r: r, g: g, b: b, a: alpha)
    }

    var isBright: Bool { r * 0.3 + g * 0.59 + b * 0.11 > 0.68 }

    static let red = AnnotColor(r: 0.93, g: 0.27, b: 0.22, a: 1)
    static let orange = AnnotColor(r: 0.98, g: 0.55, b: 0.16, a: 1)
    static let yellow = AnnotColor(r: 0.98, g: 0.82, b: 0.16, a: 1)
    static let green = AnnotColor(r: 0.18, g: 0.74, b: 0.36, a: 1)
    static let blue = AnnotColor(r: 0.20, g: 0.48, b: 0.96, a: 1)
    static let purple = AnnotColor(r: 0.58, g: 0.34, b: 0.95, a: 1)
    static let white = AnnotColor(r: 1, g: 1, b: 1, a: 1)
    static let black = AnnotColor(r: 0.10, g: 0.10, b: 0.12, a: 1)
    static let palette: [AnnotColor] = [.red, .orange, .yellow, .green, .blue, .purple, .white, .black]
}

struct Markup: Identifiable {
    var id = UUID()
    var tool: AnnotTool
    var points: [CGPoint]
    var color: AnnotColor
    var lineWidth: CGFloat
    var dashed: Bool
    var ellipse: Bool
    var text: String
    var fontSize: CGFloat
    var textBackground: Bool
    var textWidth: CGFloat? = nil

    func pixelBounds() -> CGRect? {
        switch tool {
        case .text:
            guard let origin = points.first, !text.isEmpty else { return nil }
            let size = AnnotationTextLayout(text: text, fontSize: fontSize, width: textWidth).size
            var rect = CGRect(x: origin.x, y: origin.y, width: max(28, size.width + 8), height: max(fontSize, size.height + 2))
            if textBackground { rect = rect.insetBy(dx: -6, dy: -4) }
            return rect.insetBy(dx: -10, dy: -8)
        case .number:
            guard let center = points.first else { return nil }
            let radius = max(12, lineWidth * 3)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        default:
            guard let first = points.first else { return nil }
            var rect = CGRect(origin: first, size: .zero)
            for point in points.dropFirst() {
                rect = rect.union(CGRect(origin: point, size: .zero))
            }
            return rect.insetBy(dx: -max(lineWidth, 4), dy: -max(lineWidth, 4))
        }
    }

    func repaintBounds() -> CGRect? {
        let padding = tool == .arrow ? max(18, lineWidth * 4) : max(4, lineWidth)
        return pixelBounds()?.insetBy(dx: -padding, dy: -padding)
    }

    func scaleHandleContains(_ point: CGPoint, viewScale: CGFloat = 1) -> Bool {
        guard tool == .text, let bounds = pixelBounds() else { return false }
        // Match the visible corner knob, rather than a square inside the text.
        let radius = 8 / max(viewScale, 0.001)
        return hypot(point.x - bounds.maxX, point.y - bounds.maxY) <= radius
    }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        switch tool {
        case .pen, .marker:
            guard let first = points.first else { return false }
            if points.count == 1 { return hypot(first.x - point.x, first.y - point.y) <= tolerance + lineWidth }
            for index in 1..<points.count where Markup.distance(point, points[index - 1], points[index]) <= tolerance + lineWidth / 2 {
                return true
            }
            return false
        case .line, .arrow:
            guard points.count >= 2 else { return false }
            return Markup.distance(point, points[0], points[1]) <= tolerance + lineWidth
        default:
            return pixelBounds()?.insetBy(dx: -tolerance, dy: -tolerance).contains(point) ?? false
        }
    }

    static func distance(_ point: CGPoint, _ start: CGPoint, _ end: CGPoint) -> CGFloat {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = dx * dx + dy * dy
        if length < 0.001 { return hypot(point.x - start.x, point.y - start.y) }
        let t = min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / length))
        return hypot(point.x - (start.x + t * dx), point.y - (start.y + t * dy))
    }

    static func box(from points: [CGPoint]) -> CGRect? {
        guard points.count >= 2 else { return nil }
        let a = points[0]
        let b = points[1]
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        return rect
    }
}

struct ImageLayout {
    var viewRect: CGRect
    var pixelSize: CGSize

    var scale: CGFloat { viewRect.width / max(pixelSize.width, 1) }

    func viewPoint(_ pixel: CGPoint) -> CGPoint {
        CGPoint(
            x: viewRect.minX + pixel.x * viewRect.width / max(pixelSize.width, 1),
            y: viewRect.maxY - pixel.y * viewRect.height / max(pixelSize.height, 1)
        )
    }

    func viewBounds(for pixels: CGRect) -> CGRect {
        let topLeft = viewPoint(CGPoint(x: pixels.minX, y: pixels.minY))
        let bottomRight = viewPoint(CGPoint(x: pixels.maxX, y: pixels.maxY))
        return CGRect(x: topLeft.x, y: bottomRight.y, width: bottomRight.x - topLeft.x, height: topLeft.y - bottomRight.y)
    }

    func pixelPoint(_ view: CGPoint) -> CGPoint {
        CGPoint(
            x: (view.x - viewRect.minX) * pixelSize.width / max(viewRect.width, 1),
            y: (viewRect.maxY - view.y) * pixelSize.height / max(viewRect.height, 1)
        )
    }
}
