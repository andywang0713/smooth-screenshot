import CoreGraphics

public enum ImageTransform {
    public static func render(
        _ image: CGImage,
        quarters: Int,
        flipH: Bool,
        flipV: Bool,
        grayscale: Bool,
        invert: Bool
    ) -> CGImage? {
        guard var buffer = RGBAImage.from(image) else { return nil }
        let turns = ((quarters % 4) + 4) % 4
        if turns != 0 {
            buffer = buffer.rotatedClockwise(turns)
        }
        if flipH {
            buffer = buffer.flippedHorizontally()
        }
        if flipV {
            buffer = buffer.flippedVertically()
        }
        if grayscale {
            buffer.applyGrayscale()
        }
        if invert {
            buffer.applyInvert()
        }
        return buffer.cgImage()
    }
}

extension RGBAImage {
    func rotatedClockwise(_ quarters: Int) -> RGBAImage {
        var current = self
        for _ in 0..<quarters {
            current = current.rotate90Clockwise()
        }
        return current
    }

    func rotate90Clockwise() -> RGBAImage {
        let newWidth = height
        let newHeight = width
        var output = [UInt8](repeating: 0, count: newWidth * newHeight * 4)
        for y in 0..<height {
            for x in 0..<width {
                let nx = height - 1 - y
                let ny = x
                let src = (y * width + x) * 4
                let dst = (ny * newWidth + nx) * 4
                output[dst] = pixels[src]
                output[dst + 1] = pixels[src + 1]
                output[dst + 2] = pixels[src + 2]
                output[dst + 3] = pixels[src + 3]
            }
        }
        return RGBAImage(width: newWidth, height: newHeight, pixels: output)
    }

    func flippedHorizontally() -> RGBAImage {
        var output = [UInt8](repeating: 0, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                let nx = width - 1 - x
                let src = (y * width + x) * 4
                let dst = (y * width + nx) * 4
                output[dst] = pixels[src]
                output[dst + 1] = pixels[src + 1]
                output[dst + 2] = pixels[src + 2]
                output[dst + 3] = pixels[src + 3]
            }
        }
        return RGBAImage(width: width, height: height, pixels: output)
    }

    func flippedVertically() -> RGBAImage {
        var output = [UInt8](repeating: 0, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                let ny = height - 1 - y
                let src = (y * width + x) * 4
                let dst = (ny * width + x) * 4
                output[dst] = pixels[src]
                output[dst + 1] = pixels[src + 1]
                output[dst + 2] = pixels[src + 2]
                output[dst + 3] = pixels[src + 3]
            }
        }
        return RGBAImage(width: width, height: height, pixels: output)
    }

    mutating func applyGrayscale() {
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let y = min(255, (Int(pixels[i]) * 77 + Int(pixels[i + 1]) * 150 + Int(pixels[i + 2]) * 29) >> 8)
            let value = UInt8(y)
            pixels[i] = value
            pixels[i + 1] = value
            pixels[i + 2] = value
        }
    }

    mutating func applyInvert() {
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 0 {
            pixels[i] = 255 - pixels[i]
            pixels[i + 1] = 255 - pixels[i + 1]
            pixels[i + 2] = 255 - pixels[i + 2]
        }
    }
}
