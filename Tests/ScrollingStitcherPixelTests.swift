import AppKit
import CoreText
@testable import OneShot
import XCTest

final class ScrollingStitcherPixelTests: XCTestCase {
    func testRetinaAndWideFramesPreserveNumberedRowsExactly() async throws {
        for (width, height) in [(3024, 1964), (3840, 1501)] {
            let stitcher = ScrollingStitcher()
            for start in [0, 81, 162, 413, 414] {
                let status = await stitcher.add(textPage(width: width, height: height, start: start))
                XCTAssertEqual(status, .accepted)
            }

            let result = await stitcher.finish()
            try assertSamePixels(result, textPage(width: width, height: height + 414))
        }
    }

    func testFixedBarsAppearOnlyOnceWithNoMissingRows() async throws {
        let stitcher = ScrollingStitcher()
        for start in [0, 81, 124, 125, 425] {
            let status = await stitcher.add(textPage(start: start, fixedBars: true))
            XCTAssertEqual(status, .accepted)
        }

        let result = await stitcher.finish()
        try assertSamePixels(result, textPage(height: 1025, fixedBars: true))
    }

    func testRejectedFramesDoNotMoveTheAnchorOrCorruptTheResult() async throws {
        let stitcher = ScrollingStitcher()
        await stitcher.add(textPage())
        let jump = await stitcher.add(textPage(start: 700))
        let drift = await stitcher.add(textPage(start: 81, shift: 5))
        let valid = await stitcher.add(textPage(start: 81))
        let reverse = await stitcher.add(textPage())
        let final = await stitcher.add(textPage(start: 82))
        XCTAssertEqual(jump, .ignored(.discontinuousMovement))
        XCTAssertEqual(drift, .ignored(.discontinuousMovement))
        XCTAssertEqual(valid, .accepted)
        XCTAssertEqual(reverse, .ignored(.reverseMovement))
        XCTAssertEqual(final, .accepted)

        let result = await stitcher.finish()
        try assertSamePixels(result, textPage(height: 682))
    }

    func testIndistinguishableRepeatedItemsCannotEstablishAnOffset() async {
        let stitcher = ScrollingStitcher()
        await stitcher.add(textPage(numbered: false))
        let status = await stitcher.add(textPage(start: 81, numbered: false))
        XCTAssertEqual(status, .ignored(.discontinuousMovement))
    }

    func testOverlayScrollbarAndBlinkingCaretDoNotBreakAlignment() async {
        let stitcher = ScrollingStitcher()
        await stitcher.add(textPage())
        let idle = await stitcher.add(textPage(caret: true))
        let status = await stitcher.add(textPage(start: 81, scrollbar: true, caret: true))
        let faded = await stitcher.add(textPage(start: 81, caret: true))
        XCTAssertEqual(idle, .ignored(.noMovement))
        XCTAssertEqual(status, .accepted)
        XCTAssertEqual(faded, .ignored(.noMovement))
    }
}

/// A repeated text line with a unique leading number. Captures and the reference
/// page are rendered independently, so missing, repeated or blurred pixels fail.
private func textPage(
    width: Int = 800,
    height: Int = 600,
    start: Int = 0,
    shift: Int = 0,
    fixedBars: Bool = false,
    numbered: Bool = true,
    scrollbar: Bool = false,
    caret: Bool = false,
) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    )!
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = NSFont.systemFont(ofSize: 26)
    for row in (start / 37) ... ((start + height) / 37) {
        let label = NSAttributedString(
            string: "\(numbered ? row : 0). Recurring list item",
            attributes: [.font: font, .foregroundColor: NSColor.black],
        )
        context.textPosition = CGPoint(x: 24 + shift, y: height - (row * 37 - start + 30))
        CTLineDraw(CTLineCreateWithAttributedString(label), context)
    }
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    if fixedBars {
        context.fill(CGRect(x: 0, y: 0, width: width, height: 62))
        context.fill(CGRect(x: 0, y: height - 45, width: width, height: 45))
    }
    if scrollbar {
        context.fill(CGRect(x: width - 10, y: 0, width: 10, height: height))
    }
    if caret {
        context.fill(CGRect(x: 350, y: 105, width: 2, height: 20))
    }
    return context.makeImage()!
}

private func assertSamePixels(
    _ image: CGImage?,
    _ expected: CGImage,
    file: StaticString = #filePath,
    line: UInt = #line,
) throws {
    let result = try XCTUnwrap(image, file: file, line: line)
    XCTAssertEqual(result.width, expected.width, file: file, line: line)
    XCTAssertEqual(result.height, expected.height, file: file, line: line)
    XCTAssertTrue(result.colorSpace == expected.colorSpace, file: file, line: line)
    let actualBytes = try XCTUnwrap(result.dataProvider?.data) as Data
    let expectedBytes = try XCTUnwrap(expected.dataProvider?.data) as Data
    XCTAssertTrue(actualBytes == expectedBytes, file: file, line: line)
}
