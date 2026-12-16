import AppKit

@MainActor
final class AudioPanel: NSPanel {
    var onAction: ((AudioPanelAction) -> Void)?
    var makeDragItem: ((NSRect) -> NSDraggingItem?)?

    private let surface = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 120))
    private let waveform = AudioWaveform(frame: NSRect(x: 14, y: 56, width: 332, height: 50))
    private let sourcePicker = AudioSourcePicker()
    private let activeSource = NSImageView(frame: NSRect(x: 314, y: 19, width: 26, height: 22))
    private let fileGrip = AudioFileGrip(frame: NSRect(x: 10, y: 14, width: 118, height: 32))
    private let timer = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator(frame: NSRect(x: 170, y: 50, width: 20, height: 20))
    private var buttons: [AudioPanelAction: NSButton] = [:]

    init() {
        super.init(
            contentRect: surface.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        title = "Capture Audio"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let glass = NSGlassEffectView(frame: surface.frame)
        glass.style = .regular
        if #available(macOS 27, *) {
            glass.effectIsInteractive = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        glass.cornerRadius = 24
        glass.contentView = surface
        surface.autoresizingMask = [.width, .height]
        contentView = glass

        waveform.onAction = { [weak self] in self?.onAction?($0) }
        sourcePicker.onSelect = { [weak self] in self?.onAction?($0) }
        fileGrip.makeDragItem = { [weak self] in self?.makeDragItem?($0) }
        waveform.onTimeChange = { [weak self] in self?.updateTime() }
        timer.frame = NSRect(x: 16, y: 21, width: 105, height: 18)
        timer.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        message.font = .systemFont(ofSize: 12)
        progress.style = .spinning
        progress.isDisplayedWhenStopped = false
        activeSource.contentTintColor = .secondaryLabelColor
        for view in [waveform, timer, message, progress, sourcePicker, activeSource, fileGrip] {
            surface.addSubview(view)
        }
        configureButtons()
        updateControls(waveform.state)
        update(waveform.state)
    }

    override var canBecomeKey: Bool {
        true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            makeKey()
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        waveform.cancelInteraction()
        super.resignKey()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyboardKeyCode.space,
           event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        {
            guard !event.isARepeat, !waveform.isInteracting, let action = waveform.state.spaceAction else { return }
            onAction?(action)
        } else if event.keyCode == KeyboardKeyCode.escape, waveform.state.phase == .ready {
            onAction?(.close)
        } else {
            super.keyDown(with: event)
        }
    }

    func show() {
        if !isVisible || screen == nil, let visible = PreviewPanel.screen(for: nil)?.visibleFrame {
            var target = NSRect(origin: .zero, size: frame.size)
            target.origin = NSPoint(x: visible.maxX - frame.width - 16, y: visible.minY + 16)
            if let preview = NSApp.windows.first(where: { $0 is PreviewPanel && $0.isVisible }),
               preview.frame.intersects(target), preview.frame.maxY + 12 + frame.height <= visible.maxY
            {
                target.origin.y = preview.frame.maxY + 12
            }
            setFrameOrigin(target.origin)
        }
        orderFrontRegardless()
    }

    func update(_ state: AudioPanelState) {
        let previous = waveform.state
        waveform.state = state
        updateTime()
        if previous.phase != state.phase || previous.displayedMessage != state.displayedMessage ||
            previous.source != state.source || previous.microphoneUID != state.microphoneUID ||
            previous.saveFailed != state.saveFailed
        {
            updateControls(state)
        }
    }

    private func updateTime() {
        let state = waveform.state
        let time: String
        if let frame = waveform.trimFrame ?? waveform.scrubFrame.map({ $0 - state.selection.lowerBound }) {
            let millis = Int((Double(frame) * 1000 / state.sampleRate).rounded())
            time = String(format: "%d:%02d.%03d", millis / 60000, millis / 1000 % 60, millis % 1000)
        } else {
            switch state.phase {
            case .recording: time = "●  " + state.timeLabel
            case .paused: time = "Paused  " + state.timeLabel
            default: time = state.timeLabel
            }
        }
        if timer.stringValue != time {
            timer.stringValue = time
        }
    }

    private func updateControls(_ state: AudioPanelState) {
        let phase = state.phase
        waveform.isHidden = phase == .ready || phase == .busy
        sourcePicker.isHidden = phase != .ready
        activeSource.isHidden = phase != .recording && phase != .paused
        if !activeSource.isHidden {
            activeSource.image = NSImage(
                systemSymbolName: state.source.symbol, accessibilityDescription: state.source.title,
            )
            activeSource.toolTip = state.source.title
        }
        if phase == .ready {
            sourcePicker.update(source: state.source, microphoneUID: state.microphoneUID)
            let label = "Record " + state.source.title.lowercased()
            buttons[.record]?.setAccessibilityLabel(label)
            buttons[.record]?.toolTip = label
        }
        fileGrip.isHidden = !state.isReviewing
        timer.isHidden = phase == .ready || phase == .busy
        timer.setFrameOrigin(NSPoint(x: state.isReviewing ? 34 : 16, y: 21))
        timer.textColor = phase == .recording ? .systemRed : .labelColor
        timer.setAccessibilityLabel(phase == .recording ? "Recording time" : "Elapsed time")
        if phase == .busy {
            progress.startAnimation(nil)
        } else {
            progress.stopAnimation(nil)
        }

        let review = state.isReviewing
        buttons[.record]?.isHidden = phase != .ready
        buttons[.close]?.isHidden = phase != .ready
        buttons[.pause]?.isHidden = phase != .recording
        buttons[.resume]?.isHidden = phase != .paused
        buttons[.stop]?.isHidden = phase != .recording && phase != .paused
        buttons[.play]?.isHidden = !review
        if review, let button = buttons[.play] {
            let playing = state.playbackAction == .pausePlayback
            let label = playing ? "Pause playback" : "Play selection"
            let symbol = playing ? "pause.fill" : "play.fill"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 17, weight: .semibold))
            button.setAccessibilityLabel(label)
            button.toolTip = label
        }
        buttons[.save]?.isHidden = !review || state.saveFailed
        buttons[.discard]?.isHidden = !review
        buttons[.retry]?.isHidden = !review || !state.saveFailed
        buttons[.saveAs]?.isHidden = !review || !state.saveFailed
        updateMessage(state.displayedMessage, showRecovery: review && state.saveFailed)
    }

    private func updateMessage(_ text: String?, showRecovery: Bool) {
        let description = text ?? ""
        if message.stringValue != description {
            message.stringValue = description
            if !description.isEmpty {
                AccessibilityAnnouncer.announce(description)
            }
        }
        message.isHidden = description.isEmpty
        let width: CGFloat = 328
        let height = message.isHidden ? 0 : message.cell?.cellSize(forBounds: NSRect(
            x: 0, y: 0, width: width, height: 1000,
        )).height ?? 0
        let offset: CGFloat = showRecovery ? 34 : 0
        message.frame = NSRect(x: 16, y: 119 + offset, width: width, height: ceil(height))
        let size = NSSize(width: 360, height: 120 + offset + (message.isHidden ? 0 : ceil(height) + 12))
        if frame.size != size {
            var origin = frame.origin
            if let screen, isVisible {
                origin.y = min(origin.y, screen.visibleFrame.maxY - size.height)
            }
            setFrame(NSRect(origin: origin, size: size), display: true)
        }
    }
}

private extension AudioPanel {
    func configureButtons() {
        func add(_ action: AudioPanelAction, _ label: String, _ symbol: String, _ center: CGFloat) {
            let record = action == .record || action == .resume
            let tint: NSColor = action == .close ? .secondaryLabelColor : .labelColor
            let button = PreviewActionButton(
                symbolName: symbol,
                symbolPointSize: 14,
                tintColor: record || action == .discard ? .systemRed : tint,
                backgroundColor: .clear,
                hoverBackgroundColor: .quaternaryLabelColor,
                accessibilityLabel: label,
                identifier: "audio-\(action)",
            )
            let size: CGFloat = action == .record ? 48 : (action == .play ? 40 : 32)
            let centerY: CGFloat = switch action {
            case .record: 39
            case .close: 90
            default: 30
            }
            if record {
                let diameter: CGFloat = action == .record ? 36 : 18
                button.image = Self.recordDot(diameter: diameter, pressed: false)
                button.alternateImage = Self.recordDot(diameter: diameter, pressed: true)
            }
            button.frame = NSRect(x: center - size / 2, y: centerY - size / 2, width: size, height: size)
            button.toolTip = label
            register(button, for: action)
        }
        add(.record, "Record system audio", "circle.fill", 180)
        add(.close, "Close", "xmark", 330)
        add(.play, "Play selection", "play.fill", 180)
        add(.pause, "Pause recording", "pause.fill", 159)
        add(.resume, "Resume recording", "circle.fill", 159)
        add(.stop, "Stop recording", "stop.fill", 201)
        add(.save, "Save selection", "checkmark", 292)
        add(.discard, "Discard recording", "trash", 330)
        let retry = NSButton(title: "Retry", target: nil, action: nil)
        retry.frame = NSRect(x: 164, y: 114, width: 78, height: 28)
        register(retry, for: .retry)
        let saveAs = NSButton(title: "Save As…", target: nil, action: nil)
        saveAs.frame = NSRect(x: 248, y: 114, width: 98, height: 28)
        register(saveAs, for: .saveAs)
    }

    static func recordDot(diameter: CGFloat, pressed: Bool) -> NSImage {
        let size = NSSize(width: diameter + 10, height: diameter + 10)
        return NSImage(size: size, flipped: false) { bounds in
            let inset: CGFloat = pressed ? 6 : 5
            let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.systemRed.withAlphaComponent(pressed ? 0.12 : 0.35)
            shadow.shadowBlurRadius = pressed ? 1 : 4
            shadow.shadowOffset = NSSize(width: 0, height: pressed ? 0 : -1)
            shadow.set()
            NSColor.systemRed.setFill()
            dot.fill()
            NSGraphicsContext.restoreGraphicsState()

            let red = NSColor.systemRed
            let top = red.blended(withFraction: pressed ? 0.08 : 0.16, of: pressed ? .black : .white) ?? red
            let bottom = red.blended(withFraction: pressed ? 0.2 : 0.09, of: .black) ?? red
            NSGradient(starting: top, ending: bottom)?.draw(in: dot, angle: -90)
            return true
        }
    }

    func register(_ button: NSButton, for action: AudioPanelAction) {
        buttons[action] = button
        button.target = self
        button.action = #selector(performButton(_:))
        surface.addSubview(button)
    }

    @objc private func performButton(_ button: NSButton) {
        guard !waveform.isInteracting, let action = buttons.first(where: { $0.value === button })?.key else { return }
        onAction?(action == .play ? waveform.state.playbackAction : action)
    }
}
