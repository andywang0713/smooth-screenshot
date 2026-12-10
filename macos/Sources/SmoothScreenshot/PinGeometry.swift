import CoreGraphics
import Foundation

/// Pin coordinates stay in AppKit's global point space, including negative origins.
enum PinGeometry {
    static func screenIndex(for source: CGRect?, pointer: CGPoint, screens: [CGRect]) -> Int? {
        guard !screens.isEmpty else { return nil }
        if let source {
            let overlaps = screens.map { screen -> CGFloat in
                let hit = source.intersection(screen)
                return hit.isNull ? 0 : hit.width * hit.height
            }
            if let best = overlaps.indices.max(by: { overlaps[$0] < overlaps[$1] }), overlaps[best] > 0 {
                return best
            }
        }
        if let underPointer = screens.firstIndex(where: { $0.contains(pointer) }) { return underPointer }
        return screens.indices.min { distance(pointer, to: screens[$0]) < distance(pointer, to: screens[$1]) }
    }

    static func pixelsPerPoint(image: CGSize, source: CGRect?, fallback: CGFloat) -> CGFloat {
        if let source, source.width > 0, image.width > 0 { return image.width / source.width }
        return max(1, fallback)
    }

    static func boundedScale(_ proposed: CGFloat, natural: CGSize) -> CGFloat {
        let minimum = min(1, max(0.02, 32 / max(1, max(natural.width, natural.height))))
        return min(8, max(minimum, proposed))
    }

    static func resized(_ frame: CGRect, to size: CGSize, anchor: CGPoint) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return CGRect(origin: frame.origin, size: size) }
        let fraction = CGPoint(x: (anchor.x - frame.minX) / frame.width, y: (anchor.y - frame.minY) / frame.height)
        return CGRect(x: anchor.x - fraction.x * size.width, y: anchor.y - fraction.y * size.height,
                      width: size.width, height: size.height)
    }

    /// Constrain position only. Clipping width and height separately distorts both
    /// the image and the relationship between the stored scale and the window.
    static func positioned(_ frame: CGRect, in screen: CGRect, fullyVisible: Bool) -> CGRect {
        let keepX = fullyVisible ? min(frame.width, screen.width) : min(48, frame.width)
        let keepY = fullyVisible ? min(frame.height, screen.height) : min(48, frame.height)
        return CGRect(x: min(max(frame.minX, screen.minX + keepX - frame.width), screen.maxX - keepX),
                      y: min(max(frame.minY, screen.minY + keepY - frame.height), screen.maxY - keepY),
                      width: frame.width, height: frame.height)
    }

    static func scrollFactor(delta: CGFloat, precise: Bool) -> CGFloat {
        exp(min(0.35, max(-0.35, delta * (precise ? 0.004 : 0.06))))
    }

    private static func distance(_ point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
