import CoreGraphics
import XCTest
@testable import SmoothScreenshotKit

final class KitTests: XCTestCase {
    func testFlipYIsReversible() {
        let rect = CGRect(x: 10, y: 20, width: 30, height: 40)
        let flipped = ScreenMath.flipY(rect, primaryHeight: 1000)
        XCTAssertEqual(flipped, CGRect(x: 10, y: 940, width: 30, height: 40))
        XCTAssertEqual(ScreenMath.flipY(flipped, primaryHeight: 1000), rect)
    }

    func testCropUsesTopLeftPixels() {
        let screen = CGRect(x: 0, y: 0, width: 200, height: 100)
        let selection = CGRect(x: 10, y: 30, width: 40, height: 20)
        let crop = ScreenMath.cropPixels(selection: selection, screen: screen, pixelWidth: 400, pixelHeight: 200)
        XCTAssertEqual(crop, CGRect(x: 20, y: 100, width: 80, height: 40))
    }

    func testSubpixelDragKeepsCropSizeAndNativeScale() throws {
        for screen in [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: -1920, y: 80, width: 1920, height: 1080)] {
            for scale in [1, 2] {
                let width = Int(screen.width) * scale
                let height = Int(screen.height) * scale
                let start = CGRect(x: screen.minX + 382.13, y: screen.minY + 168.27, width: 826.2, height: 715.3)
                let first = try XCTUnwrap(ScreenMath.cropPixels(selection: start, screen: screen, pixelWidth: width, pixelHeight: height))
                for step in 0..<80 {
                    let dragged = start.offsetBy(dx: CGFloat(step) * 0.13, dy: CGFloat(step) * 0.17)
                    let aligned = try XCTUnwrap(ScreenMath.pixelAlignedSelection(dragged, screen: screen, pixelWidth: width, pixelHeight: height))
                    let crop = try XCTUnwrap(ScreenMath.cropPixels(selection: aligned, screen: screen, pixelWidth: width, pixelHeight: height))
                    XCTAssertEqual(crop.size, first.size, "Crop size changed while translating at \(scale)x")
                    XCTAssertEqual(aligned.width * CGFloat(scale), crop.width, accuracy: 0.000001)
                    XCTAssertEqual(aligned.height * CGFloat(scale), crop.height, accuracy: 0.000001)
                    XCTAssertTrue(screen.contains(aligned))
                }
            }
        }
    }

    func testAlignedSelectionMatchesCropOnScaledOffsetScreen() throws {
        let screen = CGRect(x: -1536, y: -200, width: 1536, height: 960)
        for selection in [screen, CGRect(x: -1500.1, y: -100.3, width: 826.2, height: 715.3), CGRect(x: -40, y: -230, width: 100, height: 100)] {
            let crop = try XCTUnwrap(ScreenMath.cropPixels(selection: selection, screen: screen, pixelWidth: 2560, pixelHeight: 1600))
            let aligned = try XCTUnwrap(ScreenMath.pixelAlignedSelection(selection, screen: screen, pixelWidth: 2560, pixelHeight: 1600))
            XCTAssertEqual(ScreenMath.cropPixels(selection: aligned, screen: screen, pixelWidth: 2560, pixelHeight: 1600), crop)
            XCTAssertTrue(screen.contains(aligned))
        }
    }

    func testBufferKeepsTopRow() throws {
        let image = try makeImage(width: 2, height: 2) { _, y in
            y == 0 ? (255, 0, 0) : (0, 0, 255)
        }
        let read = try XCTUnwrap(RGBAImage.from(image))
        XCTAssertEqual(read.rgb(x: 0, y: 0)?.0, 255)
        XCTAssertEqual(read.rgb(x: 0, y: 1)?.2, 255)
    }

    func testRotateClockwiseMovesCorners() throws {
        let image = try makeImage(width: 2, height: 2) { x, y in
            if y == 0 { return x == 0 ? (255, 0, 0) : (0, 0, 255) }
            return x == 0 ? (0, 255, 0) : (255, 255, 255)
        }
        let turned = try XCTUnwrap(ImageTransform.render(image, quarters: 1, flipH: false, flipV: false, grayscale: false, invert: false))
        let read = try XCTUnwrap(RGBAImage.from(turned))
        XCTAssertEqual(turned.width, 2)
        XCTAssertEqual(turned.height, 2)
        XCTAssertEqual(read.rgb(x: 0, y: 0)?.1, 255)
        XCTAssertEqual(read.rgb(x: 1, y: 0)?.0, 255)
        XCTAssertEqual(read.rgb(x: 0, y: 1)?.0, 255)
        XCTAssertEqual(read.rgb(x: 1, y: 1)?.2, 255)
    }

    func testMosaicFillsBlockFromCorner() throws {
        let image = try makeImage(width: 20, height: 20) { x, y in
            x == 0 && y == 0 ? (0, 0, 0) : (255, 255, 255)
        }
        let mosaic = try XCTUnwrap(ImageEffects.mosaic(image, rect: CGRect(x: 0, y: 0, width: 20, height: 20), ellipse: false, block: 10))
        let read = try XCTUnwrap(RGBAImage.from(mosaic))
        XCTAssertEqual(read.rgb(x: 5, y: 5)?.0, 0)
        XCTAssertEqual(read.rgb(x: 15, y: 15)?.0, 255)
    }

    func testAppendAddsOnlyNewRows() throws {
        let base = try makeImage(width: 30, height: 100) { _, y in color(y) }
        let next = try makeImage(width: 30, height: 100) { _, y in color(y + 50) }
        let stitched = try XCTUnwrap(ImageStitcher.append(base, next))
        XCTAssertEqual(stitched.addedRows, 50)
        XCTAssertEqual(stitched.image.height, 150)
        let read = try XCTUnwrap(RGBAImage.from(stitched.image))
        XCTAssertEqual(read.rgb(x: 0, y: 0)?.0, 0)
        XCTAssertEqual(read.rgb(x: 0, y: 100)?.0, 100)
        XCTAssertEqual(read.rgb(x: 0, y: 149)?.0, 149)
    }

    func testIdenticalFrameAddsNothing() throws {
        let image = try makeImage(width: 20, height: 40) { _, y in color(y) }
        let stitched = try XCTUnwrap(ImageStitcher.append(image, image))
        XCTAssertEqual(stitched.addedRows, 0)
        XCTAssertEqual(stitched.image.height, 40)
    }

    private func color(_ index: Int) -> (UInt8, UInt8, UInt8) {
        (UInt8(index), 20, 80)
    }

    private func makeImage(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let color = fill(x, y)
                let index = (y * width + x) * 4
                pixels[index] = color.0
                pixels[index + 1] = color.1
                pixels[index + 2] = color.2
                pixels[index + 3] = 255
            }
        }
        let data = Data(pixels) as CFData
        let provider = try XCTUnwrap(CGDataProvider(data: data))
        return try XCTUnwrap(CGImage(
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
        ))
    }
}
