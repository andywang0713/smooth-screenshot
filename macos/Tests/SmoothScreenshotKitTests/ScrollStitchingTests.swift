import CoreGraphics
import XCTest
@testable import SmoothScreenshotKit

final class ScrollStitchingTests: XCTestCase {
    func testBlankAndRepeatedViewportsNeverGrow() throws {
        let blank = try viewport(offset: 0, blank: true)
        XCTAssertEqual(ImageStitcher.append(blank, blank)?.addedRows, 0)
        let first = try viewport(offset: 0)
        let next = try viewport(offset: 25)
        let stitched = try XCTUnwrap(ImageStitcher.append(first, next, previousViewport: first))
        XCTAssertEqual(stitched.addedRows, 25)
        XCTAssertEqual(ImageStitcher.append(stitched.image, next, previousViewport: next)?.addedRows, 0)
    }

    func testContinuousScrollKeepsEveryRowAndOnlyOneHeaderAndFooter() throws {
        var previous = try viewport(offset: 0)
        var image = previous
        var offset = 0
        for step in [1, 2, 13, 42, 5] {
            offset += step
            let next = try viewport(offset: offset)
            let result = try XCTUnwrap(ImageStitcher.append(image, next, previousViewport: previous))
            XCTAssertEqual(result.addedRows, step)
            image = result.image
            previous = next
        }
        XCTAssertEqual(image.height, 120 + offset)
        let actual = try XCTUnwrap(RGBAImage.from(image))
        let expected = try XCTUnwrap(RGBAImage.from(viewport(offset: 0, height: 120 + offset)))
        XCTAssertEqual(actual.pixels, expected.pixels)
    }

    func testScrollBackAndReturnDoNotDuplicateContent() throws {
        let first = try viewport(offset: 0)
        let last = try viewport(offset: 40)
        let stitched = try XCTUnwrap(ImageStitcher.append(first, last))
        let backwards = try viewport(offset: 20)
        XCTAssertEqual(ImageStitcher.append(stitched.image, backwards, previousViewport: last)?.addedRows, 0)
        XCTAssertEqual(ImageStitcher.append(stitched.image, last, previousViewport: last)?.addedRows, 0)
        let further = try viewport(offset: 60)
        let result = try XCTUnwrap(ImageStitcher.append(stitched.image, further, previousViewport: last))
        XCTAssertEqual(result.addedRows, 20)
        XCTAssertEqual(result.image.height, 180)
    }

    private func viewport(offset: Int, height: Int = 120, blank: Bool = false) throws -> CGImage {
        let width = 80
        var image = RGBAImage(width: width, height: height, pixels: [UInt8](repeating: 255, count: width * height * 4))
        for y in 0..<height { for x in 0..<width {
            if blank { continue }
            if y < 12 { image.set(x: x, y: y, r: 20, g: 30, b: 40, a: 255) }
            else if y >= height - 10 { image.set(x: x, y: y, r: 90, g: 80, b: 70, a: 255) }
            else {
                let row = y - 12 + offset
                image.set(x: x, y: y, r: UInt8((row * 37 + x * 17 + row / 7 * 11) % 256),
                          g: UInt8((row * 73 + x * 29) % 256), b: UInt8((row * 13 + x * 47 + x * row % 37) % 256), a: 255)
            }
        } }
        return try XCTUnwrap(image.cgImage())
    }
}
