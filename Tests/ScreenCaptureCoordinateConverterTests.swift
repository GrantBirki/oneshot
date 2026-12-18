import CoreGraphics
@testable import OneShot
import XCTest

final class ScreenCaptureCoordinateConverterTests: XCTestCase {
    func testWholePointCaptureReturnsOnlySelectedPixelsInOriginalColorSpace() throws {
        let region = DisplayCaptureRegion(
            rect: CGRect(x: -8.5, y: 1, width: 2, height: 2.5),
            screenFrame: CGRect(x: -10, y: 0, width: 10, height: 10),
            scale: 2,
        )
        XCTAssertEqual(region.sourceRect, CGRect(x: 1, y: 6, width: 3, height: 3))
        XCTAssertEqual(region.width, 6)
        XCTAssertEqual(region.height, 6)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let bitmap = try XCTUnwrap(CGContext(
            data: nil,
            width: 6,
            height: 6,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        let source = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        for row in 0 ..< 6 {
            for column in 0 ..< 6 {
                let offset = row * bitmap.bytesPerRow + column * 4
                source[offset] = UInt8(6 * row + column)
                source[offset + 3] = 255
            }
        }
        let envelope = try XCTUnwrap(bitmap.makeImage())
        let result = try XCTUnwrap(region.croppedImage(envelope))
        XCTAssertEqual(result.width, 4)
        XCTAssertEqual(result.height, 5)
        XCTAssertEqual(result.colorSpace?.name as String?, CGColorSpace.displayP3 as String)
        let bytes = try XCTUnwrap(result.dataProvider?.data) as Data
        for row in 0 ..< result.height {
            for column in 0 ..< result.width {
                XCTAssertEqual(bytes[row * result.bytesPerRow + column * 4], UInt8(6 * (row + 1) + column + 1))
            }
        }
        XCTAssertNil(region.croppedImage(result))
    }

    func testOddPixelCropOnPortraitDisplayLeftOfPrimaryRetainsHalfPoints() {
        let frame = CGRect(x: -1080, y: -100, width: 1080, height: 1920)
        let selection = CGRect(x: -1079.5, y: -98.5, width: 40.5, height: 31.5)
        let aligned = ScreenCaptureCoordinateConverter.pixelAligned(selection, scale: 2)
        let source = ScreenCaptureCoordinateConverter.adjustedRect(for: aligned, screenFrame: frame)

        XCTAssertEqual(aligned, selection)
        XCTAssertEqual(source, CGRect(x: 0.5, y: 1887, width: 40.5, height: 31.5))
    }

    func testAdjustedRectUsesScreenOriginAndFlipsYAxis() {
        let screenFrame = CGRect(x: 100, y: 50, width: 800, height: 600)
        let rect = CGRect(x: 150, y: 100, width: 200, height: 300)

        let adjusted = ScreenCaptureCoordinateConverter.adjustedRect(for: rect, screenFrame: screenFrame)

        XCTAssertEqual(adjusted.origin.x, 50)
        XCTAssertEqual(adjusted.origin.y, 250)
        XCTAssertEqual(adjusted.size.width, 200)
        XCTAssertEqual(adjusted.size.height, 300)
    }
}
