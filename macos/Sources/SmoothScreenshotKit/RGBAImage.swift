import CoreGraphics
import Foundation

struct RGBAImage {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    static func from(_ image: CGImage) -> RGBAImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        return RGBAImage(width: width, height: height, pixels: pixels)
    }

    func cgImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    func offset(_ x: Int, _ y: Int) -> Int? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return (y * width + x) * 4
    }

    func rgb(x: Int, y: Int) -> (UInt8, UInt8, UInt8)? {
        guard let i = offset(x, y) else { return nil }
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }

    mutating func set(x: Int, y: Int, r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        guard let i = offset(x, y) else { return }
        pixels[i] = r
        pixels[i + 1] = g
        pixels[i + 2] = b
        pixels[i + 3] = a
    }

    mutating func fill(x0: Int, y0: Int, x1: Int, y1: Int, r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        guard x0 < x1, y0 < y1 else { return }
        for y in y0..<y1 {
            for x in x0..<x1 {
                set(x: x, y: y, r: r, g: g, b: b, a: a)
            }
        }
    }

    func containsEllipse(_ x: Int, _ y: Int, rect: CGRect) -> Bool {
        let cx = rect.midX
        let cy = rect.midY
        let rx = max(rect.width / 2, 0.5)
        let ry = max(rect.height / 2, 0.5)
        let dx = (CGFloat(x) + 0.5 - cx) / rx
        let dy = (CGFloat(y) + 0.5 - cy) / ry
        return dx * dx + dy * dy <= 1
    }
}
