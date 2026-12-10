import CoreGraphics
import CoreImage
import Foundation

public enum ImageEffects {
    public static func mosaic(_ image: CGImage, rect: CGRect, ellipse: Bool, block: Int) -> CGImage? {
        guard var buffer = RGBAImage.from(image) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: buffer.width, height: buffer.height)
        let region = rect.integral.intersection(bounds)
        guard region.width >= 2, region.height >= 2 else { return image }
        let step = max(4, block)
        var y = Int(region.minY)
        while y < Int(region.maxY) {
            let yEnd = min(y + step, Int(region.maxY))
            var x = Int(region.minX)
            while x < Int(region.maxX) {
                let xEnd = min(x + step, Int(region.maxX))
                guard let color = buffer.rgb(x: min(x, buffer.width - 1), y: min(y, buffer.height - 1)) else {
                    x += step
                    continue
                }
                for yy in y..<yEnd {
                    for xx in x..<xEnd where !ellipse || Self.inEllipse(xx, yy, rect: region) {
                        buffer.set(x: xx, y: yy, r: color.0, g: color.1, b: color.2, a: 255)
                    }
                }
                x += step
            }
            y += step
        }
        return buffer.cgImage()
    }

    public static func blur(_ image: CGImage, rect: CGRect, ellipse: Bool, radius: Double) -> CGImage? {
        guard var buffer = RGBAImage.from(image) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: buffer.width, height: buffer.height)
        let region = rect.integral.intersection(bounds)
        guard region.width >= 2, region.height >= 2 else { return image }
        let ciRect = CGRect(
            x: region.minX,
            y: CGFloat(buffer.height) - region.maxY,
            width: region.width,
            height: region.height
        )
        let source = CIImage(cgImage: image)
        guard let filtered = CIFilter(
            name: "CIGaussianBlur",
            parameters: [kCIInputImageKey: source.clampedToExtent(), kCIInputRadiusKey: radius]
        )?.outputImage?.cropped(to: ciRect) else { return image }
        let context = CIContext(options: nil)
        guard let blurred = context.createCGImage(filtered, from: ciRect),
              let blurredBuffer = RGBAImage.from(blurred),
              blurredBuffer.width == Int(region.width),
              blurredBuffer.height == Int(region.height)
        else { return image }
        let original = buffer
        for y in 0..<blurredBuffer.height {
            for x in 0..<blurredBuffer.width {
                let ix = Int(region.minX) + x
                let iy = Int(region.minY) + y
                if ellipse && !Self.inEllipse(ix, iy, rect: region) { continue }
                guard let color = blurredBuffer.rgb(x: x, y: y), let dst = original.offset(ix, iy) else { continue }
                buffer.pixels[dst] = color.0
                buffer.pixels[dst + 1] = color.1
                buffer.pixels[dst + 2] = color.2
                buffer.pixels[dst + 3] = 255
            }
        }
        return buffer.cgImage()
    }

    static func inEllipse(_ x: Int, _ y: Int, rect: CGRect) -> Bool {
        let rx = max(rect.width / 2, 0.5)
        let ry = max(rect.height / 2, 0.5)
        let dx = (CGFloat(x) + 0.5 - rect.midX) / rx
        let dy = (CGFloat(y) + 0.5 - rect.midY) / ry
        return dx * dx + dy * dy <= 1
    }

    public static func erase(_ image: CGImage, points: [CGPoint], radius: CGFloat) -> CGImage? {
        guard var buffer = RGBAImage.from(image), radius > 0 else { return image }
        let r = Int(ceil(radius))
        for point in points {
            let cx = Int(point.x)
            let cy = Int(point.y)
            for y in (cy - r)...(cy + r) {
                for x in (cx - r)...(cx + r) {
                    let dx = x - cx
                    let dy = y - cy
                    guard dx * dx + dy * dy <= r * r else { continue }
                    buffer.set(x: x, y: y, r: 0, g: 0, b: 0, a: 0)
                }
            }
        }
        return buffer.cgImage()
    }
}
