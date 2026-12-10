import AppKit
import CoreGraphics
import SmoothScreenshotKit

/// Captures just the selected viewport and provides a cheap visual signature
/// for settle detection. The full-display screenshot is cropped exactly like
/// the normal snip path, so pixel coordinates match the editor and stitcher.
@MainActor
final class ViewportSampler: ScrollCaptureSource {
    private let screen: NSScreen
    private let frame: CGRect
    private var captureFull: (@MainActor () async throws -> CGImage)?

    init(screen: NSScreen, frame: CGRect) {
        self.screen = screen
        self.frame = frame
    }

    func prepare() async throws {
        captureFull = try await ScreenGrabber.scrollingSource(screen: screen)
    }

    func capture() async throws -> CGImage {
        guard let captureFull else { throw GrabError.empty }
        let full = try await captureFull()
        guard let crop = ScreenGrabber.crop(ScreenShot(screen: screen, image: full), selection: frame) else {
            throw GrabError.empty
        }
        return crop
    }

    func signature(_ image: CGImage) -> UInt64 {
        let side = 32
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for index in 0..<(side * side * 4) {
            hash = (hash ^ UInt64(data[index])) &* 1_099_511_628_211
        }
        return hash
    }
}
