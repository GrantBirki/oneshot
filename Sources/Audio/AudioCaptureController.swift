import AppKit
import UniformTypeIdentifiers

@MainActor
protocol AudioRecording: AnyObject {
    var onInterruption: ((String) -> Void)? { get set }
    var onProgress: ((TimeInterval, Float) -> Void)? { get set }
    func start(at url: URL, source: AudioSource, microphoneUID: String?) throws
    func pause() throws
    func resume() throws
    func stop() throws
}

extension AudioRecorder: AudioRecording {}

@MainActor
final class AudioCaptureController {
    private let settings: SettingsStore
    private let recorder: any AudioRecording
    private let microphoneAccess: () async -> Bool
    private var panel: AudioPanel?
    private var recording: AudioRecordingFile?
    private var clip: AudioClip?
    private var playback: AudioPlayback?
    private var resumeAfterScrubbing = false
    private var filename = ""
    private(set) var state = AudioPanelState()
    var isTerminating = false

    init(
        settings: SettingsStore,
        recorder: any AudioRecording = AudioRecorder(),
        microphoneAccess: @escaping () async -> Bool = AudioSource.requestMicrophoneAccess,
    ) {
        self.settings = settings
        self.recorder = recorder
        self.microphoneAccess = microphoneAccess
        recorder.onProgress = { [weak self] elapsed, peak in
            guard let self, state.phase == .recording else { return }
            state.elapsed = elapsed
            state.peaks.append(peak)
            if state.peaks.count > 128 {
                state.peaks.removeFirst()
            }
            panel?.update(state)
        }
        recorder.onInterruption = { [weak self] message in
            Task { @MainActor in await self?.finishRecording(message: message) }
        }
    }

    func show() {
        guard !isTerminating else { return }
        if panel == nil {
            let panel = AudioPanel()
            panel.onAction = { [weak self] action in
                Task { @MainActor in await self?.perform(action) }
            }
            panel.makeDragItem = { [weak self] in self?.makeDragItem(frame: $0) }
            self.panel = panel
        }
        panel?.update(state)
        panel?.show()
    }

    func perform(_ action: AudioPanelAction) async {
        guard !isTerminating, state.phase != .busy else { return }
        defer { panel?.update(state) }
        switch (state.phase, action) {
        case let (.ready, .source(source, microphoneUID)):
            state.source = source
            state.microphoneUID = microphoneUID
            state.message = nil
        case (.ready, .record):
            await startRecording()
        case (.ready, .close):
            cleanup()
        case (.recording, .pause), (.paused, .resume):
            do {
                if action == .pause {
                    try recorder.pause()
                    state.phase = .paused
                } else {
                    try recorder.resume()
                    state.phase = .recording
                }
            } catch {
                await finishRecording(message: error.localizedDescription)
            }
        case (.recording, .stop), (.paused, .stop):
            await finishRecording()
        default:
            if state.isReviewing {
                await review(action)
            }
        }
    }

    private func startRecording() async {
        state.phase = .busy
        state.message = nil
        panel?.update(state)
        do {
            if state.source.includesMicrophone {
                guard await microphoneAccess() else { throw AudioRecordingError.microphoneAccess }
            }
            let file = try AudioRecordingFile()
            let uid = state.source.includesMicrophone ? state.microphoneUID : nil
            try recorder.start(at: file.url, source: state.source, microphoneUID: uid)
            recording = file
            filename = FilenameFormatter.makeFilename(prefix: "audio", fileExtension: "wav")
            state.phase = .recording
        } catch {
            state.phase = .ready
            state.message = error.localizedDescription
        }
    }

    private func finishRecording(message: String? = nil) async {
        guard let recording, state.phase == .recording || state.phase == .paused else { return }
        state.phase = .busy
        panel?.update(state)
        var warning = message
        do {
            try recorder.stop()
        } catch {
            warning = warning ?? error.localizedDescription
        }

        // Even an interrupted take may contain usable frames.
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try AudioClip(recording: recording)
            }.value
            clip = result
            if warning == nil, result.peaks.allSatisfy({ $0 == 0 }) {
                warning = "No sound detected. Check the recording source and OneShot's permissions."
            }
            state = AudioPanelState(
                phase: .review,
                source: state.source,
                microphoneUID: state.microphoneUID,
                peaks: result.peaks,
                sampleRate: result.sampleRate,
                totalFrames: result.totalFrames,
                selection: 0 ..< result.totalFrames,
                message: warning,
            )
        } catch {
            state = AudioPanelState(
                source: state.source, microphoneUID: state.microphoneUID,
                message: warning ?? "No audio could be read. Check the recording source and try again.",
            )
        }
        self.recording = nil
        panel?.update(state)
    }

    private func review(_ action: AudioPanelAction) async {
        switch action {
        case .play where state.phase != .playing:
            play()
        case .pause where state.phase == .playing:
            state.playhead = playback?.currentFrame ?? state.playhead
            stopPlayback()
            state.phase = .playbackPaused
        case .stop:
            stopPlayback()
            state.playhead = state.selection.lowerBound
        case let .scrub(frame), let .seek(frame):
            scrub(to: frame, finished: action == .seek(frame))
        case let .trim(range) where !range.isEmpty && range.lowerBound >= 0 && range.upperBound <= state.totalFrames:
            stopPlayback()
            state.selection = range
            state.playhead = range.lowerBound
        case .save, .retry, .saveAs:
            stopPlayback()
            await save(chooseDestination: action == .saveAs)
        case .discard:
            cleanup()
        default:
            break
        }
    }

    private func scrub(to frame: Int64, finished: Bool) {
        guard state.selection.contains(frame) else { return }
        if state.phase == .playing {
            stopPlayback()
            resumeAfterScrubbing = true
        }
        state.playhead = frame
        if finished, resumeAfterScrubbing {
            resumeAfterScrubbing = false
            play()
        }
    }

    private func play() {
        guard let clip else { return }
        do {
            let range = state.playhead ..< state.selection.upperBound
            playback = try AudioPlayback(clip: clip, range: range) { [weak self] frame in
                guard let self else { return }
                if frame >= state.selection.upperBound {
                    stopPlayback()
                    state.playhead = state.selection.lowerBound
                } else {
                    state.playhead = frame
                }
                panel?.update(state)
            }
            state.phase = .playing
        } catch {
            state.message = "Couldn't play this clip. Check your sound output and try again."
        }
    }

    private func stopPlayback() {
        resumeAfterScrubbing = false
        playback?.stop()
        playback = nil
        state.phase = .review
    }
}

extension AudioCaptureController {
    private func save(chooseDestination: Bool) async {
        guard let clip else { return }
        let destination: URL?
        if chooseDestination {
            let picker = NSSavePanel()
            picker.allowedContentTypes = [.wav]
            picker.nameFieldStringValue = filename
            guard picker.runModal() == .OK, let url = picker.url else { return }
            destination = url
        } else {
            destination = nil
        }
        state.phase = .busy
        panel?.update(state)
        let directory = settings.saveDirectory
        let selection = state.selection
        do {
            try await Task.detached(priority: .userInitiated) { [filename] in
                if let destination {
                    try clip.write(selection, to: destination)
                } else {
                    guard let directory else { throw CocoaError(.fileNoSuchFile) }
                    _ = try clip.save(selection, in: directory, filename: filename)
                }
            }.value
            cleanup()
        } catch {
            state.phase = .review
            state.message = "Couldn't save the audio. Check the folder or choose Save As."
            state.saveFailed = true
        }
    }

    private func makeDragItem(frame: NSRect) -> NSDraggingItem? {
        guard let clip, state.isReviewing else { return nil }
        let url = clip.url
        return clip.makeDragItem(state.selection, filename: filename, frame: frame) { [weak self] error in
            guard let self, self.clip?.url == url, error != nil else { return }
            state.message = "Couldn't export the audio. Try another destination."
            panel?.update(state)
        }
    }

    var hasUnsavedRecording: Bool {
        recording != nil || clip != nil
    }

    func confirmTermination() -> Bool {
        if state.phase == .busy {
            show()
            return false
        }
        guard hasUnsavedRecording else { return true }
        let alert = NSAlert()
        alert.messageText = "Quit and discard the unsaved recording?"
        alert.informativeText = "Cancel to return to the audio panel and save your recording."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard and Quit").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else {
            show()
            return false
        }
        cleanup()
        return true
    }

    func cleanup() {
        if recording != nil {
            try? recorder.stop()
        }
        stopPlayback()
        recording = nil
        clip = nil
        panel?.close()
        panel = nil
        state = AudioPanelState()
    }
}
