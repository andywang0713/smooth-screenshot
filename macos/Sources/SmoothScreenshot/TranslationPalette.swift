import CoreGraphics

struct TranslationColors: Sendable {
    let background: CGColor
    let ink: CGColor
}

enum TranslationPalette {
    private struct Bin {
        var count = 0
        var red = 0
        var green = 0
        var blue = 0

        mutating func add(_ r: Int, _ g: Int, _ b: Int) {
            count += 1
            red += r
            green += g
            blue += b
        }

        var color: (r: Int, g: Int, b: Int) { (red / count, green / count, blue / count) }

        var cgColor: CGColor {
            let color = color
            return CGColor(red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
        }
    }

    static func sample(_ paragraphs: [TranslationParagraph], image: CGImage) -> [[TranslationColors]] {
        let ratio = min(1, 2400 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * ratio))
        let height = max(1, Int(CGFloat(image.height) * ratio))
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = context?.data?.assumingMemoryBound(to: UInt8.self)
        let fallback = TranslationColors(background: CGColor(gray: 1, alpha: 1), ink: CGColor(gray: 0, alpha: 1))
        return withExtendedLifetime(context) {
            paragraphs.map { paragraph in
                if paragraph.isLiteral { return [] }
                return paragraph.lines.map { line in
                    guard let pixels else { return fallback }
                    let rect = line.contentRect ?? line.rect
                    let left = min(width - 1, max(0, Int(rect.minX * ratio)))
                    let right = min(width, max(left + 1, Int(ceil(rect.maxX * ratio))))
                    let top = min(height - 1, max(0, Int(rect.minY * ratio)))
                    let bottom = min(height, max(top + 1, Int(ceil(rect.maxY * ratio))))
                    var bins: [Int: Bin] = [:]
                    let step = max(1, Int(sqrt(Double((right - left) * (bottom - top)) / 16_000)))
                    for y in stride(from: top, to: bottom, by: step) {
                        for x in stride(from: left, to: right, by: step) {
                            let i = (y * width + x) * 4
                            guard pixels[i + 3] >= 240 else { continue }
                            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                            let key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)
                            bins[key, default: Bin()].add(r, g, b)
                        }
                    }
                    guard let background = bins.values.max(by: { $0.count < $1.count }) else { return fallback }
                    let base = background.color
                    func contrast(_ bin: Bin) -> Int {
                        let (r, g, b) = bin.color
                        let dr = r - base.r, dg = g - base.g, db = b - base.b
                        return dr * dr + dg * dg + db * db
                    }
                    let feature = bins.values.filter { $0.count >= max(2, background.count / 250) && contrast($0) >= 1_600 }
                        .max { lhs, rhs in
                            let a = contrast(lhs), b = contrast(rhs)
                            return a == b ? lhs.count < rhs.count : a < b
                        }
                    let light = base.r * 2126 + base.g * 7152 + base.b * 722 > 1_275_000
                    return TranslationColors(background: background.cgColor,
                                             ink: feature?.cgColor ?? CGColor(gray: light ? 0 : 1, alpha: 1))
                }
            }
        }
    }
}
