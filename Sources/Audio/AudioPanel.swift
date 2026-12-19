import AppKit
import Combine
import SwiftUI

struct AudioPanelBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var transparency = SettingsStore.defaultAudioPanelTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        let opacity = reduceTransparency ? 1 : 1 - 0.7 * transparency
        // Clear glass frosts over when the panel loses focus. Keep it on the rim only.
        shape.fill(.ultraThinMaterial)
            .materialActiveAppearance(.active)
            .opacity(0.4)
            .overlay { shape.fill(Color(nsColor: .windowBackgroundColor).opacity(opacity)) }
            .overlay {
                Color.clear.glassEffect(.clear, in: shape)
                    .mask { shape.strokeBorder(lineWidth: 1) }
            }
    }
}

private final class AudioGlassView: NSHostingView<AudioPanelBackground> {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

@MainActor
final class AudioPanel: NSPanel {
    var onAction: ((AudioPanelAction) -> Void)?

    private let surface = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 120))
    private var transparencyObservation: AnyCancellable?
    private let waveform = AudioWaveform(frame: NSRect(x: 14, y: 56, width: 332, height: 50))
    private let sourcePicker = AudioSourcePicker()
    private let activeSource = NSImageView(frame: NSRect(x: 314, y: 21, width: 26, height: 22))
    private let timer = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator(frame: NSRect(x: 170, y: 50, width: 20, height: 20))
    private var buttons: [AudioPanelAction: NSButton] = [:]

    init(transparency: Published<Double>.Publisher? = nil) {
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

        contentView = surface
        let glass = AudioGlassView(rootView: AudioPanelBackground())
        glass.sizingOptions = []
        glass.frame = surface.bounds
        glass.autoresizingMask = [.width, .height]
        surface.addSubview(glass)
        transparencyObservation = transparency?.removeDuplicates().assign(to: \.rootView.transparency, on: glass)

        waveform.onAction = { [weak self] in self?.onAction?($0) }
        sourcePicker.onSelect = { [weak self] in self?.onAction?($0) }
        waveform.onTimeChange = { [weak self] in self?.updateTime() }
        timer.frame = NSRect(x: 16, y: 23, width: 105, height: 18)
        timer.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        message.font = .systemFont(ofSize: 12)
        progress.style = .spinning
        progress.isDisplayedWhenStopped = false
        activeSource.contentTintColor = .secondaryLabelColor
        for view in [waveform, timer, message, progress, sourcePicker, activeSource] {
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
        } else if event.keyCode == KeyboardKeyCode.escape,
                  waveform.state.phase == .ready || waveform.state.phase == .starting
        {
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
        let capturing = phase == .recording || phase == .paused
        waveform.isHidden = !capturing && !state.isReviewing
        sourcePicker.isHidden = phase != .ready
        activeSource.isHidden = !capturing
        if capturing {
            activeSource.image = NSImage(
                systemSymbolName: state.source.symbol, accessibilityDescription: state.source.title,
            )
            activeSource.toolTip = state.source.title
        }
        if phase == .ready {
            sourcePicker.update(source: state.source, microphoneUID: state.microphoneUID)
        }
        timer.isHidden = waveform.isHidden
        timer.textColor = phase == .recording ? .systemRed : .labelColor
        timer.setAccessibilityLabel(phase == .recording ? "Recording time" : "Elapsed time")
        if state.isBusy {
            progress.setFrameOrigin(NSPoint(x: 170, y: phase == .starting ? 76 : 50))
            progress.startAnimation(nil)
        } else {
            progress.stopAnimation(nil)
        }

        let review = state.isReviewing
        updateRecordButton(state, capturing: capturing)
        buttons[.close]?.isHidden = phase != .ready && phase != .starting
        buttons[.pause]?.isHidden = phase != .recording
        buttons[.resume]?.isHidden = phase != .paused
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
        let needsReview = phase == .readFailed || phase == .interrupted
        let showRecovery = needsReview || phase == .cleanupFailed || (review && state.saveFailed)
        buttons[.discard]?.isHidden = !review && !needsReview
        buttons[.retry]?.isHidden = !showRecovery
        buttons[.retry]?.title = phase == .interrupted ? "Review" : "Retry"
        buttons[.saveAs]?.isHidden = !review || !state.saveFailed
        updateMessage(state.displayedMessage, showRecovery: showRecovery)
    }

    private func updateRecordButton(_ state: AudioPanelState, capturing: Bool) {
        guard let record = buttons[.record] else { return }
        record.isHidden = !capturing && state.phase != .ready && state.phase != .starting
        guard !record.isHidden else { return }
        record.isEnabled = state.phase != .starting
        let label = capturing ? "Stop recording" : "Record " + state.source.title.lowercased()
        record.setAccessibilityLabel(label)
        record.toolTip = label
        record.image = Self.recordDot(stopping: capturing, pressed: false)
        record.alternateImage = Self.recordDot(stopping: capturing, pressed: true)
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

extension AudioPanel {
    enum QuitChoice {
        case cancel, retry, quitAnyway
    }

    static func confirmDiscardOnQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit and discard the unsaved recording?"
        alert.informativeText = "Cancel to return to the audio panel and save your recording."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard and Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func confirmQuitAfterDeletionFailure() -> QuitChoice {
        let alert = NSAlert()
        alert.messageText = "OneShot couldn't delete the full recording."
        alert.informativeText = "If you quit now, the original may remain in a private temporary folder, " +
            "including any audio you trimmed out."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .retry
        case .alertThirdButtonReturn: return .quitAnyway
        default: return .cancel
        }
    }
}

private extension AudioPanel {
    func configureButtons() {
        func add(_ action: AudioPanelAction, _ label: String, _ symbol: String, _ center: CGFloat) {
            let tint: NSColor = action == .close ? .secondaryLabelColor : .labelColor
            let button = PreviewActionButton(
                symbolName: symbol,
                symbolPointSize: 14,
                tintColor: action == .record || action == .discard ? .systemRed : tint,
                backgroundColor: .clear,
                hoverBackgroundColor: .quaternaryLabelColor,
                accessibilityLabel: label,
                identifier: "audio-\(action)",
            )
            let size: CGFloat = action == .record ? 48 : (action == .play ? 40 : 32)
            let centerY: CGFloat = action == .close ? 86 : 32
            button.frame = NSRect(x: center - size / 2, y: centerY - size / 2, width: size, height: size)
            button.toolTip = label
            register(button, for: action)
        }
        add(.record, "Record system audio", "circle.fill", 180)
        add(.close, "Close", "xmark", 330)
        add(.play, "Play selection", "play.fill", 180)
        add(.pause, "Pause recording", "pause.fill", 226)
        add(.resume, "Resume recording", "play.fill", 226)
        add(.save, "Save selection", "checkmark", 292)
        add(.discard, "Discard recording", "trash", 330)
        let retry = NSButton(title: "Retry", target: nil, action: nil)
        retry.frame = NSRect(x: 164, y: 114, width: 78, height: 28)
        register(retry, for: .retry)
        let saveAs = NSButton(title: "Save As…", target: nil, action: nil)
        saveAs.frame = NSRect(x: 248, y: 114, width: 98, height: 28)
        register(saveAs, for: .saveAs)
    }

    static func recordDot(stopping: Bool, pressed: Bool) -> NSImage {
        let size = NSSize(width: 46, height: 46)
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
            if stopping {
                NSColor.white.setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 16, dy: 16), xRadius: 3, yRadius: 3).fill()
            }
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
        guard !waveform.isInteracting, !button.isHidden,
              let action = buttons.first(where: { $0.value === button })?.key else { return }
        switch action {
        case .record: onAction?(waveform.state.phase == .ready ? .record : .stop)
        case .play: onAction?(waveform.state.playbackAction)
        default: onAction?(action)
        }
    }
}
