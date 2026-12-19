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
    private(set) var activeHandle: AudioTrimHandle?
    private var zoomTask: Task<Void, Never>?
    private let zoomWidth: CGFloat = 1 / 5
    private var zoomOrigin: CGFloat = 0
    private var origin: CGFloat = 0
    private var span: CGFloat = 1

    var isInteracting: Bool {
        activeHandle != nil || scrubFrame != nil
    }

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
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Audio waveform")
        for handle in [start, end] {
            addSubview(handle)
        }
        updateHandles()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override func accessibilityHelp() -> String? {
        let help = "Drag to scrub or drag either end to trim. Hold still to zoom in."
        let times = state.selectedGapFrames.map { frame in
            String(format: "%.3f", Double(frame - state.selection.lowerBound) / state.sampleRate)
        }
        guard !times.isEmpty else { return help }
        let label = times.count == 1 ? "Possible gap" : "Possible gaps"
        return "\(help) \(label) at \(times.joined(separator: ", ")) seconds from the start of the selection."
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

    func beginTrim(_ handle: AudioTrimHandle) {
        activeHandle = handle
        if state.phase == .playing {
            onAction?(.pausePlayback)
        }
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
            zoomOrigin = anchor * (1 - zoomWidth)
            let steps = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 9
            for step in 1 ... steps {
                guard !Task.isCancelled else { return }
                let remaining = 1 - CGFloat(step) / CGFloat(steps)
                let width = zoomWidth + (1 - zoomWidth) * remaining * remaining
                setViewport(origin: anchor * (1 - width), width: width)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func dragFrame(at position: CGFloat) -> Int64 {
        if span == 1 {
            scheduleZoom()
        } else {
            zoomTask?.cancel()
            // Finish the zoom on first motion. Pan only as far as the dragged edge or playhead can go.
            let overflow = position - min(max(position, track.minX), track.maxX)
            let limits = panLimits
            let offset = min(max(zoomOrigin + overflow / track.width, limits.lowerBound), limits.upperBound)
            if offset != origin || span != zoomWidth {
                setViewport(origin: offset, width: zoomWidth)
            }
        }
        return frame(at: position)
    }

    private var panLimits: ClosedRange<CGFloat> {
        let selection = state.selection
        let frames = CGFloat(state.totalFrames)
        let lower = activeHandle?.isStart == true ? 0 : CGFloat(selection.lowerBound) / frames
        let upper = activeHandle?.isStart == false ? 1 : CGFloat(selection.upperBound) / frames
        return min(zoomOrigin, lower) ... max(zoomOrigin, upper - zoomWidth)
    }

    func cancelInteraction() {
        guard isInteracting else { return }
        let wasScrubbing = scrubFrame != nil
        endGesture()
        if wasScrubbing {
            onAction?(.cancelScrub)
        }
    }

    func endGesture() {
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
        drawGapMarkers()
    }

    override func mouseDown(with event: NSEvent) {
        guard state.isReviewing, !isInteracting, selectionRect.contains(convert(event.locationInWindow, from: nil))
        else { return }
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
        let frame = dragFrame(at: point.x)
        if event.type == .leftMouseUp, point.x >= end.frame.minX {
            return range.upperBound
        }
        return max(range.lowerBound, min(range.upperBound - 1, frame))
    }
}

private extension AudioWaveform {
    func drawGapMarkers() {
        guard !state.selectedGapFrames.isEmpty else { return }
        let markers = NSBezierPath()
        for frame in state.selectedGapFrames {
            let center = position(of: frame)
            guard center >= track.minX, center <= track.maxX else { continue }
            markers.move(to: NSPoint(x: center, y: track.maxY - 7))
            markers.line(to: NSPoint(x: center - 4, y: track.maxY))
            markers.line(to: NSPoint(x: center + 4, y: track.maxY))
            markers.close()
        }
        NSColor.windowBackgroundColor.setStroke()
        markers.lineWidth = 2
        markers.stroke()
        NSColor.systemOrange.setFill()
        markers.fill()
    }

    func makeBars() -> NSBezierPath {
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

    func drawPlayhead() {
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

    func peakForBar(_ index: Int, of bars: Int) -> Float {
        // Only the last cached peak can contain a partial group of frames.
        let frames = CGFloat(state.totalFrames)
        let groups = frames / ceil(frames / CGFloat(state.peaks.count))
        let lower = Int((origin + span * CGFloat(index) / CGFloat(bars)) * groups)
        let upper = Int(ceil((origin + span * CGFloat(index + 1) / CGFloat(bars)) * groups))
        return state.peaks[lower ..< min(upper, state.peaks.count)].max() ?? 0
    }
}
