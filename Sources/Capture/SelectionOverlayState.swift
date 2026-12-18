import AppKit

final class SelectionOverlayState {
    var start: CGPoint?
    var current: CGPoint?
    let showSelectionCoordinates: Bool
    let dimmingMode: SelectionDimmingMode
    let selectionDimmingColor: NSColor

    private let displays: [(frame: CGRect, scale: CGFloat)]

    init(
        showSelectionCoordinates: Bool,
        dimmingMode: SelectionDimmingMode,
        selectionDimmingColor: NSColor,
        displays: [(frame: CGRect, scale: CGFloat)] = [],
    ) {
        self.displays = displays
        self.showSelectionCoordinates = showSelectionCoordinates
        self.dimmingMode = dimmingMode
        self.selectionDimmingColor = selectionDimmingColor
    }

    private var selection: (rect: CGRect, scale: CGFloat)? {
        guard let start, let current else { return nil }
        let raw = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(start.x - current.x),
            height: abs(start.y - current.y),
        )
        let scale = displays.reduce(CGFloat(1)) { scale, display in
            let intersection = raw.intersection(display.frame)
            return intersection.isEmpty ? scale : max(scale, display.scale)
        }
        return (ScreenCaptureCoordinateConverter.pixelAligned(raw, scale: scale), scale)
    }

    var rect: CGRect? {
        selection?.rect
    }

    var selectionSizeText: String? {
        guard showSelectionCoordinates, let selection else { return nil }
        let width = Int((selection.rect.width * selection.scale).rounded())
        let height = Int((selection.rect.height * selection.scale).rounded())
        return "\(width) x \(height) px"
    }
}
