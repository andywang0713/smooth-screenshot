import CoreGraphics
import XCTest
@testable import SmoothScreenshot
@testable import SmoothScreenshotKit

final class ScrollCaptureSessionTests: XCTestCase {
    @MainActor
    func testAutomaticSessionReconstructsWholePageAndStopsAtBottom() async throws {
        let page = FakePage(pageHeight: 1600, viewportHeight: 480, width: 320)
        var statuses: [String] = []
        let session = ScrollCaptureSession(
            source: page,
            targetFrame: CGRect(x: 0, y: 0, width: 320, height: 480),
            driver: page,
            config: testConfiguration(),
            status: { statuses.append($0) }
        )
        let outcome = await session.run()
        let result = try XCTUnwrap(outcome)
        XCTAssertEqual(result.outcome, .reachedBottom)
        XCTAssertEqual(result.gaps, [])
        XCTAssertEqual(result.image.height, 1600)
        XCTAssertGreaterThanOrEqual(result.screens, 2)
        XCTAssertTrue(statuses.contains { $0.contains("自动滚动") })
        try XCTAssertSamePixels(result.image, page.fullPage())
    }

    @MainActor
    func testAutomaticSessionCalibratesInvertedScrollDirection() async throws {
        let page = FakePage(pageHeight: 1600, viewportHeight: 480, width: 320)
        page.scale = -1
        let session = ScrollCaptureSession(
            source: page,
            targetFrame: CGRect(x: 0, y: 0, width: 320, height: 480),
            driver: page,
            config: testConfiguration()
        )
        let outcome = await session.run()
        let result = try XCTUnwrap(outcome)
        XCTAssertEqual(result.outcome, .reachedBottom)
        XCTAssertEqual(result.image.height, 1600)
        try XCTAssertSamePixels(result.image, page.fullPage())
    }

    @MainActor
    func testAutomaticSessionReportsUnresponsiveWindow() async throws {
        let page = FakePage(pageHeight: 1600, viewportHeight: 480, width: 320)
        page.ignored = true
        var statuses: [String] = []
        let session = ScrollCaptureSession(
            source: page,
            targetFrame: CGRect(x: 0, y: 0, width: 320, height: 480),
            driver: page,
            config: testConfiguration(),
            status: { statuses.append($0) }
        )
        let result = await session.run()
        XCTAssertNil(result)
        XCTAssertTrue(statuses.last?.contains("自动滚动") == true, "statuses: \(statuses)")
    }

    @MainActor
    func testManualSessionFollowsAdvancingPage() async throws {
        let page = FakePage(pageHeight: 1600, viewportHeight: 480, width: 320)
        page.autoAdvance = 90
        let session = ScrollCaptureSession(
            source: page,
            targetFrame: CGRect(x: 0, y: 0, width: 320, height: 480),
            driver: nil,
            config: testConfiguration(maxFrames: 24)
        )
        let outcome = await session.run()
        let result = try XCTUnwrap(outcome)
        XCTAssertEqual(result.image.height, 1600)
        XCTAssertEqual(result.outcome, .userFinished)
        XCTAssertGreaterThanOrEqual(result.screens, 2)
        try XCTAssertSamePixels(result.image, page.fullPage())
    }

    @MainActor
    func testPixelLimitStopsTheSession() async throws {
        let page = FakePage(pageHeight: 1600, viewportHeight: 480, width: 320)
        var config = testConfiguration()
        config.maxPixels = 900
        let session = ScrollCaptureSession(
            source: page,
            targetFrame: CGRect(x: 0, y: 0, width: 320, height: 480),
            driver: page,
            config: config
        )
        let outcome = await session.run()
        let result = try XCTUnwrap(outcome)
        XCTAssertEqual(result.outcome, .maxHeight)
        XCTAssertGreaterThanOrEqual(result.image.height, 900)
        XCTAssertLessThan(result.image.height, 1600)
    }

    private func testConfiguration(maxFrames: Int = 0) -> ScrollCaptureConfiguration {
        var config = ScrollCaptureConfiguration.standard
        config.settleQuietFrames = 0
        config.settleTimeoutMs = 0
        config.settleIntervalMs = 0
        config.manualPollMs = 0
        config.maxDuration = 20
        config.maxFrames = maxFrames
        return config
    }

    private func XCTAssertSamePixels(
        _ lhs: CGImage,
        _ rhs: CGImage,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let actual = try XCTUnwrap(RGBAImage.from(lhs), file: file, line: line)
        let expected = try XCTUnwrap(RGBAImage.from(rhs), file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, file: file, line: line)
        XCTAssertEqual(actual.pixels, expected.pixels, file: file, line: line)
    }
}

@MainActor
private final class FakePage: ScrollCaptureSource, ScrollDriver {
    let width: Int
    let viewportHeight: Int
    let pageHeight: Int
    private(set) var offset = 0
    var scale: Double = 1
    var ignored = false
    var autoAdvance = 0
    private(set) var commands: [Int] = []

    init(pageHeight: Int, viewportHeight: Int, width: Int) {
        self.pageHeight = pageHeight
        self.viewportHeight = viewportHeight
        self.width = width
    }

    func scroll(units: Int) async {
        commands.append(units)
        guard !ignored else { return }
        let delta = Int((Double(units) * scale).rounded())
        offset = min(max(0, offset + delta), pageHeight - viewportHeight)
    }

    func capture() async throws -> CGImage {
        let image = try render(offset: offset, height: viewportHeight)
        if autoAdvance > 0 {
            offset = min(offset + autoAdvance, pageHeight - viewportHeight)
        }
        return image
    }

    func signature(_ image: CGImage) -> UInt64 {
        guard let rgba = RGBAImage.from(image) else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for index in stride(from: 0, to: rgba.pixels.count, by: 257) {
            hash = (hash ^ UInt64(rgba.pixels[index])) &* 1_099_511_628_211
        }
        return hash
    }

    func fullPage() throws -> CGImage {
        try render(offset: 0, height: pageHeight)
    }

    private func render(offset: Int, height: Int) throws -> CGImage {
        var image = RGBAImage(
            width: width,
            height: height,
            pixels: [UInt8](repeating: 255, count: width * height * 4)
        )
        for y in 0..<height {
            for x in 0..<width {
                let row = y + offset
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
        return try XCTUnwrap(image.cgImage())
    }
}
