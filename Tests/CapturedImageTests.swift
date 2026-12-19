import AppKit
@testable import OneShot
import XCTest

@MainActor
final class CapturedImageTests: XCTestCase {
    func testCapturedImageKeepsFullResolutionPNG() async throws {
        let cgImage = makeCGImage(width: 4, height: 4)
        let captured = try await CapturedImage(
            cgImage: cgImage,
            displaySize: NSSize(width: 2, height: 2),
        )

        let decoded = NSBitmapImageRep(data: captured.pngData)

        XCTAssertEqual(decoded?.pixelsWide, 4)
        XCTAssertEqual(decoded?.pixelsHigh, 4)
        XCTAssertEqual(captured.previewImage.size.width, 2)
        XCTAssertEqual(captured.previewImage.size.height, 2)
    }

    func testLargeScreenshotUsesAP3ThumbnailAndKeepsOriginalPNG() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 480, height: 2000, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 20, y: 0, width: 1, height: 2000))
        let image = try XCTUnwrap(context.makeImage())
        let size = NSSize(width: 240, height: 1000)
        let captured = try await CapturedImage(cgImage: image, displaySize: size, scale: 2)
        let preview = try XCTUnwrap(captured.previewImage.representations.first)
        XCTAssertEqual(preview.pixelsWide, 120)
        XCTAssertEqual(preview.pixelsHigh, 500)
        XCTAssertEqual(captured.previewImage.size, NSSize(width: 60, height: 250))
        XCTAssertEqual(captured.previewImage.cgImage(forProposedRect: nil, context: nil, hints: nil)?.colorSpace, space)
        XCTAssertEqual(captured.pngData, try PNGDataEncoder.encode(cgImage: image, scale: 2))
    }

    private func makeCGImage(width: Int, height: Int) -> CGImage {
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0,
        )!.cgImage!
    }
}
