import AppKit
import ImageIO
import XCTest
@testable import SmoothScreenshot

@MainActor
final class ScreenshotInteractionTests: XCTestCase {
    func testFrozenRetinaBackdropKeepsSelectedPixelsAndMovesShade() throws {
        let image = try makePattern(width: 16, height: 16)
        let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        let view = SnipBackdropView(frame: bounds, image: image, scale: 2)
        let layer = try XCTUnwrap(view.layer)
        let reference = try pixelData(width: 16, height: 16) { context in
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        }

        for selection in [bounds, CGRect(x: 1, y: 2, width: 3, height: 4), CGRect(x: 5, y: 1, width: 2, height: 2)] {
            view.setSelection(selection)
            let result = try pixelData(width: 16, height: 16) { context in
                context.scaleBy(x: 2, y: 2)
                layer.render(in: context)
            }
            for y in 0..<16 {
                for x in 0..<16 {
                    let offset = (y * 16 + x) * 4
                    let point = CGPoint(x: (Double(x) + 0.5) / 2, y: (15.5 - Double(y)) / 2)
                    if selection.contains(point) {
                        XCTAssertEqual(Array(result[offset..<offset + 4]), Array(reference[offset..<offset + 4]))
                    } else {
                        XCTAssertLessThan(result[offset + 1], reference[offset + 1])
                    }
                }
            }
        }
    }

    func testScreenshotOffersBothFormatsWithOriginalPixels() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        guard pasteboard.setString("ready", forType: .string) else {
            throw XCTSkip("Requires access to the macOS pasteboard service")
        }
        let image = try makePattern(width: 16, height: 16)
        ImageFiles.copy(image, to: pasteboard)
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)

        let reference = try pixels(of: image)
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            let data = try XCTUnwrap(pasteboard.data(forType: type))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.width, image.width)
            XCTAssertEqual(decoded.height, image.height)
            XCTAssertEqual(try pixels(of: decoded), reference)
        }
        guard case .image(let read)? = ClipboardReader.read(pasteboard) else {
            return XCTFail("The pasteboard image should be available to F3")
        }
        XCTAssertEqual(try pixels(of: read), reference)
    }

    func testPendingExportFinishesBeforeApplicationExit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try makePattern(width: 16, height: 16)
        ImageFiles.save(image, to: url)
        ImageFiles.finishPendingExports()
        let exported = try XCTUnwrap(ImageFiles.read(url))
        XCTAssertEqual(try pixels(of: exported), try pixels(of: image))
    }

    private func makePattern(width: Int, height: Int) throws -> CGImage {
        let bytes = try pixelData(width: width, height: height) { context in
            for y in 0..<height {
                for x in 0..<width {
                    let red = (x + y).isMultiple(of: 2) ? 1.0 : 0.0
                    context.setFillColor(red: red, green: 0.5, blue: Double(y) / Double(height), alpha: 1)
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixels(of image: CGImage) throws -> [UInt8] {
        try pixelData(width: image.width, height: image.height) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    private func pixelData(width: Int, height: Int, draw: (CGContext) -> Void) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context)
        let data = try XCTUnwrap(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }
}
