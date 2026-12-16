import AppKit

/// Drag the time readout to export a file. Dragging on the waveform always scrubs.
final class AudioFileGrip: NSView, NSDraggingSource {
    var makeDragItem: ((NSRect) -> NSDraggingItem?)?
    private var origin: NSPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag to export the selected audio as a WAV"
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Drag audio file")
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        for column in [9, 13] {
            for row in [11, 15, 19] {
                NSBezierPath(ovalIn: NSRect(x: column, y: row, width: 2, height: 2)).fill()
            }
        }
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        origin = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let origin, hypot(point.x - origin.x, point.y - origin.y) >= 4 else { return }
        let here = convert(point, from: nil)
        let icon = NSRect(x: here.x - 20, y: here.y - 20, width: 40, height: 40)
        self.origin = nil
        guard let item = makeDragItem?(icon) else { return }
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
