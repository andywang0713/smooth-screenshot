import CoreGraphics

/// The frozen preview keeps the capture's original pixels. Only its outside is shaded.
public enum ScreenPreview {
    public static func draw(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .none
        context.setShouldAntialias(false)
        context.draw(image, in: rect)
        context.restoreGState()
    }

    public static func outsideRects(bounds: CGRect, selection: CGRect?) -> [CGRect] {
        guard let selection else { return [bounds] }
        let hole = selection.intersection(bounds)
        guard !hole.isNull, !hole.isEmpty else { return [bounds] }
        return [
            CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: hole.minY - bounds.minY),
            CGRect(x: bounds.minX, y: hole.maxY, width: bounds.width, height: bounds.maxY - hole.maxY),
            CGRect(x: bounds.minX, y: hole.minY, width: hole.minX - bounds.minX, height: hole.height),
            CGRect(x: hole.maxX, y: hole.minY, width: bounds.maxX - hole.maxX, height: hole.height),
        ].filter { $0.width > 0 && $0.height > 0 }
    }

    public static func shadeOutside(bounds: CGRect, selection: CGRect?, context: CGContext) {
        context.saveGState()
        context.setShouldAntialias(false)
        context.setBlendMode(.normal)
        context.setFillColor(CGColor(gray: 0, alpha: 0.42))
        context.fill(outsideRects(bounds: bounds, selection: selection))
        context.restoreGState()
    }
}
