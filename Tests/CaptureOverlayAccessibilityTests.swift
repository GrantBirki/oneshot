import AppKit
@testable import OneShot
import XCTest

@MainActor
final class CaptureOverlayAccessibilityTests: XCTestCase {
    func testSelectionOverlayExposesAccessibleInstructionsAndSelectionSize() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .systemBlue,
        )
        let view = SelectionOverlayView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), state: state)

        XCTAssertEqual(view.accessibilityRole(), .group)
        XCTAssertEqual(view.accessibilityLabel(), "Screenshot selection area")
        XCTAssertEqual(view.accessibilityHelp(), "Drag to select an area. Press Escape to cancel.")
        XCTAssertEqual(view.accessibilityValue() as? String, "No selection")

        state.start = CGPoint(x: 10, y: 10)
        state.current = CGPoint(x: 110, y: 60)
        view.updateOverlay()

        XCTAssertEqual(view.accessibilityValue() as? String, "100 x 50 px")
    }

    func testWindowCaptureOverlayExposesAccessibleInstructions() {
        let view = WindowCaptureOverlayView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))

        XCTAssertEqual(view.accessibilityRole(), .group)
        XCTAssertEqual(view.accessibilityLabel(), "Window capture overlay")
        XCTAssertEqual(
            view.accessibilityHelp(),
            "Move the pointer over a window and click or press Return to capture it. Press Escape to cancel.",
        )
        XCTAssertEqual(view.accessibilityValue() as? String, "No window selected")
    }

    func testWindowInfoUsesOwnerAndTitleForAccessibility() {
        let info = WindowInfo(
            id: 42,
            ownerPID: 7,
            isSelectable: true,
            bounds: CGRect(x: 10, y: 20, width: 100, height: 80),
            passThroughFrame: nil,
            ownerName: "Example App",
            title: "Example Document",
        )

        XCTAssertEqual(info.accessibilityName, "Example App: Example Document")
    }

    private let display = CGRect(x: 0, y: 0, width: 200, height: 120)

    private func record(_ id: CGWindowID, layer: Int = 0, alpha: CGFloat = 1, pid: pid_t = -1) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: display.dictionaryRepresentation,
        ]
    }

    func testWindowHitTestingStopsAtTheFirstVisibleWindow() {
        let back = record(2)
        let point = CGPoint(x: display.midX, y: display.midY)
        func hit(_ front: [String: Any]) -> CGWindowID? {
            let windows = WindowInfoProvider.windows(
                from: [front, back],
                screens: [(display, display)],
                excludingPickerIDs: [3],
            )
            return WindowInfoProvider.window(at: point, in: windows)?.id
        }

        XCTAssertEqual(hit(record(1)), 1)
        XCTAssertNil(hit(record(1, layer: 3)))
        XCTAssertNil(hit(record(1, layer: 8, alpha: 0.5)))
        XCTAssertEqual(hit(record(1, layer: 3, alpha: 0)), 2)
        XCTAssertNil(hit(record(1, pid: getpid())))
        XCTAssertNil(hit(record(1, layer: 1000, pid: getpid())))
        XCTAssertEqual(hit(record(3, layer: 1000, pid: getpid())), 2)
        XCTAssertNil(hit(record(3, layer: 1000)))
    }

    func testSystemTrackingWindowsPassThroughOnlyInsideTheUsableDisplayArea() {
        let dock = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
        let menu = "/System/Library/CoreServices/MenuBarAgent.app/Contents/MacOS/MenuBarAgent"
        let center = CGPoint(x: display.midX, y: display.midY)
        func hit(_ front: [String: Any], path: String, at point: CGPoint) -> CGWindowID? {
            let windows = WindowInfoProvider.windows(
                from: [front, record(2)],
                screens: [(display, display.insetBy(dx: 0, dy: 10))],
                excludingPickerIDs: [],
                executablePath: { _ in path },
            )
            return WindowInfoProvider.window(at: point, in: windows)?.id
        }

        XCTAssertEqual(hit(record(1, layer: 20), path: dock, at: center), 2)
        XCTAssertEqual(hit(record(1, layer: 26), path: menu, at: center), 2)
        XCTAssertNil(hit(record(1, layer: 20), path: dock, at: CGPoint(x: 100, y: 5)))
        XCTAssertNil(hit(record(1, layer: 26), path: menu, at: CGPoint(x: 100, y: 115)))
        XCTAssertNil(hit(record(1, layer: 20), path: "/Applications/Dock.app/Contents/MacOS/Dock", at: center))
        XCTAssertNil(hit(record(1, layer: 26), path: dock, at: center))
        var panel = record(1, layer: 20)
        panel[kCGWindowBounds as String] = display.insetBy(dx: 20, dy: 20).dictionaryRepresentation
        XCTAssertNil(hit(panel, path: dock, at: center))
    }

    func testWindowClickRequiresTheSameTargetOnHoverPressAndRelease() {
        let bounds = CGRect(x: 100, y: 100, width: 200, height: 120)
        let front = windowInfo(id: 1, ownerPID: 7, bounds: bounds)
        let back = windowInfo(id: 2, ownerPID: 8, bounds: bounds)
        let panel = windowInfo(id: 3, ownerPID: 9, bounds: bounds, isSelectable: false)
        let window = OverlayWindow(contentRect: bounds)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: 100, y: 60),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1,
            )!
        }

        func click(_ hover: [WindowInfo], press: [WindowInfo], release: [WindowInfo]) -> WindowInfo? {
            var snapshots = [press, release].makeIterator()
            let view = WindowCaptureOverlayView(frame: CGRect(origin: .zero, size: bounds.size), windowInfos: hover) {
                snapshots.next() ?? []
            }
            window.contentView = view
            var selected: WindowInfo?
            var canceled = false
            view.onSelection = { selected = $0 }
            view.onCancel = { canceled = true }
            view.mouseMoved(with: event(.mouseMoved))
            view.mouseDown(with: event(.leftMouseDown))
            view.mouseUp(with: event(.leftMouseUp))
            XCTAssertEqual(canceled, selected == nil)
            return selected
        }

        let visible = [front, back]
        let covered = [panel, front, back]
        XCTAssertEqual(click(visible, press: visible, release: visible), front)
        XCTAssertNil(click(covered, press: covered, release: covered))
        XCTAssertNil(click(visible, press: [back, front], release: visible))
        XCTAssertNil(click(visible, press: visible, release: covered))
        XCTAssertNil(click(visible, press: visible, release: [back]))
    }

    func testWindowKeyboardConfirmationRechecksTheHighlight() {
        let front = windowInfo(id: 1, ownerPID: 7, bounds: .infinite)
        let panel = windowInfo(id: 2, ownerPID: 8, bounds: .infinite, isSelectable: false)
        let replacement = windowInfo(id: 1, ownerPID: 9, bounds: .infinite)
        let renamed = windowInfo(id: 1, ownerPID: 7, bounds: .infinite, title: "New title")
        func confirm(_ hover: [WindowInfo], current: [WindowInfo], key: UInt16) -> WindowInfo? {
            var refreshCount = 0
            let view = WindowCaptureOverlayView(frame: .zero, windowInfos: hover) {
                refreshCount += 1
                return current
            }
            var selected: WindowInfo?
            var canceled = false
            view.onSelection = { selected = $0 }
            view.onCancel = { canceled = true }
            view.updateHighlight(at: .zero)
            view.updateHighlight(at: CGPoint(x: 60, y: 60))
            XCTAssertEqual(refreshCount, 0)
            let expectedLabel = hover.first == front ? "Example App" : "No window selected"
            XCTAssertEqual(view.accessibilityValue() as? String, expectedLabel)
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: key,
            )!
            view.keyDown(with: event)
            XCTAssertEqual(canceled, selected == nil)
            return selected
        }

        XCTAssertEqual(confirm([front], current: [front], key: KeyboardKeyCode.returnKey), front)
        XCTAssertEqual(confirm([front], current: [renamed], key: KeyboardKeyCode.returnKey), front)
        XCTAssertNil(confirm([panel, front], current: [panel, front], key: KeyboardKeyCode.returnKey))
        XCTAssertNil(confirm([front], current: [panel, front], key: KeyboardKeyCode.returnKey))
        XCTAssertNil(confirm([front], current: [replacement], key: KeyboardKeyCode.keypadEnter))
    }

    private func windowInfo(
        id: CGWindowID,
        ownerPID: pid_t,
        bounds: CGRect,
        isSelectable: Bool = true,
        title: String? = nil,
    ) -> WindowInfo {
        WindowInfo(
            id: id,
            ownerPID: ownerPID,
            isSelectable: isSelectable,
            bounds: bounds,
            passThroughFrame: nil,
            ownerName: "Example App",
            title: title,
        )
    }

    func testScrollingOverlayExposesAccessibleRegionAndStopControl() throws {
        let region = ScrollingSelectionOverlayView(
            frame: NSRect(x: 0, y: 0, width: 320, height: 180),
            selectionRect: CGRect(x: 10, y: 20, width: 123.4, height: 56.7),
        )

        XCTAssertEqual(region.accessibilityRole(), .group)
        XCTAssertEqual(region.accessibilityLabel(), "Scrolling capture region")
        XCTAssertEqual(
            region.accessibilityHelp(),
            "This region is being captured while you scroll. Use Stop Scrolling Capture to finish.",
        )
        XCTAssertEqual(region.accessibilityValue() as? String, "123 by 57")

        var didStop = false
        let stopView = StopCaptureButtonView {
            didStop = true
        }
        stopView.frame = NSRect(x: 0, y: 0, width: 112, height: 44)
        stopView.layout()

        let button = try XCTUnwrap(stopView.recursiveSubviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(button.frame, stopView.bounds)
        XCTAssertTrue(button.isBordered)
        XCTAssertEqual(button.bezelStyle, .glass)
        XCTAssertNotNil(stopView.layer?.shadowPath)
        XCTAssertEqual(button.accessibilityLabel(), "Stop scrolling capture")
        XCTAssertEqual(button.accessibilityHelp(), "Finish scrolling capture and create the stitched screenshot.")

        button.performClick(nil)

        XCTAssertTrue(didStop)
    }
}

private extension NSView {
    var recursiveSubviews: [NSView] {
        subviews + subviews.flatMap(\.recursiveSubviews)
    }
}
