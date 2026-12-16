import AppKit

@MainActor
final class AudioWaveform: NSView {
    var onAction: ((AudioPanelAction) -> Void)?
    var onTimeChange: (() -> Void)?
    var state = AudioPanelState() {
        didSet {
            needsDisplay = true
            if state.totalFrames != oldValue.totalFrames || state.peaks != oldValue.peaks {
                reviewBars = nil
            }
            if oldValue.isReviewing, !state.isReviewing {
                endGesture()
            } else if oldValue.isReviewing != state.isReviewing || oldValue.selection != state.selection {
                updateHandles()
            }
        }
    }

    private let start = AudioTrimHandle(isStart: true)
    private let end = AudioTrimHandle(isStart: false)
    private var reviewBars: NSBezierPath?
    private(set) var scrubFrame: Int64?
    private var activeHandle: AudioTrimHandle?
    private var zoomTask: Task<Void, Never>?
    private let zoomWidth: CGFloat = 1 / 5
    private var zoomOrigin: CGFloat = 0
    private var origin: CGFloat = 0
    private var span: CGFloat = 1

    var trimFrame: Int64? {
        guard let activeHandle else { return nil }
        return activeHandle.isStart ? state.selection.lowerBound : state.selection.upperBound
    }

    private var track: NSRect {
        bounds.insetBy(dx: 14, dy: 1)
    }

    private var selectionRect: NSRect {
        let width = end.frame.minX - start.frame.maxX
        return NSRect(x: start.frame.maxX, y: 0, width: width, height: bounds.height).intersection(bounds)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Audio waveform")
        setAccessibilityHelp("Drag to scrub or drag either end to trim. Hold still to zoom in.")
        for handle in [start, end] {
            addSubview(handle)
        }
        updateHandles()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var mouseDownCanMoveWindow: Bool {
        !state.isReviewing
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard state.isReviewing else { return }
        addCursorRect(selectionRect, cursor: .pointingHand)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reviewBars = nil
        updateHandles()
    }

    func frame(at position: CGFloat) -> Int64 {
        let fraction = min(max((position - track.minX) / track.width, 0), 1)
        return Int64(((origin + fraction * span) * CGFloat(state.totalFrames)).rounded())
    }

    private func position(of frame: Int64) -> CGFloat {
        let fraction = CGFloat(frame) / CGFloat(max(state.totalFrames, 1))
        return track.minX + (fraction - origin) / span * track.width
    }

    fileprivate func beginTrim(_ handle: AudioTrimHandle) {
        activeHandle = handle
        needsDisplay = true
        onTimeChange?()
        scheduleZoom()
    }

    private func scheduleZoom() {
        zoomTask?.cancel()
        zoomTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let frame = trimFrame ?? scrubFrame else { return }
            // Keep the grabbed sample under the pointer while the timeline expands around it.
            let anchor = CGFloat(frame) / CGFloat(state.totalFrames)
            let steps = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 9
            for step in 1 ... steps {
                guard !Task.isCancelled else { return }
                let remaining = 1 - CGFloat(step) / CGFloat(steps)
                let width = zoomWidth + (1 - zoomWidth) * remaining * remaining
                zoomOrigin = anchor * (1 - width)
                setViewport(origin: zoomOrigin, width: width)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    fileprivate func dragFrame(at position: CGFloat) -> Int64 {
        if span == 1 {
            scheduleZoom()
        } else {
            zoomTask?.cancel()
            // Dragging past the edge pans the magnified view through the rest of the clip.
            let overflow = position - min(max(position, track.minX), track.maxX)
            let offset = min(max(zoomOrigin + overflow / track.width, 0), 1 - span)
            if offset != origin {
                setViewport(origin: offset, width: span)
            }
        }
        return frame(at: position)
    }

    fileprivate func endGesture() {
        zoomTask?.cancel()
        activeHandle = nil
        scrubFrame = nil
        if !state.isReviewing || span != 1 {
            setViewport(origin: 0, width: 1)
        }
        needsDisplay = true
        onTimeChange?()
    }

    private func setViewport(origin: CGFloat, width: CGFloat) {
        self.origin = origin
        span = width
        reviewBars = nil
        updateHandles()
        needsDisplay = true
    }

    private func updateHandles() {
        defer { window?.invalidateCursorRects(for: self) }
        for handle in [start, end] {
            guard state.isReviewing else {
                handle.isHidden = true
                continue
            }
            let value = handle.isStart ? state.selection.lowerBound : state.selection.upperBound
            let offset: CGFloat = handle.isStart ? 14 : 0
            handle.frame = NSRect(x: position(of: value) - offset, y: 0, width: 14, height: bounds.height)
            handle.isHidden = handle !== activeHandle && !bounds.intersects(handle.frame)
            handle.setAccessibilityValue(value)
            handle.setAccessibilityMinValue(handle.isStart ? 0 : state.selection.lowerBound + 1)
            handle.setAccessibilityMaxValue(handle.isStart ? state.selection.upperBound - 1 : state.totalFrames)
            handle.setAccessibilityValueDescription(
                String(format: "%.5f seconds, frame %lld", Double(value) / state.sampleRate, value),
            )
        }
    }

    override func draw(_: NSRect) {
        guard !state.peaks.isEmpty else {
            NSColor.tertiaryLabelColor.setFill()
            for offset in stride(from: 1.0, to: bounds.width, by: 3) {
                NSBezierPath(ovalIn: NSRect(x: offset, y: bounds.midY - 1, width: 2, height: 2)).fill()
            }
            return
        }
        guard state.isReviewing else {
            NSColor.labelColor.setFill()
            makeBars().fill()
            return
        }

        // Scrubbing and playback move the cursor over the same waveform.
        let bars = reviewBars ?? makeBars()
        reviewBars = bars
        NSColor.tertiaryLabelColor.setFill()
        bars.fill()
        NSGraphicsContext.saveGraphicsState()
        selectionRect.clip()
        NSColor.labelColor.setFill()
        bars.fill()
        NSGraphicsContext.restoreGraphicsState()
        if activeHandle == nil {
            drawPlayhead()
        }
    }

    private func makeBars() -> NSBezierPath {
        let path = NSBezierPath()
        let review = state.isReviewing
        let area = review ? track : bounds
        let bars = max(1, Int(area.width / 3))
        let peaks = state.peaks
        let count = review ? bars : min(bars, peaks.count)
        for index in 0 ..< count {
            let peak = review ? peakForBar(index, of: bars) : peaks[peaks.count - count + index]
            let height = max(2, (area.height - 8) * CGFloat(min(1, peak).squareRoot()))
            let center = area.minX + (CGFloat(index) + 0.5) * area.width / CGFloat(bars)
            let rect = NSRect(x: center - 1, y: area.midY - height / 2, width: 2, height: height)
            path.appendRoundedRect(rect, xRadius: 1, yRadius: 1)
        }
        return path
    }

    private func drawPlayhead() {
        let playhead = position(of: scrubFrame ?? state.playhead)
        guard scrubFrame != nil || (playhead > start.frame.maxX + 2 && playhead < end.frame.minX - 2) else { return }
        let width: CGFloat = scrubFrame == nil ? 1 : 2
        let marker = NSRect(x: playhead - width / 2, y: 1, width: width, height: bounds.height - 2)
        NSColor.windowBackgroundColor.withAlphaComponent(0.8).setFill()
        marker.insetBy(dx: -1, dy: 0).fill()
        NSColor.labelColor.setFill()
        marker.fill()
        NSBezierPath(ovalIn: NSRect(x: playhead - 2.5, y: bounds.maxY - 5, width: 5, height: 5)).fill()
    }

    private func peakForBar(_ index: Int, of bars: Int) -> Float {
        // Only the last cached peak can contain a partial group of frames.
        let frames = CGFloat(state.totalFrames)
        let groups = frames / ceil(frames / CGFloat(state.peaks.count))
        let lower = Int((origin + span * CGFloat(index) / CGFloat(bars)) * groups)
        let upper = Int(ceil((origin + span * CGFloat(index + 1) / CGFloat(bars)) * groups))
        return state.peaks[lower ..< min(upper, state.peaks.count)].max() ?? 0
    }

    override func mouseDown(with event: NSEvent) {
        guard state.isReviewing else { return }
        window?.makeFirstResponder(nil)
        scrub(to: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard scrubFrame != nil else { return }
        scrub(to: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard scrubFrame != nil else { return }
        let frame = selectedFrame(at: event)
        endGesture()
        onAction?(.seek(frame))
    }

    private func scrub(to event: NSEvent) {
        let frame = selectedFrame(at: event)
        guard frame != scrubFrame else { return }
        scrubFrame = frame
        needsDisplay = true
        onTimeChange?()
        onAction?(.scrub(frame))
    }

    private func selectedFrame(at event: NSEvent) -> Int64 {
        let point = convert(event.locationInWindow, from: nil)
        let range = state.selection
        return max(range.lowerBound, min(range.upperBound - 1, dragFrame(at: point.x)))
    }
}

private final class AudioTrimHandle: NSView {
    let isStart: Bool
    private var grabOffset: CGFloat = 0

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
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 3, yRadius: 3).fill()
    }

    override var focusRingMaskBounds: NSRect {
        NSRect(x: isStart ? bounds.maxX - 6 : 0, y: 6, width: 6, height: bounds.height - 12)
    }

    override func mouseDown(with event: NSEvent) {
        focusRingType = .none
        window?.makeFirstResponder(self)
        grabOffset = convert(event.locationInWindow, from: nil).x - (isStart ? bounds.width : 0)
        (superview as? AudioWaveform)?.beginTrim(self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let waveform = superview as? AudioWaveform else { return }
        let position = waveform.convert(event.locationInWindow, from: nil).x - grabOffset
        move(to: waveform.dragFrame(at: position))
    }

    override func mouseUp(with _: NSEvent) {
        (superview as? AudioWaveform)?.endGesture()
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
        guard let state = (superview as? AudioWaveform)?.state else { return }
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
