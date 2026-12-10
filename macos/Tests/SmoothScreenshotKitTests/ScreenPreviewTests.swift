import CoreGraphics
import XCTest
@testable import SmoothScreenshotKit

final class ScreenPreviewTests: XCTestCase {
    func testOutsideMaskNeverIntersectsSelectedArea() {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        for selection in [CGRect(x: 531, y: 0, width: 631, height: 353), CGRect(x: 12, y: 135, width: 1400, height: 600), bounds] {
            let regions = ScreenPreview.outsideRects(bounds: bounds, selection: selection)
            for region in regions { XCTAssertFalse(region.intersects(selection)); XCTAssertTrue(bounds.contains(region)) }
            let area = regions.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, bounds.width * bounds.height - selection.width * selection.height, accuracy: 0.001)
        }
    }
    func testSelectedPixelsAreNotShadedOrBlurred() throws {
        let image = try pattern()
        let full = CGRect(x: 0, y: 0, width: 16, height: 16)
        let selection = CGRect(x: 3, y: 4, width: 9, height: 7)
        let raw = try render(image, rect: full)
        let masked = try render(image, rect: full, selection: selection)
        var darkenedOutside = 0
        for y in 0..<16 {
            for x in 0..<16 {
                let i = (y * 16 + x) * 4
                if selection.contains(CGPoint(x: CGFloat(x) + 0.5, y: 16 - CGFloat(y) - 0.5)) {
                    XCTAssertEqual(Array(raw.pixels[i..<i + 4]), Array(masked.pixels[i..<i + 4]), "Selected pixel changed at \(x),\(y)")
                } else if raw.pixels[i] != masked.pixels[i] { darkenedOutside += 1 }
            }
        }
        XCTAssertGreaterThan(darkenedOutside, 0)
    }
    func testRetinaDrawKeepsOnePixelDetails() throws {
        let image = try pattern()
        let normal = try render(image, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
        let retina = try render(image, rect: CGRect(x: 0, y: 0, width: 8, height: 8), scale: 2)
        XCTAssertEqual(normal.pixels, retina.pixels)
        XCTAssertTrue(retina.pixels.enumerated().filter { $0.offset % 4 == 0 }.allSatisfy { $0.element == 0 || $0.element == 255 })
    }
    func testFullScreenSelectionHasNoShading() {
        let full = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertTrue(ScreenPreview.outsideRects(bounds: full, selection: full).isEmpty)
    }

    func testMovingCropPreservesEveryOriginalPixel() throws {
        let image = try pattern()
        let original = try render(image, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
        for scale: CGFloat in [1, 2] {
            let screen = CGRect(x: 0, y: 0, width: 16 / scale, height: 16 / scale)
            for step in 0..<20 {
                let selection = CGRect(x: (2.13 + CGFloat(step) * 0.13) / scale, y: (2.27 + CGFloat(step) * 0.17) / scale,
                                       width: 6.2 / scale, height: 5.3 / scale)
                let cropRect = try XCTUnwrap(ScreenMath.cropPixels(selection: selection, screen: screen, pixelWidth: 16, pixelHeight: 16))
                let aligned = try XCTUnwrap(ScreenMath.pixelAlignedSelection(selection, screen: screen, pixelWidth: 16, pixelHeight: 16))
                let crop = try XCTUnwrap(image.cropping(to: cropRect))
                let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.scaleBy(x: scale, y: scale)
                ScreenPreview.draw(image, in: screen, context: context)
                ScreenPreview.draw(crop, in: aligned, context: context)
                let result = try XCTUnwrap(RGBAImage.from(try XCTUnwrap(context.makeImage())))
                XCTAssertEqual(result.pixels, original.pixels, "Moving the crop resampled pixels at \(scale)x, step \(step)")
            }
        }
    }
    private func pattern() throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: 16 * 16 * 4)
        for y in 0..<16 { for x in 0..<16 {
            let i = (y * 16 + x) * 4
            pixels[i] = (x + y).isMultiple(of: 2) ? 255 : 0
            pixels[i + 1] = UInt8(y * 12); pixels[i + 2] = UInt8(x * 12)
        } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
    private func render(_ image: CGImage, rect: CGRect, scale: CGFloat = 1, selection: CGRect? = nil) throws -> RGBAImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        ScreenPreview.draw(image, in: rect, context: context)
        if let selection { ScreenPreview.shadeOutside(bounds: rect, selection: selection, context: context) }
        return try XCTUnwrap(RGBAImage.from(try XCTUnwrap(context.makeImage())))
    }
}
