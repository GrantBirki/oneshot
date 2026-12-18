import AppKit
@testable import OneShot
import XCTest

final class ScrollingStitcherTests: XCTestCase {
    func testStationaryFramesLeaveRoomForTheNextScroll() async {
        // Room for the accepted frame, incoming frame and output, but no extra full-size frame.
        let stitcher = ScrollingStitcher(maxWorkingSetBytes: 1_100_000)
        let first = makeTexturedImage(width: 320, height: 240)
        await stitcher.start(with: first)

        for _ in 0 ..< 2 {
            let status = await stitcher.add(makeTexturedImage(width: 320, height: 240))
            XCTAssertEqual(status, .ignored(.noMovement))
        }

        let scrolled = translatedImage(first, horizontal: 0, vertical: 18)
        let status = await stitcher.add(scrolled)
        XCTAssertEqual(status, .accepted)
    }

    func testStitcherAppendsOnlyNewBottomStripForDownwardOffset() async {
        let stitcher = ScrollingStitcher(offsetCalculator: StubOffsetCalculator(vertical: 2))
        let base = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)
        let next = makeSplitImage(width: 4, height: 4, topColor: .green, bottomColor: .yellow)

        await stitcher.start(with: base)
        let status = await stitcher.add(next)

        guard let result = await stitcher.finish() else {
            XCTFail("Expected stitched image")
            return
        }

        XCTAssertEqual(status, .accepted)
        XCTAssertEqual(result.width, 4)
        XCTAssertEqual(result.height, 6)

        let rep = NSBitmapImageRep(cgImage: result)
        assertColor(rep.colorAt(x: 0, y: 0), equals: .red)
        assertColor(rep.colorAt(x: 0, y: 2), equals: .blue)
        assertColor(rep.colorAt(x: 0, y: result.height - 1), equals: .yellow)
    }

    func testStitcherIgnoresReverseMovementWithoutCroppingResult() async {
        let stitcher = ScrollingStitcher(offsetCalculator: StubOffsetCalculator(vertical: -2))
        let base = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)
        let next = makeSplitImage(width: 4, height: 4, topColor: .green, bottomColor: .yellow)

        await stitcher.start(with: base)
        let status = await stitcher.add(next)

        guard let result = await stitcher.finish() else {
            XCTFail("Expected original image")
            return
        }

        XCTAssertEqual(status, .ignored(.reverseMovement))
        XCTAssertEqual(result.width, 4)
        XCTAssertEqual(result.height, 4)
        let rep = NSBitmapImageRep(cgImage: result)
        assertColor(rep.colorAt(x: 0, y: 0), equals: .red)
        assertColor(rep.colorAt(x: 0, y: result.height - 1), equals: .blue)
    }

    func testStitcherRejectsExcessiveHorizontalDrift() async {
        let stitcher = ScrollingStitcher(
            offsetCalculator: StubOffsetCalculator(horizontal: 5, vertical: 2),
        )
        let image = makeSplitImage(width: 100, height: 10, topColor: .red, bottomColor: .blue)

        await stitcher.start(with: image)

        let status = await stitcher.add(image)
        XCTAssertEqual(status, .ignored(.horizontalDrift))
    }

    func testWideCaptureDoesNotAllowSidewaysSteps() async {
        let stitcher = ScrollingStitcher(
            offsetCalculator: StubOffsetCalculator(horizontal: 5, vertical: 2),
        )
        let image = makeSplitImage(width: 1000, height: 10, topColor: .red, bottomColor: .blue)

        await stitcher.start(with: image)

        let status = await stitcher.add(image)
        XCTAssertEqual(status, .ignored(.horizontalDrift))
    }

    func testStitcherStopsAtPixelLimitAndReturnsBestResult() async {
        let stitcher = ScrollingStitcher(
            offsetCalculator: StubOffsetCalculator(vertical: 2),
            maxPixelCount: 20,
        )
        let base = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)
        let next = makeSplitImage(width: 4, height: 4, topColor: .green, bottomColor: .yellow)

        await stitcher.start(with: base)
        let status = await stitcher.add(next)

        guard let result = await stitcher.finish() else {
            XCTFail("Expected best current image")
            return
        }

        XCTAssertEqual(status, .limitReached)
        let reachedLimit = await stitcher.reachedPixelLimitForTesting()
        XCTAssertTrue(reachedLimit)
        XCTAssertEqual(result.width, 4)
        XCTAssertEqual(result.height, 4)
    }

    func testStitcherStopsAtWorkingSetLimit() async {
        let stitcher = ScrollingStitcher(
            offsetCalculator: StubOffsetCalculator(vertical: 2),
            maxPixelCount: 1000,
            maxWorkingSetBytes: 223,
        )
        let base = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)
        let next = makeSplitImage(width: 4, height: 4, topColor: .green, bottomColor: .yellow)

        let startStatus = await stitcher.start(with: base)
        let addStatus = await stitcher.add(next)
        XCTAssertEqual(startStatus, .accepted)
        XCTAssertEqual(addStatus, .limitReached)

        let result = await stitcher.finish()
        XCTAssertEqual(result?.height, 4)
    }

    func testStitcherAcceptsExactWorkingSetLimit() async {
        let stitcher = ScrollingStitcher(
            offsetCalculator: StubOffsetCalculator(vertical: 2),
            maxPixelCount: 1000,
            maxWorkingSetBytes: 224,
        )
        let base = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)
        let next = makeSplitImage(width: 4, height: 4, topColor: .green, bottomColor: .yellow)

        let startStatus = await stitcher.start(with: base)
        let addStatus = await stitcher.add(next)
        let retainedByteCount = await stitcher.retainedByteCountForTesting()
        let result = await stitcher.finish()

        XCTAssertEqual(startStatus, .accepted)
        XCTAssertEqual(addStatus, .accepted)
        XCTAssertEqual(retainedByteCount, 128)
        XCTAssertEqual(result?.height, 6)
        XCTAssertEqual(result?.bytesPerRow, 16)
    }

    func testStitcherReservesRegistrationScratchSpace() async {
        let image = makeTexturedImage(width: 320, height: 240)
        let stitcher = ScrollingStitcher(maxWorkingSetBytes: 920_000)
        await stitcher.start(with: image)
        let status = await stitcher.add(translatedImage(image, horizontal: 0, vertical: 18))
        XCTAssertEqual(status, .limitReached)
        let result = await stitcher.finish()
        XCTAssertTrue(result === image)
    }

    func testStitcherRetainsOnlyUniqueStrips() async {
        let stitcher = ScrollingStitcher(offsetCalculator: StubOffsetCalculator(vertical: 2))
        let image = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)

        await stitcher.start(with: image)
        let initialByteCount = await stitcher.retainedByteCountForTesting()
        XCTAssertEqual(initialByteCount, 64)

        await stitcher.add(image)
        let stitchedByteCount = await stitcher.retainedByteCountForTesting()
        let retainedSegmentHeights = await stitcher.retainedSegmentHeightsForTesting()
        XCTAssertGreaterThan(stitchedByteCount, initialByteCount)
        XCTAssertEqual(retainedSegmentHeights, [4, 2])

        _ = await stitcher.finish()
        let finishedByteCount = await stitcher.retainedByteCountForTesting()
        XCTAssertEqual(finishedByteCount, 0)
    }

    func testStitcherPreservesBestResultOnSizeMismatch() async {
        let stitcher = ScrollingStitcher(offsetCalculator: StubOffsetCalculator(vertical: 2))
        let base = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)
        let next = makeSplitImage(width: 3, height: 4, topColor: .green, bottomColor: .yellow)

        await stitcher.start(with: base)
        let status = await stitcher.add(next)

        guard let result = await stitcher.finish() else {
            XCTFail("Expected original image")
            return
        }

        XCTAssertEqual(status, .ignored(.incompatibleFrame))
        XCTAssertEqual(result.width, 4)
        XCTAssertEqual(result.height, 4)
    }

    func testStitcherRejectsDiscontinuousMovement() async {
        let stitcher = ScrollingStitcher(offsetCalculator: StubOffsetCalculator(vertical: 4))
        let image = makeSplitImage(width: 4, height: 4, topColor: .red, bottomColor: .blue)

        await stitcher.start(with: image)

        let status = await stitcher.add(image)
        XCTAssertEqual(status, .ignored(.discontinuousMovement))
    }
}

private func makeTexturedImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    )!
    context.setFillColor(NSColor.black.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for index in 0 ..< 80 {
        let red = CGFloat((index * 37) % 255) / 255
        let green = CGFloat((index * 71) % 255) / 255
        let blue = CGFloat((index * 113) % 255) / 255
        context.setFillColor(NSColor(red: red, green: green, blue: blue, alpha: 1).cgColor)
        context.fill(
            CGRect(
                x: (index * 53) % max(width - 23, 1),
                y: (index * 97) % max(height - 19, 1),
                width: 23,
                height: 19,
            ),
        )
    }
    return context.makeImage()!
}

private func translatedImage(_ image: CGImage, horizontal: CGFloat, vertical: CGFloat) -> CGImage {
    let context = CGContext(
        data: nil,
        width: image.width,
        height: image.height,
        bitsPerComponent: image.bitsPerComponent,
        bytesPerRow: 0,
        space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: image.bitmapInfo.rawValue,
    )!
    context.draw(
        image,
        in: CGRect(
            x: horizontal,
            y: vertical,
            width: CGFloat(image.width),
            height: CGFloat(image.height),
        ),
    )
    return context.makeImage()!
}

private struct StubOffsetCalculator: ScrollingOffsetCalculating {
    let horizontal: CGFloat
    let vertical: CGFloat?

    init(horizontal: CGFloat = 0, vertical: CGFloat?) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    mutating func offset(from _: CGImage, to _: CGImage) -> ScrollingOffset? {
        vertical.map { ScrollingOffset(horizontal: horizontal, vertical: $0) }
    }
}

private func makeSplitImage(width: Int, height: Int, topColor: NSColor, bottomColor: NSColor) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    )!
    let split = max(height / 2, 1)
    context.setFillColor(bottomColor.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: split))
    context.setFillColor(topColor.cgColor)
    context.fill(CGRect(x: 0, y: split, width: width, height: height - split))
    return context.makeImage()!
}

private func assertColor(
    _ color: NSColor?,
    equals expected: NSColor,
    file: StaticString = #filePath,
    line: UInt = #line,
) {
    guard let color = color?.usingColorSpace(.deviceRGB),
          let expected = expected.usingColorSpace(.deviceRGB)
    else {
        XCTFail("Unable to read color", file: file, line: line)
        return
    }

    XCTAssertEqual(color.redComponent, expected.redComponent, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(color.greenComponent, expected.greenComponent, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(color.blueComponent, expected.blueComponent, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(color.alphaComponent, expected.alphaComponent, accuracy: 0.01, file: file, line: line)
}
