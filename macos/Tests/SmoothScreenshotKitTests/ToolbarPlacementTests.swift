import CoreGraphics
import XCTest
@testable import SmoothScreenshotKit

final class ToolbarPlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let size = CGSize(width: 840, height: 44)
    func testOrdinarySelectionKeepsToolbarBelow() {
        let selection = CGRect(x: 300, y: 300, width: 600, height: 400)
        let bar = ToolbarPlacement.frame(selection: selection, screen: screen, preferred: size)
        XCTAssertLessThan(bar.maxY, selection.minY); XCTAssertTrue(screen.contains(bar))
    }
    func testBottomEdgeUsesOutsideAbove() {
        let selection = CGRect(x: 20, y: 0, width: 1300, height: 600)
        let bar = ToolbarPlacement.frame(selection: selection, screen: screen, preferred: size)
        XCTAssertGreaterThan(bar.minY, selection.maxY); XCTAssertFalse(bar.intersects(selection))
    }
    func testReportedBottomSelectionMovesAboveRatherThanInside() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let selection = CGRect(x: 531, y: 0, width: 631, height: 353)
        let bar = ToolbarPlacement.frame(selection: selection, screen: display, preferred: size)
        XCTAssertEqual(bar.minY, selection.maxY + 8)
        XCTAssertFalse(bar.intersects(selection))
        XCTAssertTrue(display.contains(bar))
    }
    func testDraggingFromBottomBackToMiddleRestoresBelow() {
        let bottom = CGRect(x: 200, y: 4, width: 600, height: 350)
        let above = ToolbarPlacement.frame(selection: bottom, screen: screen, preferred: size)
        let moved = bottom.offsetBy(dx: 0, dy: 200)
        let below = ToolbarPlacement.frame(selection: moved, screen: screen, preferred: size)
        XCTAssertGreaterThan(above.minY, bottom.maxY)
        XCTAssertLessThan(below.maxY, moved.minY)
    }
    func testFullHeightUsesSideAndScrollableSingleRow() {
        let selection = CGRect(x: 0, y: 0, width: 700, height: 900)
        let bar = ToolbarPlacement.frame(selection: selection, screen: screen, preferred: size)
        XCTAssertFalse(bar.intersects(selection)); XCTAssertTrue(screen.contains(bar)); XCTAssertEqual(bar.height, 44)
    }
    func testFullScreenKeepsControlsInsideScreen() {
        let bar = ToolbarPlacement.frame(selection: screen, screen: screen, preferred: size)
        XCTAssertTrue(screen.contains(bar)); XCTAssertEqual(bar.height, 44)
        let top = ToolbarPlacement.frame(selection: screen, screen: screen, preferred: size, preferTopWhenOverlapping: true)
        XCTAssertTrue(screen.contains(top))
        XCTAssertEqual(top.maxY, screen.maxY - 8)
        XCTAssertFalse(top.intersects(bar))
    }

    func testFullHeightUsesTheSideThatCanFitMoreTools() {
        let selection = CGRect(x: 520, y: 0, width: 540, height: 900)
        let bar = ToolbarPlacement.frame(selection: selection, screen: screen, preferred: size)
        XCTAssertLessThan(bar.maxX, selection.minX)
        XCTAssertGreaterThan(bar.width, 480)
    }
    func testOffsetScreenAndNarrowDisplayStayInBounds() {
        let display = CGRect(x: -500, y: 40, width: 400, height: 800)
        let bar = ToolbarPlacement.frame(selection: CGRect(x: -490, y: 200, width: 380, height: 300), screen: display, preferred: size)
        XCTAssertTrue(display.contains(bar)); XCTAssertEqual(bar.width, 384)
    }
}
