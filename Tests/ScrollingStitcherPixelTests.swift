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

    func testMovingIconDoesNotExtendThePageButSmallScrollDoes() async throws {
        let stitcher = ScrollingStitcher()
        await stitcher.add(patternedPage(icon: 200))
        for position in [196, 192, 196, 204, 196] {
            let animated = await stitcher.add(patternedPage(icon: position))
            XCTAssertEqual(animated, .ignored(.noMovement))
        }
        let scroll = await stitcher.add(patternedPage(start: 4, icon: 200))
        XCTAssertEqual(scroll, .accepted)
        let result = await stitcher.finish()
        try assertSamePixels(result, patternedPage(height: 404, icon: 200))
    }

    func testIsolatedMotionOnABlankPageRemainsAmbiguous() async {
        let stitcher = ScrollingStitcher()
        await stitcher.add(patternedPage(icon: 200, blank: true))
        let ambiguous = await stitcher.add(patternedPage(icon: 196, blank: true))
        XCTAssertEqual(ambiguous, .ignored(.discontinuousMovement))
    }

    func testLocalizedHoverAllowsIdleAndScrollingWithoutChangingPixelsAtTheSeam() async throws {
        let stitcher = ScrollingStitcher()
        await stitcher.add(patternedPage())
        let idle = await stitcher.add(patternedPage(hoverWidth: 80))
        // The hover covers 20 of the 360 overlapping rows but only 80 of 600 columns.
        let wideChange = await stitcher.add(patternedPage(start: 40, hoverWidth: 400))
        let scroll = await stitcher.add(patternedPage(start: 40, hoverWidth: 80))
        XCTAssertEqual(idle, .ignored(.noMovement))
        XCTAssertEqual(wideChange, .ignored(.discontinuousMovement))
        XCTAssertEqual(scroll, .accepted)
        let result = await stitcher.finish()
        try assertSamePixels(result, patternedPage(height: 440))
    }

    func testPatternedSidebarDoesNotBlockScrollingOrMaskJumps() async throws {
        for sidebar in [0 ..< 100, 500 ..< 600] {
            let stitcher = ScrollingStitcher()
            await stitcher.add(patternedPage(sidebar: sidebar))
            let jump = await stitcher.add(patternedPage(start: 500, sidebar: sidebar))
            XCTAssertEqual(jump, .ignored(.discontinuousMovement))
            for start in [40, 41, 125] {
                let scroll = await stitcher.add(patternedPage(start: start, sidebar: sidebar))
                XCTAssertEqual(scroll, .accepted)
            }
            let result = await stitcher.finish()
            let image = try XCTUnwrap(result)
            let expected = patternedPage(height: 525)
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            let reference = try XCTUnwrap(expected.dataProvider?.data) as Data
            XCTAssertEqual(image.width, expected.width)
            XCTAssertEqual(image.height, expected.height)
            for row in 0 ..< min(image.height, expected.height) {
                let start = row * image.bytesPerRow + (sidebar.lowerBound == 0 ? 400 : 0)
                let range = start ..< start + 500 * 4
                XCTAssertTrue(bytes[range] == reference[range])
            }
        }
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

/// Every page row and each row of the optional stationary sidebar has a unique color.
private func patternedPage(
    height: Int = 400,
    start: Int = 0,
    sidebar: Range<Int> = 0 ..< 0,
    hoverWidth: Int = 0,
    icon: Int? = nil,
    blank: Bool = false,
) -> CGImage {
    let width = 600
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
    )!
    let pixels = context.data!.assumingMemoryBound(to: UInt32.self)
    for position in 0 ..< height {
        let row = position + start
        for column in 0 ..< width {
            var color = 0xFF00_0000 | UInt32(sidebar.contains(column) ? position : row)
            if (60 ..< 80).contains(position), (150 ..< 150 + hoverWidth).contains(column) {
                color = 0xFFFF_FFFF
            }
            if let icon, blank || (180 ..< 240).contains(row) {
                color = 0xFFEE_EEEE
                if (icon ..< icon + 20).contains(row), (40 ..< 60).contains(column) {
                    color = 0xFF00_0000 | UInt32(row - icon)
                }
            }
            pixels[position * width + column] = color
        }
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
