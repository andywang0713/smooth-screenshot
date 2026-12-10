import AppKit
import XCTest
@testable import SmoothScreenshot

final class EditorScrollTests: XCTestCase {
    @MainActor
    func testNonFlippedCanvasOpensAtDocumentTopAfterApplyingTopOrigin() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        scroll.hasVerticalScroller = true
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 1600))
        scroll.documentView = canvas
        window.contentView = scroll
        window.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        defer { window.orderOut(nil) }

        // A non-flipped document view starts at the bottom-left. This is the
        // behaviour that made a correctly stitched long image look like only
        // its last screen.
        XCTAssertEqual(canvas.visibleRect.minY, 0, accuracy: 1)

        let origin = EditorScrollMath.topOrigin(
            documentHeight: canvas.bounds.height,
            clipHeight: scroll.contentView.bounds.height
        )
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)

        XCTAssertEqual(canvas.visibleRect.maxY, canvas.bounds.maxY, accuracy: 1)
    }

    @MainActor
    func testOverflowingCanvasIsScrollable() {
        XCTAssertTrue(EditorScrollMath.canScroll(
            visible: CGRect(x: 0, y: 0, width: 700, height: 800),
            content: CGSize(width: 694, height: 2130)
        ))
        XCTAssertFalse(EditorScrollMath.canScroll(
            visible: CGRect(x: 0, y: 0, width: 700, height: 800),
            content: CGSize(width: 694, height: 700)
        ))
    }
}
