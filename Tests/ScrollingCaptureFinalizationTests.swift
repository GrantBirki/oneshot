import CoreGraphics
import Dispatch
import ImageIO
@testable import OneShot
import XCTest

@MainActor
final class ScrollingCaptureFinalizationTests: XCTestCase {
    func testQuittingDuringScrollingSavesTheFinalScreenshot() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.autoCopyToClipboard = false
        settings.shutterSoundEnabled = false
        settings.previewEnabled = false
        settings.saveLocationOption = .custom
        XCTAssertTrue(settings.selectCustomFolder(directory.path))

        let session = ScrollingCaptureSession { _ in makeFinalizationFrame() }
        let manager = CaptureManager(settings: settings, scrollingCaptureSession: session)
        XCTAssertTrue(manager.startScrollingSession(rect: CGRect(x: 0, y: 0, width: 4, height: 4)))
        XCTAssertTrue(manager.hasPendingTerminationWork)
        let ready = await manager.prepareForTermination()
        XCTAssertTrue(ready)
        XCTAssertFalse(manager.hasPendingTerminationWork)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let saved = try XCTUnwrap(files.first { $0.pathExtension == "png" })
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(saved as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.height, 4)
    }

    func testQuittingWithDiscardPolicyAndSuccessfulCopyNeverSaves() async throws {
        let fixture = try PreviewQuitFixture { _, _ in }
        defer { fixture.cleanUp() }
        let manager = fixture.manager
        XCTAssertTrue(manager.startScrollingSession(rect: fixture.rect))
        let ready = await manager.prepareForTermination { _ in
            XCTFail("A successful copy needs no warning")
            return false
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(try fixture.files().isEmpty)
        // Audio cleanup can still cancel quitting. Keep the original output policy on the next attempt.
        manager.cancelTermination()
        fixture.settings.previewAutoDismissBehavior = .saveToDisk
        let retry = await manager.prepareForTermination { _ in false }
        XCTAssertTrue(retry)
        XCTAssertTrue(try fixture.files().isEmpty)
    }

    func testFailedCopyBlocksTimeoutReplacementAndUnconfirmedQuit() async throws {
        for failure in [ClipboardError.changed, .writeFailed] {
            let fixture = try PreviewQuitFixture { _, _ in throw failure }
            defer { fixture.cleanUp() }
            fixture.settings.saveDelaySeconds = 0
            let manager = fixture.manager
            XCTAssertTrue(manager.startScrollingSession(rect: fixture.rect))
            let ready = await manager.prepareForTermination { reason in
                XCTAssertEqual(reason, failure.localizedDescription)
                return false
            }
            XCTAssertFalse(ready)
            let canReplace = await manager.preparePreviewForCapture()
            XCTAssertFalse(canReplace)
            XCTAssertTrue(manager.hasPendingTerminationWork)
            let confirmed = await manager.prepareForTermination { _ in true }
            XCTAssertTrue(confirmed)
            XCTAssertTrue(try fixture.files().isEmpty)
        }
    }

    func testCancelledQuitDoesNotBypassSavingANewCapture() async throws {
        let fixture = try PreviewQuitFixture { _, _ in XCTFail("Copy disabled") }
        defer { fixture.cleanUp() }
        fixture.settings.autoCopyToClipboard = false
        let manager = fixture.manager
        XCTAssertTrue(manager.startScrollingSession(rect: fixture.rect))
        let cancelled = await manager.prepareForTermination { _ in false }
        XCTAssertFalse(cancelled)
        XCTAssertTrue(try fixture.files().isEmpty)

        // A new selection hides the old preview. Cancelling quit must bring it back.
        let suspended = await manager.preparePreviewForCapture()
        XCTAssertTrue(suspended)
        let cancelledAgain = await manager.prepareForTermination { _ in false }
        XCTAssertFalse(cancelledAgain)
        fixture.settings.previewAutoDismissBehavior = .saveToDisk
        let canReplace = await manager.preparePreviewForCapture()
        XCTAssertTrue(canReplace)
        XCTAssertTrue(manager.startScrollingSession(rect: fixture.rect))
        let ready = await manager.prepareForTermination { _ in
            XCTFail("The new capture should save normally")
            return false
        }
        XCTAssertTrue(ready)
        XCTAssertEqual(try fixture.files().count, 1)
    }

    func testCancellationOverridesSizeLimitDuringFinalization() async {
        await assertFinalizationResult(verticalOffset: 2, expectedReason: .cancelled) { $0.cancel() }
    }

    func testCancellationOverridesCaptureFailureDuringFinalization() async {
        await assertFinalizationResult(verticalOffset: nil, expectedReason: .cancelled) { $0.cancel() }
    }

    func testStopPreservesSizeLimitDuringFinalization() async {
        await assertFinalizationResult(verticalOffset: 2, expectedReason: .limitReached) { $0.stop() }
    }

    func testStopPreservesCaptureFailureDuringFinalization() async {
        await assertFinalizationResult(verticalOffset: nil, expectedReason: .captureFailed) { $0.stop() }
    }

    private func assertFinalizationResult(
        verticalOffset: CGFloat?,
        expectedReason: ScrollingCompletionReason,
        action: (ScrollingCaptureSession) -> Void,
    ) async {
        let finalizationStarted = expectation(description: "Final composition reached")
        let finished = expectation(description: "Late request resolved")
        let resumeFinalization = DispatchSemaphore(value: 0)
        defer { resumeFinalization.signal() }
        let calculator = FinalizationOffsetCalculator(
            vertical: verticalOffset,
            started: finalizationStarted,
            resume: resumeFinalization,
        )
        let stitcher = ScrollingStitcher(offsetCalculator: calculator, maxPixelCount: 20)
        let session = ScrollingCaptureSession(
            maximumConsecutiveFailures: 1,
            stitcher: stitcher,
            clock: ScrollingSessionClock(
                now: { ContinuousClock.now },
                sleep: { _ in await Task.yield() },
            ),
        ) { _ in makeFinalizationFrame() }

        session.start(rect: CGRect(x: 0, y: 0, width: 4, height: 4)) { result in
            XCTAssertEqual(result.reason, expectedReason)
            XCTAssertEqual(result.image?.height, 4)
            finished.fulfill()
        }

        await fulfillment(of: [finalizationStarted], timeout: 2)
        action(session)
        resumeFinalization.signal()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertFalse(session.isActive)
    }
}

/// Mutable calculator state stays on the stitcher actor; the expectation and semaphore are thread-safe.
private struct FinalizationOffsetCalculator: @unchecked Sendable, ScrollingOffsetCalculating {
    let vertical: CGFloat?
    let started: XCTestExpectation
    let resume: DispatchSemaphore
    private var didCalculateOffset = false

    init(vertical: CGFloat?, started: XCTestExpectation, resume: DispatchSemaphore) {
        self.vertical = vertical
        self.started = started
        self.resume = resume
    }

    mutating func offset(from _: CGImage, to _: CGImage) -> ScrollingOffset? {
        didCalculateOffset = true
        return vertical.map { ScrollingOffset(horizontal: 0, vertical: $0) }
    }

    mutating func reset() {
        // Only finish() resets after registration; initial session/frame resets stay unblocked.
        guard didCalculateOffset else { return }
        didCalculateOffset = false
        started.fulfill()
        XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
    }
}

private func makeFinalizationFrame() -> CGImage {
    CGContext(
        data: nil,
        width: 4,
        height: 4,
        bitsPerComponent: 8,
        bytesPerRow: 4 * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    )!.makeImage()!
}

@MainActor
private struct PreviewQuitFixture {
    let suite = UUID().uuidString
    let rect = CGRect(x: 0, y: 0, width: 4, height: 4)
    let directory: URL
    let settings: SettingsStore
    let manager: CaptureManager

    init(copy: @escaping OutputCoordinator.ClipboardCopy) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        settings = try SettingsStore(defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.autoCopyToClipboard = true
        settings.shutterSoundEnabled = false
        settings.previewAutoDismissBehavior = .discard
        settings.previewReplacementBehavior = .discard
        settings.saveLocationOption = .custom
        XCTAssertTrue(settings.selectCustomFolder(directory.path))
        manager = CaptureManager(
            settings: settings,
            scrollingCaptureSession: ScrollingCaptureSession { _ in makeFinalizationFrame() },
            outputCoordinator: OutputCoordinator(settings: settings, clipboardCopy: copy),
        )
    }

    func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
    }

    func cleanUp() {
        manager.cleanup()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}
