import AppKit
import XCTest
@testable import SmoothScreenshotKit

final class ChatScrollRegressionTests: XCTestCase {
    @MainActor
    func testChatWithSidebarFadeAndFloatingButtonHasNoRepeatedUIOrCutText() async throws {
        try verifyChat(offsets: [56, 124, 211, 293])
    }

    @MainActor
    func testChatWithAlternatingSmallAndLargeScrollSteps() async throws {
        try verifyChat(offsets: [4, 85, 120, 132, 256, 325, 479, 483])
    }

    @MainActor
    func testOpacityAnimationWithoutScrollingDoesNotAppend() async throws {
        let first = try chat(offset: 0, opacity: 0.75)
        let next = try chat(offset: 0)
        XCTAssertEqual(ImageStitcher.append(first, next, previousViewport: first)?.addedRows, 0)
    }

    @MainActor
    private func verifyChat(offsets: [Int]) throws {
        _ = NSApplication.shared
        var previous = try chat(offset: 0)
        var image = previous
        for offset in offsets {
            let next = try chat(offset: offset)
            let result = try XCTUnwrap(ImageStitcher.append(image, next, previousViewport: previous))
            image = result.image
            previous = next
        }
        let expected = try chat(offset: 0, height: 640 + (offsets.last ?? 0))
        let actualPixels = try XCTUnwrap(RGBAImage.from(image))
        let expectedPixels = try XCTUnwrap(RGBAImage.from(expected))
        XCTAssertEqual(image.height, expected.height)
        // Compare moving chat content away from the fixed top bar. Every line should
        // appear at the same position as in a single tall render of the document.
        guard image.height == expected.height else { return }
        var mismatches = 0
        for y in 40..<expected.height { for x in 180..<800 {
            let i = (y * 800 + x) * 4
            if (0..<3).contains(where: { abs(Int(actualPixels.pixels[i + $0]) - Int(expectedPixels.pixels[i + $0])) > 2 }) { mismatches += 1 }
        } }
        XCTAssertLessThan(mismatches, 100, "Chat text, fades, or floating buttons were duplicated or cut")
        // The stationary sidebar remains once, instead of repeating at each seam.
        var sidebarMismatches = 0
        for y in 0..<expected.height {
            let start = y * 800 * 4
            if actualPixels.pixels[start..<start + 150 * 4] != expectedPixels.pixels[start..<start + 150 * 4] { sidebarMismatches += 1 }
        }
        XCTAssertEqual(sidebarMismatches, 0, "The fixed sidebar must not repeat")
    }

    @MainActor
    private func chat(offset: Int, height: Int = 640, opacity: CGFloat = 1) throws -> CGImage {
        let width = 800
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(NSColor(white: 0.95, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 156, height: height))
        let font = NSFont.systemFont(ofSize: 16)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(white: 0.13, alpha: opacity)]
        for index in 0..<9 {
            ("历史对话 \(index + 1)" as NSString).draw(at: NSPoint(x: 14, y: height - 75 - index * 61), withAttributes: attributes)
        }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 156, y: 0, width: width - 156, height: height - 36))
        for index in 0..<20 {
            let top = 54 + index * 157 - offset
            let card = CGRect(x: 190, y: height - top - 137, width: 580, height: 137)
            NSColor(white: 0.87, alpha: 1).setStroke()
            NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10).stroke()
            let lines = ["第 \(index + 1) 段消息：滚动截图必须保持文字完整", "Sources/SmoothScreenshot/Document\(index * 17 + 3).swift", "不同长度的正文 \(String(repeating: "内容 ", count: index % 5 + 2))", "自动拼接，固定按钮不应重复出现。"]
            for (line, text) in lines.enumerated() {
                (text as NSString).draw(at: NSPoint(x: 205, y: height - top - 27 - line * 28), withAttributes: attributes)
            }
        }
        let colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.cgColor] as CFArray
        let gradient = try XCTUnwrap(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]))
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 156, y: 150), end: CGPoint(x: 156, y: 0), options: [])
        let button = NSBezierPath(ovalIn: CGRect(x: 469, y: 68, width: 32, height: 32))
        NSColor.white.setFill(); button.fill()
        NSColor(white: 0.8, alpha: 1).setStroke(); button.stroke()
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: 485, y: 92)); arrow.line(to: CGPoint(x: 485, y: 77))
        arrow.move(to: CGPoint(x: 479, y: 83)); arrow.line(to: CGPoint(x: 485, y: 77)); arrow.line(to: CGPoint(x: 491, y: 83))
        arrow.lineWidth = 2; NSColor.darkGray.setStroke(); arrow.stroke()
        ctx.restoreGState()
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 156, y: height - 36, width: width - 156, height: 36))
        ("聊天内容" as NSString).draw(at: NSPoint(x: 190, y: height - 27), withAttributes: attributes)
        return try XCTUnwrap(ctx.makeImage())
    }

}
