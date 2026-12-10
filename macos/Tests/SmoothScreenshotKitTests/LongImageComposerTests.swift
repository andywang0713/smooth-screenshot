import CoreGraphics
import XCTest
@testable import SmoothScreenshotKit

final class LongImageComposerTests: XCTestCase {
    func testComposerMatchesLegacyStitcherAndPreservesEveryRow() throws {
        var legacy = try ScrollPage.viewport(offset: 0)
        var previous = legacy
        var offset = 0
        let composer = try XCTUnwrap(LongImageComposer(first: legacy))
        for step in [1, 2, 13, 42, 5] {
            offset += step
            let next = try ScrollPage.viewport(offset: offset)
            let expected = try XCTUnwrap(ImageStitcher.append(legacy, next, previousViewport: previous))
            let outcome = composer.append(next)
            guard case .appended(let stitched) = outcome else {
                return XCTFail("Expected append for step \(step), got \(outcome)")
            }
            XCTAssertEqual(stitched.shift, step)
            XCTAssertEqual(stitched.shift, expected.addedRows)
            XCTAssertEqual(composer.pixelHeight, expected.image.height)
            try XCTAssertSamePixels(composer.makeImage(), expected.image)
            legacy = expected.image
            previous = next
        }
        XCTAssertEqual(composer.screens, 6)
    }

    func testComposerWithExpectedShiftMatchesLegacy() throws {
        var legacy = try ScrollPage.viewport(offset: 0)
        var previous = legacy
        var offset = 0
        let composer = try XCTUnwrap(LongImageComposer(first: legacy))
        for step in [37, 60, 25, 44] {
            offset += step
            let next = try ScrollPage.viewport(offset: offset)
            let expected = try XCTUnwrap(ImageStitcher.append(legacy, next, previousViewport: previous))
            let outcome = composer.append(next, expectedShift: step)
            guard case .appended(let stitched) = outcome else {
                return XCTFail("Expected append for step \(step), got \(outcome)")
            }
            XCTAssertEqual(stitched.shift, step)
            XCTAssertEqual(composer.pixelHeight, expected.image.height)
            try XCTAssertSamePixels(composer.makeImage(), expected.image)
            legacy = expected.image
            previous = next
        }
    }

    func testUnchangedAndBackwardsFramesDoNotGrow() throws {
        let first = try ScrollPage.viewport(offset: 40)
        let composer = try XCTUnwrap(LongImageComposer(first: first))
        XCTAssertEqual(composer.append(first), .unchanged)
        XCTAssertEqual(composer.pixelHeight, 120)

        let backwards = try ScrollPage.viewport(offset: 20)
        guard case .noMatch(let reason) = composer.append(backwards) else {
            return XCTFail("A backwards frame must not append")
        }
        XCTAssertTrue(reason == .notForward || reason == .ambiguous, "unexpected reason \(reason)")
        XCTAssertEqual(composer.pixelHeight, 120)
        XCTAssertEqual(composer.screens, 1)
    }

    func testTooFastJumpIsReportedAsNoMatch() throws {
        let first = try ScrollPage.viewport(offset: 0)
        let next = try ScrollPage.viewport(offset: 100)
        let outcome = ImageStitcher.match(previous: first, next: next, expectedShift: 25)
        guard case .noMatch(let reason) = outcome else {
            return XCTFail("A jump larger than the viewport must not register: \(outcome)")
        }
        XCTAssertTrue(reason == .tooFast || reason == .ambiguous, "unexpected reason \(reason)")

        let composer = try XCTUnwrap(LongImageComposer(first: first))
        guard case .noMatch = composer.append(next, expectedShift: 25) else {
            return XCTFail("Composer must keep the previous viewport on a too-fast jump")
        }
        XCTAssertEqual(composer.pixelHeight, 120)
        XCTAssertEqual(composer.screens, 1)
    }

    func testExpectedShiftFallsBackWhenPriorIsWrong() throws {
        let first = try ScrollPage.viewport(offset: 0)
        let next = try ScrollPage.viewport(offset: 25)
        let outcome = ImageStitcher.match(previous: first, next: next, expectedShift: 60)
        guard case .appended(let step) = outcome else {
            return XCTFail("A wrong prior must fall back to the full search: \(outcome)")
        }
        XCTAssertEqual(step.shift, 25)
    }

    func testStaticHeaderFooterAndSidebarBandsAreDetected() throws {
        let first = try ScrollPage.viewport(offset: 0, width: 120, height: 160, sidebar: 20)
        let next = try ScrollPage.viewport(offset: 40, width: 120, height: 160, sidebar: 20)
        let outcome = ImageStitcher.match(previous: first, next: next, expectedShift: 40)
        guard case .appended(let step) = outcome else {
            return XCTFail("Expected a match: \(outcome)")
        }
        XCTAssertEqual(step.bands.top, 12)
        XCTAssertEqual(step.bands.bottom, 10)
        XCTAssertGreaterThanOrEqual(step.bands.left, 12)
        XCTAssertEqual(step.bands.right, 120)
    }

    func testComposerWithSidebarMatchesLegacy() throws {
        var legacy = try ScrollPage.viewport(offset: 0, width: 120, height: 160, sidebar: 20)
        var previous = legacy
        var offset = 0
        let composer = try XCTUnwrap(LongImageComposer(first: legacy))
        for step in [10, 30, 5, 26] {
            offset += step
            let next = try ScrollPage.viewport(offset: offset, width: 120, height: 160, sidebar: 20)
            let expected = try XCTUnwrap(ImageStitcher.append(legacy, next, previousViewport: previous))
            guard case .appended = composer.append(next) else {
                return XCTFail("Expected append for step \(step)")
            }
            XCTAssertEqual(composer.pixelHeight, expected.image.height)
            try XCTAssertSamePixels(composer.makeImage(), expected.image)
            legacy = expected.image
            previous = next
        }
    }

    func testBufferTruncatesAndAppendsWholeRows() throws {
        let first = try ScrollPage.viewport(offset: 0)
        var buffer = try XCTUnwrap(LongImageBuffer(image: first))
        XCTAssertEqual(buffer.height, 120)
        XCTAssertEqual(buffer.pixels.count, buffer.rowBytes * 120)

        let tenRows = Array(buffer.pixels[0..<buffer.rowBytes * 10])
        buffer.truncate(to: 50)
        XCTAssertEqual(buffer.height, 50)
        XCTAssertEqual(buffer.pixels.count, buffer.rowBytes * 50)

        buffer.append(rows: tenRows)
        XCTAssertEqual(buffer.height, 60)
        XCTAssertEqual(buffer.pixels.count, buffer.rowBytes * 60)
        XCTAssertEqual(Array(buffer.pixels[0..<buffer.rowBytes * 10]), tenRows)
    }

    private func XCTAssertSamePixels(
        _ lhs: CGImage?,
        _ rhs: CGImage,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let actual = try XCTUnwrap(RGBAImage.from(try XCTUnwrap(lhs)), file: file, line: line)
        let expected = try XCTUnwrap(RGBAImage.from(rhs), file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, file: file, line: line)
        XCTAssertEqual(actual.pixels, expected.pixels, file: file, line: line)
    }
}

private enum ScrollPage {
    static func viewport(
        offset: Int,
        width: Int = 80,
        height: Int = 120,
        sidebar: Int = 0
    ) throws -> CGImage {
        var image = RGBAImage(width: width, height: height, pixels: [UInt8](repeating: 255, count: width * height * 4))
        for y in 0..<height {
            for x in 0..<width {
                if x < sidebar {
                    // A fixed side lane: no dependency on `offset`.
                    image.set(x: x, y: y, r: 235, g: UInt8(225 + (y % 7)), b: 215, a: 255)
                } else if y < 12 {
                    image.set(x: x, y: y, r: 20, g: 30, b: 40, a: 255)
                } else if y >= height - 10 {
                    image.set(x: x, y: y, r: 90, g: 80, b: 70, a: 255)
                } else {
                    let row = y - 12 + offset
                    image.set(
                        x: x,
                        y: y,
                        r: UInt8((row * 37 + x * 17 + row / 7 * 11) % 256),
                        g: UInt8((row * 73 + x * 29) % 256),
                        b: UInt8((row * 13 + x * 47 + x * row % 37) % 256),
                        a: 255
                    )
                }
            }
        }
        return try XCTUnwrap(image.cgImage())
    }
}
