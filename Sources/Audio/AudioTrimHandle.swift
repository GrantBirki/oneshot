import AppKit

final class AudioTrimHandle: NSView {
    let isStart: Bool
    private var grabOffset: CGFloat = 0
    private var lastPointerX: CGFloat = 0

    init(isStart: Bool) {
        self.isStart = isStart
        super.init(frame: .zero)
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(isStart ? "Trim start" : "Trim end")
        toolTip = "Drag to trim. Hold to zoom in."
        setAccessibilityHelp("Use arrows to trim by 10 milliseconds or Option and an arrow for one sample.")
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func draw(_: NSRect) {
        NSColor.systemYellow.setFill()
        drawFocusRingMask()
        NSColor.black.withAlphaComponent(0.55).setFill()
        let grip = NSRect(x: focusRingMaskBounds.midX - 0.5, y: bounds.midY - 5, width: 1, height: 10)
        NSBezierPath(roundedRect: grip, xRadius: 0.5, yRadius: 0.5).fill()
    }

    override func drawFocusRingMask() {
        let bar = focusRingMaskBounds
        NSBezierPath(roundedRect: bar, xRadius: bar.width / 2, yRadius: bar.width / 2).fill()
    }

    override var focusRingMaskBounds: NSRect {
        let width: CGFloat = 4
        return NSRect(x: isStart ? bounds.maxX - width : 0, y: 2, width: width, height: bounds.height - 4)
    }

    override func mouseDown(with event: NSEvent) {
        guard let waveform = superview as? AudioWaveform, waveform.state.isReviewing,
              !waveform.isInteracting, !waveform.state.selection.isEmpty else { return }
        focusRingType = .none
        window?.makeFirstResponder(self)
        lastPointerX = event.locationInWindow.x
        grabOffset = convert(event.locationInWindow, from: nil).x - (isStart ? bounds.width : 0)
        waveform.beginTrim(self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let waveform = superview as? AudioWaveform, waveform.activeHandle === self else { return }
        updateTrim(at: event.locationInWindow, in: waveform)
    }

    override func mouseUp(with event: NSEvent) {
        guard let waveform = superview as? AudioWaveform, waveform.activeHandle === self else { return }
        updateTrim(at: event.locationInWindow, in: waveform)
        waveform.endGesture()
    }

    private func updateTrim(at point: NSPoint, in waveform: AudioWaveform) {
        guard point.x != lastPointerX else { return }
        lastPointerX = point.x
        let position = waveform.convert(point, from: nil).x - grabOffset
        move(to: waveform.dragFrame(at: position))
    }

    override func resignFirstResponder() -> Bool {
        focusRingType = .exterior
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        focusRingType = .exterior
        switch event.specialKey {
        case .leftArrow, .rightArrow:
            nudge(forward: event.specialKey == .rightArrow, fine: event.modifierFlags.contains(.option))
        case .tab, .backTab:
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        nudge(forward: true)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        nudge(forward: false)
        return true
    }

    private func nudge(forward: Bool, fine: Bool = false) {
        guard let waveform = superview as? AudioWaveform, !waveform.isInteracting else { return }
        let state = waveform.state
        let step = fine ? 1 : max(1, Int64((state.sampleRate * 0.01).rounded()))
        let current = isStart ? state.selection.lowerBound : state.selection.upperBound
        move(to: current + (forward ? step : -step))
    }

    private func move(to frame: Int64) {
        guard let waveform = superview as? AudioWaveform, waveform.state.isReviewing else { return }
        let selection = waveform.state.selection
        let lower = selection.lowerBound
        let upper = selection.upperBound
        let trimmed = isStart
            ? min(max(frame, 0), upper - 1) ..< upper
            : lower ..< max(lower + 1, min(frame, waveform.state.totalFrames))
        if trimmed != selection {
            waveform.onAction?(.trim(trimmed))
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }
}
