import AppKit
@testable import OneShot
import XCTest

@MainActor
final class AudioWaveformGestureTests: XCTestCase {
    private let waveform = AudioWaveform(frame: NSRect(x: 0, y: 0, width: 332, height: 50))
    private var actions: [AudioPanelAction] = []

    func testGapMarkersAndAccessibleTimesFollowTheWarningAndTrim() throws {
        waveform.state = AudioPanelState(
            phase: .review, sampleRate: 48000, totalFrames: 144_000, selection: 48000 ..< 96000,
            gapWindows: [47520 ..< 48480, 59520 ..< 60480, 83520 ..< 84480, 95520 ..< 96480],
        )
        XCTAssertEqual(Array(waveform.state.selectedGapFrames), [60000, 84000])
        XCTAssertTrue(try XCTUnwrap(waveform.accessibilityHelp()).contains("0.250, 0.750 seconds"))

        waveform.state.phase = .playing
        waveform.state.selection = 59520 ..< 84479
        XCTAssertEqual(Array(waveform.state.selectedGapFrames), [60000])
        XCTAssertTrue(try XCTUnwrap(waveform.accessibilityHelp()).contains("0.010 seconds"))
        XCTAssertNotNil(waveform.state.displayedMessage)
        waveform.state.playbackFailed = true
        XCTAssertTrue(waveform.state.selectedGapFrames.isEmpty)
        waveform.state.playbackFailed = false
        waveform.state.selection = 59521 ..< 84479
        XCTAssertTrue(waveform.state.selectedGapFrames.isEmpty)
        XCTAssertNil(waveform.state.displayedMessage)
        XCTAssertFalse(try XCTUnwrap(waveform.accessibilityHelp()).contains("gap"))
    }

    func testDimmedAudioDoesNotStartAScrub() throws {
        let panel = makePanel()
        defer { panel.close() }
        for outside in [30, 302] {
            try waveform.mouseDown(with: event(.leftMouseDown, at: CGFloat(outside)))
            try waveform.mouseDragged(with: event(.leftMouseDragged, at: waveform.bounds.midX))
            try waveform.mouseUp(with: event(.leftMouseUp, at: waveform.bounds.midX))
        }
        XCTAssertFalse(waveform.isInteracting)
        XCTAssertTrue(actions.isEmpty)
    }

    func testGrabPausesPlaybackAndCancelIgnoresLateTrimEvents() throws {
        let panel = makePanel()
        defer { panel.close() }
        waveform.state.phase = .playing
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        try start.mouseDown(with: event(.leftMouseDown, at: start.frame.midX))
        XCTAssertTrue(waveform.isInteracting)
        XCTAssertEqual(actions, [.pausePlayback])
        _ = start.accessibilityPerformIncrement()
        waveform.cancelInteraction()
        try start.mouseDragged(with: event(.leftMouseDragged, at: waveform.bounds.midX))
        try start.mouseUp(with: event(.leftMouseUp, at: waveform.bounds.midX))
        XCTAssertFalse(waveform.isInteracting)
        XCTAssertEqual(actions, [.pausePlayback])
    }

    func testTrimCommitsReleaseBeyondTheLastDragWithGrabOffset() throws {
        let panel = makePanel()
        defer { panel.close() }
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        let grab = start.frame.minX + 1
        let dragged = waveform.frame(at: start.frame.maxX + 8)
        let released = waveform.frame(at: start.frame.maxX + 12)

        try start.mouseDown(with: event(.leftMouseDown, at: grab))
        try start.mouseDragged(with: event(.leftMouseDragged, at: grab + 8))
        try start.mouseUp(with: event(.leftMouseUp, at: grab + 12))
        XCTAssertEqual(actions, [.trim(dragged ..< 96000), .trim(released ..< 96000)])
        XCTAssertFalse(waveform.isInteracting)
    }

    func testClickAndHoldLeaveTrimUnchangedUntilPointerMoves() async throws {
        let panel = makePanel()
        defer { panel.close() }
        let end = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim end" })
        let grab = end.frame.midX
        let probe = end.frame.minX - 10
        let original = waveform.frame(at: probe)
        try end.mouseDown(with: event(.leftMouseDown, at: grab))
        try end.mouseUp(with: event(.leftMouseUp, at: grab))
        try end.mouseDown(with: event(.leftMouseDown, at: grab))
        for _ in 0 ..< 100 {
            if waveform.frame(at: probe) != original {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(waveform.frame(at: probe), original)
        try end.mouseUp(with: event(.leftMouseUp, at: grab))
        XCTAssertEqual(waveform.frame(at: probe), original)
        XCTAssertTrue(actions.isEmpty)

        try end.mouseDown(with: event(.leftMouseDown, at: grab))
        try end.mouseDragged(with: event(.leftMouseDragged, at: grab - 10))
        try end.mouseUp(with: event(.leftMouseUp, at: grab - 10))
        XCTAssertEqual(actions, [.trim(48000 ..< original)])
    }

    func testCancelScrubSuppressesSeekAndRejectsSimultaneousTrim() throws {
        let panel = makePanel()
        defer { panel.close() }
        let center = waveform.bounds.midX
        try waveform.mouseDown(with: event(.leftMouseDown, at: center))
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        _ = start.accessibilityPerformIncrement()
        waveform.cancelInteraction()
        waveform.cancelInteraction()
        try waveform.mouseUp(with: event(.leftMouseUp, at: center))
        XCTAssertFalse(waveform.isInteracting)
        XCTAssertEqual(actions, [.scrub(72000), .cancelScrub])
    }

    func testMotionDuringZoomFinishesZoomAndKeepsPlayheadInView() async throws {
        let panel = makePanel()
        defer { panel.close() }
        let center = waveform.bounds.midX
        let fineFrame = waveform.frame(at: center + 2)
        let original = waveform.frame(at: center + 10)
        try waveform.mouseDown(with: event(.leftMouseDown, at: center))
        for _ in 0 ..< 100 {
            if waveform.frame(at: center + 10) != original {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try waveform.mouseDragged(with: event(.leftMouseDragged, at: center + 10))
        XCTAssertEqual(waveform.scrubFrame, fineFrame)
        try waveform.mouseDragged(with: event(.leftMouseDragged, at: -500))
        XCTAssertEqual(waveform.frame(at: 0), 48000)
        XCTAssertEqual(waveform.scrubFrame, 48000)
        try waveform.mouseDragged(with: event(.leftMouseDragged, at: 500))
        XCTAssertEqual(waveform.frame(at: waveform.bounds.maxX), 96000)
        XCTAssertEqual(waveform.scrubFrame, 95999)
        try waveform.mouseUp(with: event(.leftMouseUp, at: 500))
        XCTAssertEqual(actions.last, .seek(96000))
        XCTAssertEqual(waveform.frame(at: center + 10), original)
    }

    func testLastSampleAndEndOfSelectionAreDistinct() throws {
        let panel = makePanel()
        defer { panel.close() }
        waveform.state = AudioPanelState(phase: .review, sampleRate: 48000, totalFrames: 4, selection: 0 ..< 4)
        let end = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim end" })
        let inside = end.frame.minX - 1
        try waveform.mouseDown(with: event(.leftMouseDown, at: inside))
        try waveform.mouseUp(with: event(.leftMouseUp, at: inside))
        XCTAssertEqual(actions.last, .seek(3))
        try waveform.mouseDown(with: event(.leftMouseDown, at: waveform.bounds.midX))
        try waveform.mouseDragged(with: event(.leftMouseDragged, at: 500))
        try waveform.mouseUp(with: event(.leftMouseUp, at: 500))
        XCTAssertEqual(actions.last, .seek(4))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: waveform.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = waveform
        waveform.state = AudioPanelState(
            phase: .review, sampleRate: 48000, totalFrames: 144_000, selection: 48000 ..< 96000, playhead: 48000,
        )
        waveform.onAction = { [weak self] in self?.actions.append($0) }
        return panel
    }

    private func event(_ type: NSEvent.EventType, at position: CGFloat) throws -> NSEvent {
        let window = try XCTUnwrap(waveform.window)
        let point = waveform.convert(NSPoint(x: position, y: waveform.bounds.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1,
        ))
    }
}
