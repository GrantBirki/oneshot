import CoreGraphics
@testable import OneShot
import XCTest

final class CaptureColorSpaceTests: XCTestCase {
    func testWindowUsesP3OnlyWhenItOverlapsAWideGamutDisplay() {
        let screens = [
            (frame: CGRect(x: 0, y: 0, width: 800, height: 600), isWideGamut: false),
            (frame: CGRect(x: -100, y: 600, width: 900, height: 700), isWideGamut: true),
        ]

        func colorSpace(atY originY: CGFloat) -> String {
            let frame = CGRect(x: 30, y: originY, width: 400, height: 250)
            let wide = CaptureColorSpace.isWideGamut(windowFrame: frame, screens: screens)
            return CaptureColorSpace.name(isWideGamut: wide) as String
        }

        XCTAssertEqual(colorSpace(atY: 0), CGColorSpace.sRGB as String)
        XCTAssertEqual(colorSpace(atY: -1), CGColorSpace.displayP3 as String)
        XCTAssertEqual(colorSpace(atY: -400), CGColorSpace.displayP3 as String)
        XCTAssertEqual(colorSpace(atY: 800), CGColorSpace.sRGB as String)
    }
}
