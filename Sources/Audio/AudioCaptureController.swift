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
    typealias MakePlayback = @MainActor (AudioClip, Range<Int64>, @escaping @MainActor (Int64) -> Void) throws
        -> any AudioPlaying

    private let settings: SettingsStore
    private let recorder: any AudioRecording
    private let microphoneAccess: () async -> Bool
    private var panel: AudioPanel?
    private var recording: AudioRecordingFile?
    private var clip: AudioClip?
    private let makePlayback: MakePlayback
    private var playback: any AudioPlaying?
    private var filename = ""
    private(set) var state = AudioPanelState()
    var isTerminating = false

    init(
        settings: SettingsStore,
        recorder: any AudioRecording = AudioRecorder(),
        microphoneAccess: @escaping () async -> Bool = AudioSource.requestMicrophoneAccess,
        makePlayback: @escaping MakePlayback = { try AudioPlayback(clip: $0, range: $1, update: $2) },
    ) {
        self.settings = settings
        self.recorder = recorder
        self.makePlayback = makePlayback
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
            await setRecordingPaused(action == .pause)
        case (.recording, .stop), (.paused, .stop):
            await finishRecording()
        case let (.scrubbing(resume), _):
            handleScrub(action, resume: resume)
        case (.review, _), (.playing, _):
            await review(action)
        default:
            break
        }
    }

    private func setRecordingPaused(_ paused: Bool) async {
        do {
            if paused {
                try recorder.pause()
                state.phase = .paused
            } else {
                try recorder.resume()
                state.phase = .recording
            }
        } catch {
            await finishRecording(message: error.localizedDescription)
        }
    }

    private func startRecording() async {
        state.phase = .busy
        state.message = nil
        panel?.update(state)
        do {
            let source = state.source
            let uid = source.includesMicrophone ? state.microphoneUID : nil
            if source.includesMicrophone {
                let granted = await microphoneAccess()
                guard state.phase == .busy, !isTerminating else { return }
                guard granted else { throw AudioRecordingError.microphoneAccess }
            }
            let file = try AudioRecordingFile()
            try recorder.start(at: file.url, source: source, microphoneUID: uid)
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
            guard self.recording === recording else { return }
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
            guard self.recording === recording else { return }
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
        case .play where state.phase == .review:
            play()
        case .pausePlayback where state.phase == .playing:
            state.playhead = playback?.currentFrame ?? state.playhead
            stopPlayback()
        case let .scrub(frame) where state.selection.contains(frame):
            let resume = state.phase == .playing
            stopPlayback()
            state.phase = .scrubbing(resumePlayback: resume)
            state.playhead = frame
        case let .trim(range) where !range.isEmpty && range.lowerBound >= 0 && range.upperBound <= state.totalFrames:
            stopPlayback()
            state.selection = range
            state.playhead = range.lowerBound
        case .save where !state.saveFailed, .retry where state.saveFailed, .saveAs where state.saveFailed:
            stopPlayback()
            state.playbackFailed = false
            await save(chooseDestination: action == .saveAs)
        case .discard:
            cleanup()
        default:
            break
        }
    }

    private func handleScrub(_ action: AudioPanelAction, resume: Bool) {
        switch action {
        case let .scrub(frame) where state.selection.contains(frame):
            state.playhead = frame
        case let .seek(frame):
            state.phase = .review
            // Reaching the out point has the same effect as finishing playback.
            if frame == state.selection.upperBound {
                state.playhead = state.selection.lowerBound
                return
            }
            guard state.selection.contains(frame) else { return }
            state.playhead = frame
            if resume {
                play()
            }
        case .cancelScrub:
            state.phase = .review
        default:
            break
        }
    }

    private func play() {
        guard let clip else { return }
        do {
            let range = state.playhead ..< state.selection.upperBound
            playback = try makePlayback(clip, range) { [weak self] frame in
                guard let self, state.phase == .playing else { return }
                if frame >= state.selection.upperBound {
                    stopPlayback()
                    state.playhead = state.selection.lowerBound
                } else {
                    state.playhead = frame
                }
                panel?.update(state)
            }
            state.playbackFailed = false
            state.phase = .playing
        } catch {
            state.playbackFailed = true
        }
    }

    private func stopPlayback() {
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
            guard self.clip?.url == clip.url else { return }
            cleanup()
        } catch {
            guard self.clip?.url == clip.url else { return }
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
