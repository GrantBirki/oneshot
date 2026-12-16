import AppKit
@testable import OneShot
import XCTest

@MainActor
final class AudioPanelTests: XCTestCase {
    func testReadyPanelRequiresExplicitRecordAndShowsTransportByPhase() throws {
        let panel = AudioPanel()
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        let glass = try XCTUnwrap(panel.contentView as? NSGlassEffectView)
        let surface = try XCTUnwrap(glass.contentView)
        let buttons = surface.subviews.compactMap { $0 as? NSButton }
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
        XCTAssertEqual(visible(), ["Pause", "Stop"])
        panel.update(AudioPanelState(phase: .paused))
        XCTAssertEqual(visible(), ["Resume recording", "Stop"])
        panel.update(AudioPanelState(phase: .busy))
        XCTAssertTrue(visible().isEmpty)
        panel.update(review)
        XCTAssertEqual(visible(), ["Play", "Pause", "Stop", "Save selection", "Discard recording"])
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
        XCTAssertEqual(actions, [.record, .retry, .saveAs])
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
        let glass = try XCTUnwrap(panel.contentView as? NSGlassEffectView)
        let waveform = try XCTUnwrap(glass.contentView?.subviews.compactMap { $0 as? AudioWaveform }.first)
        let start = try XCTUnwrap(waveform.subviews.first { $0.accessibilityLabel() == "Trim start" })
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }

        try waveform.mouseDown(with: event(.leftMouseDown, in: waveform, at: waveform.bounds.midX))
        try waveform.mouseUp(with: event(.leftMouseUp, in: waveform, at: waveform.bounds.midX))
        try start.mouseDown(with: event(.leftMouseDown, in: waveform, at: start.frame.midX))
        try start.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: -100))
        try start.mouseDragged(with: event(.leftMouseDragged, in: waveform, at: 500))
        XCTAssertEqual(actions, [.seek(72000), .trim(0 ..< 96000), .trim(95999 ..< 96000)])
        try start.mouseUp(with: event(.leftMouseUp, in: waveform, at: 500))
        XCTAssertNil(waveform.trimFrame)
    }

    func testHoldingAHandleZoomsAtTheCutAndReleasingRestoresTheTimeline() async throws {
        let panel = AudioPanel()
        defer { panel.close() }
        panel.update(review)
        let surface = try XCTUnwrap((panel.contentView as? NSGlassEffectView)?.contentView)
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

    private func event(_ type: NSEvent.EventType, in waveform: AudioWaveform, at position: CGFloat) throws -> NSEvent {
        let window = try XCTUnwrap(waveform.window)
        let point = waveform.convert(NSPoint(x: position, y: waveform.bounds.midY), to: nil)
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
