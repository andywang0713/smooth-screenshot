import CoreGraphics

/// Incremental pixel store for a long screenshot.
///
/// The old stitcher rebuilt a full `RGBAImage` from the accumulated `CGImage`
/// on every step, which is O(height) per append and O(height²) overall. This
/// buffer appends only the new rows (and truncates the replaced tail), so the
/// cost stays proportional to the rows actually added.
struct LongImageBuffer {
    let width: Int
    private(set) var height: Int
    private(set) var pixels: [UInt8]

    init(width: Int, height: Int = 0, pixels: [UInt8] = []) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init?(image: CGImage) {
        guard let rgba = RGBAImage.from(image) else { return nil }
        self.width = rgba.width
        self.height = rgba.height
        self.pixels = rgba.pixels
    }

    var rowBytes: Int { width * 4 }

    func cgImage() -> CGImage? {
        RGBAImage(width: width, height: height, pixels: pixels).cgImage()
    }

    mutating func truncate(to rows: Int) {
        let clamped = min(max(rows, 0), height)
        guard clamped < height else { return }
        pixels.removeSubrange(clamped * rowBytes..<pixels.count)
        height = clamped
    }

    mutating func append(rows: [UInt8]) {
        guard !rows.isEmpty else { return }
        precondition(rows.count % rowBytes == 0, "rows must contain whole pixel rows")
        pixels.append(contentsOf: rows)
        height += rows.count / rowBytes
    }
}
