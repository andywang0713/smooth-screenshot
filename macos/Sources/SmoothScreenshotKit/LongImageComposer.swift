import CoreGraphics

/// Owns the accumulated long image and stitches one viewport at a time.
///
/// Unlike `ImageStitcher.append`, which materialises the whole accumulated
/// image for every step, this composer keeps the pixels in a growable buffer
/// and only writes the newly added rows. The final `CGImage` is produced once
/// in `makeImage()`.
public final class LongImageComposer {
    public let width: Int
    public private(set) var screens: Int
    public private(set) var bands: StaticBands

    private var buffer: LongImageBuffer
    private var previous: RGBAImage

    public init?(first: CGImage) {
        guard let rgba = RGBAImage.from(first) else { return nil }
        self.width = rgba.width
        self.buffer = LongImageBuffer(width: rgba.width, height: rgba.height, pixels: rgba.pixels)
        self.previous = rgba
        self.screens = 1
        self.bands = .none
    }

    public var pixelHeight: Int { buffer.height }

    /// Register `next` against the previous viewport and, when a forward
    /// overlap is found, append its new rows. The previous viewport only moves
    /// forward on success, so a rejected frame can be retried by the caller.
    public func append(_ next: CGImage, expectedShift: Int? = nil) -> StitchOutcome {
        guard let nextRGBA = RGBAImage.from(next) else { return .noMatch(.conversionFailed) }
        guard nextRGBA.width == previous.width, nextRGBA.height == previous.height else {
            return .noMatch(.sizeMismatch)
        }
        let outcome = ImageStitcher.match(
            old: previous,
            new: nextRGBA,
            expectedShift: expectedShift,
            bands: bands
        )
        guard case .appended(let step) = outcome else { return outcome }
        guard compose(step: step, next: nextRGBA) else { return .noMatch(.ambiguous) }
        previous = nextRGBA
        bands = step.bands
        screens += 1
        return outcome
    }

    public func makeImage() -> CGImage? {
        buffer.cgImage()
    }

    /// Sample the stitched rows directly into a small preview. This avoids
    /// allocating a full-resolution image on every scroll update.
    public func makePreview(maxWidth: Int, maxHeight: Int) -> CGImage? {
        guard maxWidth > 0, maxHeight > 0 else { return nil }
        let scale = min(1, Double(maxWidth) / Double(width), Double(maxHeight) / Double(buffer.height))
        let previewWidth = max(1, Int((Double(width) * scale).rounded()))
        let previewHeight = max(1, Int((Double(buffer.height) * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: previewWidth * previewHeight * 4)
        let columns = (0..<previewWidth).map { (2 * $0 + 1) * width / (2 * previewWidth) * 4 }
        var destination = 0
        for row in 0..<previewHeight {
            let rowOffset = (2 * row + 1) * buffer.height / (2 * previewHeight) * buffer.rowBytes
            for columnOffset in columns {
                let source = rowOffset + columnOffset
                pixels[destination] = buffer.pixels[source]
                pixels[destination + 1] = buffer.pixels[source + 1]
                pixels[destination + 2] = buffer.pixels[source + 2]
                pixels[destination + 3] = buffer.pixels[source + 3]
                destination += 4
            }
        }
        return RGBAImage(width: previewWidth, height: previewHeight, pixels: pixels).cgImage()
    }

    private func compose(step: StitchStep, next: RGBAImage) -> Bool {
        let old = previous
        let baseHeight = buffer.height
        let retained = baseHeight - old.height + step.seam
        let nextStart = step.seam - step.shift
        let outHeight = baseHeight + step.shift
        guard retained >= 0, retained <= baseHeight,
              nextStart >= 0, nextStart <= next.height,
              outHeight >= retained,
              outHeight - retained == next.height - nextStart else { return false }

        let width = buffer.width
        let start = nextStart * width * 4
        let end = next.height * width * 4
        var tail = Array(next.pixels[start..<end])
        if step.bands.left > 0 || step.bands.right < width {
            applySideFill(&tail, oldHeight: old.height, start: retained, outputHeight: outHeight, bands: step.bands)
        }
        buffer.truncate(to: retained)
        buffer.append(rows: tail)
        return buffer.height == outHeight
    }

    /// Keep fixed side lanes from repeating at every seam. The first viewport
    /// keeps its sidebar; rows below the first viewport use that lane's
    /// dominant background colour (the same visual rule as the legacy stitcher).
    private func applySideFill(
        _ tail: inout [UInt8],
        oldHeight: Int,
        start: Int,
        outputHeight: Int,
        bands: StaticBands
    ) {
        let width = buffer.width
        let firstHeight = min(oldHeight, buffer.height)
        guard firstHeight > 0 else { return }
        for x in 0..<width where x < bands.left || x >= bands.right {
            var bins: [Int: (count: Int, offset: Int)] = [:]
            for y in stride(from: 0, to: firstHeight, by: max(1, firstHeight / 128)) {
                let i = (y * width + x) * 4
                let key = (Int(buffer.pixels[i]) / 8 << 10)
                    | (Int(buffer.pixels[i + 1]) / 8 << 5)
                    | (Int(buffer.pixels[i + 2]) / 8)
                bins[key] = ((bins[key]?.count ?? 0) + 1, i)
            }
            let background = bins.values.max { $0.count < $1.count }?.offset ?? x * 4
            for y in start..<outputHeight {
                let src = y < firstHeight ? (y * width + x) * 4 : background
                let dst = ((y - start) * width + x) * 4
                for channel in 0..<4 { tail[dst + channel] = buffer.pixels[src + channel] }
            }
        }
    }
}
