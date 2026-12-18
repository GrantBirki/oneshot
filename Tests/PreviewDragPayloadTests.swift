import AppKit
@testable import OneShot
import XCTest

final class PreviewDragPayloadTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "oneshot-preview-drag-tests-\(UUID().uuidString)",
            isDirectory: true,
        )
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        super.tearDown()
    }

    @MainActor
    func testFilePromiseWritesPNGToExactReceiverURL() throws {
        let cgImage = try XCTUnwrap(makeBitmapRep(width: 1, height: 1).cgImage)
        let pngData = try PNGDataEncoder.encode(cgImage: cgImage)
        let payload = PreviewDragPayload(
            image: NSImage(cgImage: cgImage, size: NSSize(width: 1, height: 1)),
            pngData: pngData,
            filenamePrefix: "screenshot",
            dateProvider: { Date(timeIntervalSince1970: 0) },
        )
        let provider = NSFilePromiseProvider(fileType: "public.png", delegate: payload)
        let filename = payload.filePromiseProvider(provider, fileNameForType: "public.png")
        let destinationURL = tempDirectory.appendingPathComponent("receiver-renamed.png")
        let completion = expectation(description: "Promise written")
        var writeError: Error?

        payload.filePromiseProvider(provider, writePromiseTo: destinationURL) { error in
            writeError = error
            completion.fulfill()
        }

        wait(for: [completion], timeout: 1)
        XCTAssertNil(writeError)
        XCTAssertEqual(try destinationURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, true)
        XCTAssertEqual(try Data(contentsOf: destinationURL), pngData)
        let attributes = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path), ["receiver-renamed.png"])
        XCTAssertLessThanOrEqual(filename.utf8.count, FilenameFormatter.maximumComponentBytes)
    }

    @MainActor
    func testFilePromiseDoesNotReplaceExistingFileOrChooseAnotherName() throws {
        let cgImage = try XCTUnwrap(makeBitmapRep(width: 1, height: 1).cgImage)
        let payload = try PreviewDragPayload(
            image: NSImage(cgImage: cgImage, size: NSSize(width: 1, height: 1)),
            pngData: PNGDataEncoder.encode(cgImage: cgImage),
            filenamePrefix: "screenshot",
        )
        let provider = NSFilePromiseProvider(fileType: "public.png", delegate: payload)
        let destination = tempDirectory.appendingPathComponent("existing.png")
        let original = Data("keep".utf8)
        try original.write(to: destination)
        let completion = expectation(description: "Collision reported")

        payload.filePromiseProvider(provider, writePromiseTo: destination) { error in
            XCTAssertNotNil(error)
            completion.fulfill()
        }

        wait(for: [completion], timeout: 1)
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path), ["existing.png"])
    }

    @MainActor
    func testFilePromiseReportsWriteFailure() throws {
        let cgImage = try XCTUnwrap(makeBitmapRep(width: 1, height: 1).cgImage)
        let payload = try PreviewDragPayload(
            image: NSImage(cgImage: cgImage, size: NSSize(width: 1, height: 1)),
            pngData: PNGDataEncoder.encode(cgImage: cgImage),
            filenamePrefix: "screenshot",
        )
        let provider = NSFilePromiseProvider(fileType: "public.png", delegate: payload)
        let blockingFile = tempDirectory.appendingPathComponent("not-a-directory")
        try Data("existing".utf8).write(to: blockingFile)
        let destinationURL = blockingFile.appendingPathComponent("screenshot.png")
        let completion = expectation(description: "Write failure reported")
        var writeError: Error?

        payload.filePromiseProvider(provider, writePromiseTo: destinationURL) { error in
            writeError = error
            completion.fulfill()
        }

        wait(for: [completion], timeout: 1)
        XCTAssertNotNil(writeError)
        XCTAssertEqual(try Data(contentsOf: blockingFile), Data("existing".utf8))
    }

    @MainActor
    func testDraggingItemAdvertisesFilePromiseWithoutCreatingTemporaryFile() throws {
        let cgImage = try XCTUnwrap(makeBitmapRep(width: 1, height: 1).cgImage)
        let payload = try PreviewDragPayload(
            image: NSImage(cgImage: cgImage, size: NSSize(width: 1, height: 1)),
            pngData: PNGDataEncoder.encode(cgImage: cgImage),
            filenamePrefix: "screenshot",
        )

        let item = payload.makeDraggingItem(dragFrame: NSRect(x: 0, y: 0, width: 10, height: 10))

        let provider = try XCTUnwrap(item.item as? NSFilePromiseProvider)
        XCTAssertEqual(payload.operationQueue(for: provider).maxConcurrentOperationCount, 1)
        XCTAssertTrue(try (FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)).isEmpty)
    }

    @MainActor
    func testOperationQueueCanBeRequestedOffMainThread() throws {
        let cgImage = try XCTUnwrap(makeBitmapRep(width: 1, height: 1).cgImage)
        let payload = try PreviewDragPayload(
            image: NSImage(cgImage: cgImage, size: NSSize(width: 1, height: 1)),
            pngData: PNGDataEncoder.encode(cgImage: cgImage),
            filenamePrefix: "screenshot",
        )
        let provider = NSFilePromiseProvider(fileType: "public.png", delegate: payload)
        let payloadBox = UncheckedSendableBox(payload)
        let providerBox = UncheckedSendableBox(provider)
        let completion = expectation(description: "Operation queue returned off the main thread")
        let completionBox = UncheckedSendableBox(completion)

        DispatchQueue.global(qos: .userInitiated).async {
            XCTAssertFalse(Thread.isMainThread)
            let selector = NSSelectorFromString("operationQueueForFilePromiseProvider:")
            let result = payloadBox.value.perform(selector, with: providerBox.value)
            let queue = result?.takeUnretainedValue() as? OperationQueue

            XCTAssertEqual(queue?.maxConcurrentOperationCount, 1)
            completionBox.value.fulfill()
        }

        wait(for: [completion], timeout: 1)
    }

    private func makeBitmapRep(width: Int, height: Int) -> NSBitmapImageRep {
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
        )!
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
