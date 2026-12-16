import AppKit
@testable import OneShot
import XCTest

@MainActor
final class AudioSourceTests: XCTestCase {
    func testMenuChangesTheRecordingSourceWithoutStartingCapture() throws {
        let panel = AudioPanel()
        defer { panel.close() }
        let surface = try XCTUnwrap((panel.contentView as? NSGlassEffectView)?.contentView)
        let picker = try XCTUnwrap(surface.subviews.compactMap { $0 as? AudioSourcePicker }.first)
        let menu = try XCTUnwrap(picker.menu)
        var actions: [AudioPanelAction] = []
        panel.onAction = { actions.append($0) }
        picker.menuNeedsUpdate(menu)
        XCTAssertFalse(picker.isHidden)
        XCTAssertEqual(menu.items.dropFirst().map(\.title), ["System Audio", "Microphone", "System + Mic"])
        XCTAssertEqual(menu.items.dropFirst().filter { $0.state == .on }.map(\.title), ["System Audio"])
        menu.performActionForItem(at: 3)
        XCTAssertEqual(actions, [.source(.both, microphoneUID: nil)])
        panel.update(AudioPanelState(source: .both))
        XCTAssertEqual(picker.item(at: 0)?.title, "System + Mic")
        XCTAssertNotNil(picker.item(at: 0)?.image)
        panel.update(AudioPanelState(phase: .recording, source: .both))
        XCTAssertTrue(picker.isHidden)
    }
}
