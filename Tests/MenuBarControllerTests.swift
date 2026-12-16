import AppKit
@testable import OneShot
import XCTest

@MainActor
final class MenuBarControllerTests: XCTestCase {
    func testMenuBarApertureUsesItsOwnColorOnlyInDebugBuilds() throws {
        let button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 36, height: 24))
        MenuBarController.configureButton(button)

        let image = try XCTUnwrap(button.image)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        #if DEBUG
            XCTAssertFalse(image.isTemplate)
        #else
            XCTAssertTrue(image.isTemplate)
        #endif
    }
}
