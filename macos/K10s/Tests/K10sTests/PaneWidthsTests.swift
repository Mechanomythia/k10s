import K10sCore
import XCTest

final class PaneWidthsTests: XCTestCase {
    func testSidebarClamps() {
        XCTAssertEqual(PaneWidths.sidebar(100), 160)
        XCTAssertEqual(PaneWidths.sidebar(250), 250)
        XCTAssertEqual(PaneWidths.sidebar(900), 360)
    }

    func testInspectorKeepsMinimum() {
        XCTAssertEqual(PaneWidths.inspector(100, window: 1600, sidebar: 208), 320)
    }

    func testInspectorLeavesRoomForList() {
        // 1200 - 208 - 360 = 632
        XCTAssertEqual(PaneWidths.inspector(720, window: 1200, sidebar: 208), 632)
        XCTAssertEqual(PaneWidths.inspector(720, window: 1200, sidebar: 0), 720)
    }

    func testInspectorMinimumWinsInNarrowWindow() {
        XCTAssertEqual(PaneWidths.inspector(480, window: 900, sidebar: 360), 320)
    }
}
