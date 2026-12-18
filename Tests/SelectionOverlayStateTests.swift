import AppKit
import CoreGraphics
@testable import OneShot
import XCTest

final class SelectionOverlayStateTests: XCTestCase {
    func testSelectionSizeTextRoundsAndFormats() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
        )
        state.start = CGPoint(x: 10.2, y: 20.6)
        state.current = CGPoint(x: 30.6, y: 50.2)

        XCTAssertEqual(state.selectionSizeText, "21 x 31 px")
    }

    func testSelectionSizeTextHandlesReverseDrag() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
        )
        state.start = CGPoint(x: 80, y: 120)
        state.current = CGPoint(x: 30, y: 50)

        XCTAssertEqual(state.selectionSizeText, "50 x 70 px")
    }

    func testSelectionFollowsHighestIntersectedScaleAndPreservesRetinaEdges() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
            displays: [
                (CGRect(x: -100, y: 0, width: 100, height: 100), 1),
                (CGRect(x: 0, y: 0, width: 100, height: 100), 2),
            ],
        )
        state.start = CGPoint(x: 1.5, y: 2.5)
        state.current = CGPoint(x: 41.5, y: 32.5)
        XCTAssertEqual(state.rect, CGRect(x: 1.5, y: 2.5, width: 40, height: 30))
        XCTAssertEqual(state.selectionSizeText, "80 x 60 px")

        state.current = CGPoint(x: -10.25, y: 32.5)
        XCTAssertEqual(state.rect?.minX, -10.5)
        XCTAssertEqual(state.selectionSizeText, "24 x 60 px")

        state.start = CGPoint(x: 0, y: 2)
        XCTAssertEqual(state.selectionSizeText, "11 x 31 px")
    }

    func testSelectionSizeTextNilWithoutPoints() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
        )

        XCTAssertNil(state.selectionSizeText)
        state.start = CGPoint(x: 10, y: 10)
        XCTAssertNil(state.selectionSizeText)
        state.start = nil
        state.current = CGPoint(x: 10, y: 10)
        XCTAssertNil(state.selectionSizeText)
    }

    func testSelectionSizeTextHiddenWhenDisabled() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: false,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
        )
        state.start = CGPoint(x: 10, y: 20)
        state.current = CGPoint(x: 30, y: 50)

        XCTAssertNil(state.selectionSizeText)
    }

    func testRectCalculatesBoundsFromStartAndCurrent() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
        )
        state.start = CGPoint(x: 80, y: 20)
        state.current = CGPoint(x: 30, y: 70)

        XCTAssertEqual(state.rect, CGRect(x: 30, y: 20, width: 50, height: 50))
    }

    func testRectAllowsZeroSizedSelection() {
        let state = SelectionOverlayState(
            showSelectionCoordinates: true,
            dimmingMode: .fullScreen,
            selectionDimmingColor: .black,
        )
        state.start = CGPoint(x: 10, y: 10)
        state.current = CGPoint(x: 10, y: 10)

        XCTAssertEqual(state.rect, CGRect(x: 10, y: 10, width: 0, height: 0))
    }
}
