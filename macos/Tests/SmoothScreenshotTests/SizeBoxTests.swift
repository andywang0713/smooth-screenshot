import AppKit
import XCTest
@testable import SmoothScreenshot

final class SizeBoxTests: XCTestCase {
    @MainActor
    func testEscapeClosesAChildDimensionPanelWhileItsFieldHasFocus() throws {
        _ = NSApplication.shared
        let owner = SnipWindow(contentRect: CGRect(x: 100, y: 100, width: 400, height: 260),
                               styleMask: .borderless, backing: .buffered, defer: false)
        owner.alphaValue = 0
        owner.orderFrontRegardless()
        let box = SizeBox(width: 634, height: 40)
        var submitted = false
        var closes = 0
        box.onSubmit = { _, _ in submitted = true }
        box.onClose = { closes += 1 }
        defer { box.dismiss(); owner.orderOut(nil) }
        box.show(at: CGPoint(x: 150, y: 160), attachedTo: owner)
        let panel = try XCTUnwrap(owner.childWindows?.first)
        panel.alphaValue = 0
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.firstResponder is NSTextView)
        let escape = try XCTUnwrap(keyEvent(panel, code: 53, characters: "\u{1b}"))
        panel.sendEvent(escape)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(owner.childWindows?.isEmpty ?? true)
        XCTAssertFalse(submitted)
        XCTAssertEqual(closes, 1)
    }

    @MainActor
    func testExitingCaptureClosesItsOpenDimensionPanel() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let image = try XCTUnwrap(CGContext(data: nil, width: 500, height: 500, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let session = SnipSession(shots: [ScreenShot(screen: screen, image: image)])
        defer { session.toolbarClose() }
        let point = CGPoint(x: screen.frame.minX + 160, y: screen.frame.minY + 160)
        let end = CGPoint(x: point.x + 200, y: point.y + 180)
        session.mouseDown(point, flags: [], clicks: 1)
        session.mouseDragged(end, flags: [])
        session.mouseUp(end, flags: [])
        session.keyDown(try XCTUnwrap(keyEvent(nil, code: 34, characters: "i")))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.title == "选区尺寸（像素）" && $0.parent != nil })
        panel.alphaValue = 0
        session.toolbarClose()
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.parent)
    }

    @MainActor
    func testConfirmUsesUncommittedFieldValueAndClosesThePanel() throws {
        _ = NSApplication.shared
        let box = SizeBox(width: 634, height: 40)
        var result: [Int] = []
        box.onSubmit = { result = [$0, $1] }
        box.show(at: NSEvent.mouseLocation)
        defer { box.dismiss() }
        let panel = try XCTUnwrap(NSApp.windows.first { $0.title == "选区尺寸（像素）" && $0.isVisible })
        panel.alphaValue = 0
        let field = try XCTUnwrap(panel.firstResponder as? NSTextView)
        field.string = "321"
        let confirm = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.title == "确定" })
        confirm.performClick(nil)
        XCTAssertEqual(result, [321, 40])
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    private func keyEvent(_ window: NSWindow?, code: UInt16, characters: String) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }
}
