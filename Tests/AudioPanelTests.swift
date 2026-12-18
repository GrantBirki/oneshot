import AppKit
@testable import OneShot
import SwiftUI
import XCTest

@MainActor
final class AudioPanelTests: XCTestCase {
    func testReadyPanelRequiresExplicitRecordAndShowsTransportByPhase() throws {
        let panel = AudioPanel()
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        let surface = try XCTUnwrap(panel.contentView)
        let buttons = surface.subviews.compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }
        func visible() -> Set<String> {
            Set(buttons.filter { !$0.isHidden }.compactMap { $0.accessibilityLabel() })
        }

        panel.update(AudioPanelState())
        let record = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Record system audio" })
        XCTAssertEqual(visible(), ["Record system audio", "Close"])
        XCTAssertEqual(record.contentTintColor, .systemRed)
        XCTAssertTrue(actions.isEmpty)
        record.performClick(nil)
        XCTAssertEqual(actions, [.record])
        panel.update(AudioPanelState(phase: .recording))
        XCTAssertEqual(visible(), ["Pause recording", "Stop recording"])
        panel.update(AudioPanelState(phase: .paused))
        XCTAssertEqual(visible(), ["Resume recording", "Stop recording"])
        panel.update(AudioPanelState(phase: .busy))
        XCTAssertTrue(visible().isEmpty)
        panel.update(review)
        XCTAssertEqual(visible(), ["Play selection", "Save selection", "Discard recording"])
        let play = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Play selection" })
        play.performClick(nil)
        var playing = review
        playing.phase = .playing
        panel.update(playing)
        XCTAssertEqual(visible(), ["Pause playback", "Save selection", "Discard recording"])
        XCTAssertEqual(play.accessibilityLabel(), "Pause playback")
        play.performClick(nil)
        var failure = review
        failure.saveFailed = true
        failure.message = "Please choose another folder."
        panel.update(failure)
        for title in ["Retry", "Save As…"] {
            let button = try XCTUnwrap(buttons.first { $0.title == title })
            XCTAssertFalse(button.isHidden)
            XCTAssertTrue(surface.bounds.contains(button.frame))
            button.performClick(nil)
        }
        XCTAssertEqual(actions, [.record, .play, .pausePlayback, .retry, .saveAs])
    }

    func testCanCancelPermissionAndReviewOrDiscardAnInterruptedTake() throws {
        let panel = AudioPanel()
        let buttons = try XCTUnwrap(panel.contentView).subviews.compactMap { $0 as? NSButton }
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        panel.update(AudioPanelState(phase: .starting))
        let close = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Close" })
        XCTAssertFalse(close.isHidden)
        close.performClick(nil)

        let discard = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Discard recording" })
        for phase in [AudioPanelState.Phase.interrupted, .readFailed, .cleanupFailed] {
            panel.update(AudioPanelState(phase: phase, message: "An unfinished recording"))
            let title = phase == .interrupted ? "Review" : "Retry"
            let retry = try XCTUnwrap(buttons.first { $0.title == title })
            XCTAssertFalse(retry.isHidden)
            XCTAssertEqual(discard.isHidden, phase == .cleanupFailed)
            XCTAssertFalse(buttons.contains { $0.title == "Save As…" && !$0.isHidden })
            retry.performClick(nil)
        }
        XCTAssertEqual(actions, [.close, .retry, .retry, .retry])
    }

    func testRecordButtonStaysInPlaceAndStopsActiveOrPausedRecording() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        let surface = try XCTUnwrap(panel.contentView)
        let record = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "Record system audio"
        })
        let frame = record.frame
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }

        panel.update(AudioPanelState(phase: .starting))
        XCTAssertFalse(record.isHidden)
        XCTAssertFalse(record.isEnabled)
        record.performClick(nil)
        XCTAssertTrue(actions.isEmpty)
        for phase in [AudioPanelState.Phase.recording, .paused] {
            panel.update(AudioPanelState(phase: phase))
            XCTAssertEqual(record.frame, frame)
            XCTAssertEqual(record.accessibilityLabel(), "Stop recording")
            record.performClick(nil)
        }
        XCTAssertEqual(actions, [.stop, .stop])
        panel.update(review)
        XCTAssertTrue(record.isHidden)
    }

    func testPanelTransparencyUpdatesInPlaceDuringReview() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.audioPanelTransparency = 0.6
        let panel = AudioPanel(transparency: settings.$audioPanelTransparency)
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap(panel.contentView)
        let glass = try XCTUnwrap(surface.subviews.first as? NSHostingView<AudioPanelBackground>)
        let waveform = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioWaveform }.first)
        XCTAssertEqual(glass.rootView.transparency, 0.6)
        for amount in [0.0, 0.35, 1.0] {
            settings.audioPanelTransparency = amount
            panel.resignKey()
            XCTAssertEqual(glass.rootView.transparency, amount)
            XCTAssertEqual(glass.frame, surface.bounds)
            XCTAssertEqual(glass.alphaValue, 1)
            XCTAssertEqual(surface.alphaValue, 1)
            XCTAssertEqual(waveform.alphaValue, 1)
            XCTAssertEqual(waveform.state.selection, review.selection)
        }
    }

    func testTrimHandlesAdjustByTenMillisecondsOrIndividualFrames() throws {
        let waveform = AudioWaveform(frame: NSRect(x: 0, y: 0, width: 332, height: 50))
        waveform.state = review
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        let end = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim end" })
        var actions: [AudioPanelAction] = []
        waveform.onAction = { actions.append($0) }
        XCTAssertEqual(start.accessibilityRole(), .slider)
        XCTAssertTrue(start.accessibilityPerformIncrement())
        XCTAssertTrue(end.accessibilityPerformDecrement())
        let right = try String(XCTUnwrap(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)))
        let fine = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
            windowNumber: 0, context: nil, characters: right, charactersIgnoringModifiers: right,
            isARepeat: false, keyCode: 124,
        ))
        start.keyDown(with: fine)
        XCTAssertEqual(actions, [.trim(48480 ..< 96000), .trim(48000 ..< 95520), .trim(48001 ..< 96000)])
        waveform.state.selection = 0 ..< 1
        actions.removeAll()
        start.keyDown(with: fine)
        _ = end.accessibilityPerformDecrement()
        XCTAssertTrue(actions.isEmpty)
        XCTAssertLessThanOrEqual(start.frame.maxX, end.frame.minX)
    }

    func testWaveformClickSeeksAndDragTrimsWithinBounds() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let waveform = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? AudioWaveform }.first)
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }

        try waveform.mouseDown(with: event(.leftMouseDown, in: waveform, at: waveform.bounds.midX))
        try waveform.mouseUp(with: event(.leftMouseUp, in: waveform, at: waveform.bounds.midX))
        try start.mouseDown(with: event(.leftMouseDown, in: waveform, at: start.frame.midX))
        try start.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: -100))
        try start.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: 500))
        XCTAssertEqual(actions, [.scrub(72000), .seek(72000), .trim(0 ..< 96000), .trim(95999 ..< 96000)])
        try start.mouseUp(with: event(.leftMouseUp, in: waveform, at: 500))
        XCTAssertNil(waveform.trimFrame)
    }

    func testScrubbingTracksThePointerInsideTheSelectionAndCommitsAtRelease() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap(panel.contentView)
        let waveform = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioWaveform }.first)
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }

        let center = waveform.bounds.midX
        try waveform.mouseDown(with: event(.leftMouseDown, in: waveform, at: center))
        XCTAssertEqual(waveform.scrubFrame, 72000)
        try waveform.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: -10))
        XCTAssertEqual(waveform.scrubFrame, review.selection.lowerBound)
        try waveform.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: -20))
        try waveform.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: 500))
        XCTAssertEqual(waveform.scrubFrame, review.selection.upperBound - 1)
        try waveform.mouseUp(with: event(.leftMouseUp, in: waveform, at: center + 10))
        XCTAssertNil(waveform.scrubFrame)
        XCTAssertEqual(actions, [.scrub(72000), .scrub(48000), .scrub(95999), .seek(waveform.frame(at: center + 10))])
    }

    func testReviewHasNoFileDragSourceAndSavesWithTheCheckmark() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap(panel.contentView)
        let timer = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
        XCTAssertEqual(timer.stringValue, review.timeLabel)
        XCTAssertFalse(timer.isSelectable)
        for view in surface.subviews where !view.isHidden && view is NSDraggingSource {
            XCTAssertNil(view.hitTest(NSPoint(x: view.frame.midX, y: view.frame.midY)))
        }

        let save = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "Save selection"
        })
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        save.performClick(nil)
        XCTAssertEqual(actions, [.save])
    }

    func testLeavingReviewCancelsTheScrubBeforeMouseUp() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap(panel.contentView)
        let waveform = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioWaveform }.first)
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }

        try waveform.mouseDown(with: event(.leftMouseDown, in: waveform, at: waveform.bounds.midX))
        panel.update(AudioPanelState(phase: .busy))
        XCTAssertNil(waveform.scrubFrame)
        XCTAssertTrue(waveform.subviews.allSatisfy(\.isHidden))
        try waveform.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: 200))
        try waveform.mouseUp(with: event(.leftMouseUp, in: waveform, at: 200))
        XCTAssertEqual(actions, [.scrub(72000)])
    }

    func testHoldToScrubKeepsThePointerAnchoredAndRestoresTheOverview() async throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap(panel.contentView)
        let waveform = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioWaveform }.first)
        let center = waveform.bounds.midX
        let fineFrame = waveform.frame(at: center + 2)
        let coarseFrame = waveform.frame(at: center + 10)
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        try waveform.mouseDown(with: event(.leftMouseDown, in: waveform, at: center))
        for _ in 0 ..< 100 {
            if waveform.frame(at: center + 10) == fineFrame {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(waveform.frame(at: center), 72000)
        try waveform.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: center + 10))
        try waveform.mouseUp(with: event(.leftMouseUp, in: waveform, at: center + 10))
        XCTAssertEqual(actions, [.scrub(72000), .scrub(fineFrame), .seek(fineFrame)])
        XCTAssertEqual(waveform.frame(at: center + 10), coarseFrame)
    }

    func testHoldingAHandleZoomsAtTheCutAndReleasingRestoresTheTimeline() async throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap(panel.contentView)
        let waveform = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioWaveform }.first)
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        let timer = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        let cut = start.frame.maxX
        let grab = start.frame.minX + 1
        let fineFrame = waveform.frame(at: cut + 2)

        try start.mouseDown(with: event(.leftMouseDown, in: waveform, at: grab))
        XCTAssertEqual(timer.stringValue, "0:01.000")
        for _ in 0 ..< 100 {
            if waveform.frame(at: cut + 10) == fineFrame {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(start.frame.maxX, cut, accuracy: 0.001)
        XCTAssertEqual(waveform.frame(at: cut), review.selection.lowerBound)
        XCTAssertTrue(actions.isEmpty)
        try start.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: grab + 10))
        try start.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: -500))
        XCTAssertEqual(actions, [.trim(fineFrame ..< 96000), .trim(0 ..< 96000)])
        try start.mouseUp(with: event(.leftMouseUp, in: waveform, at: -500))
        XCTAssertEqual(timer.stringValue, review.timeLabel)
        XCTAssertEqual(waveform.frame(at: cut + 2), fineFrame)
        XCTAssertEqual(waveform.frame(at: waveform.bounds.maxX), review.totalFrames)
    }

    private func event(_ type: NSEvent.EventType, in view: NSView, at position: CGFloat) throws -> NSEvent {
        let window = try XCTUnwrap(view.window)
        let point = view.convert(NSPoint(x: position, y: view.bounds.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1,
        ))
    }

    private var review: AudioPanelState {
        AudioPanelState(
            phase: .review, peaks: [0.1, 0.6, 0.2], sampleRate: 48000, totalFrames: 144_000,
            selection: 48000 ..< 96000, playhead: 48000,
        )
    }
}

extension AudioPanelTests {
    func testSpaceRequiresExplicitRecordingAndIgnoresAnActiveGesture() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        let surface = try XCTUnwrap(panel.contentView)
        let waveform = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioWaveform }.first)
        let space = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: false, keyCode: KeyboardKeyCode.space,
        ))
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        panel.update(AudioPanelState(source: .both))
        panel.keyDown(with: space)
        XCTAssertTrue(actions.isEmpty)
        for phase in [AudioPanelState.Phase.starting, .recording, .paused, .busy, .review, .playing] {
            var state = review
            state.phase = phase
            panel.update(state)
            panel.keyDown(with: space)
        }
        XCTAssertEqual(actions, [.pause, .resume, .play, .pausePlayback])
        panel.update(review)
        let handle = try XCTUnwrap(waveform.subviews.first)
        try handle.mouseDown(with: event(.leftMouseDown, in: waveform, at: handle.frame.midX))
        panel.keyDown(with: space)
        try handle.mouseUp(with: event(.leftMouseUp, in: waveform, at: handle.frame.midX))
        try waveform.mouseDown(with: event(.leftMouseDown, in: waveform, at: waveform.bounds.midX))
        panel.keyDown(with: space)
        panel.resignKey()
        XCTAssertEqual(actions, [.pause, .resume, .play, .pausePlayback, .scrub(72000), .cancelScrub])
    }

    func testVeryShortTrimShowsFramesInsteadOfZeroSeconds() {
        var state = review
        state.selection = 0 ..< 1
        XCTAssertEqual(state.timeLabel, "1 frame")
        state.selection = 0 ..< 64
        XCTAssertEqual(state.timeLabel, "64 frames")
    }
}
