import AppKit
import UniformTypeIdentifiers

@MainActor
final class AudioCaptureController {
    typealias MakePlayback = @MainActor (AudioClip, Range<Int64>, @escaping @MainActor (Int64) -> Void) throws
        -> any AudioPlaying

    private let settings: SettingsStore
    private let recorder: any AudioRecording
    private let microphoneAccess: () async -> Bool
    private var panel: AudioPanel?
    private var recording: AudioRecordingFile?
    private var pendingStart: UUID?
    private var interruptedFolders: [URL] = []
    private var recordingWarning: String?
    private var clip: AudioClip?
    private let makePlayback: MakePlayback
    private var playback: any AudioPlaying?
    private var filename = ""
    private(set) var state: AudioPanelState
    private var isTerminating = false

    init(
        settings: SettingsStore,
        recorder: any AudioRecording = AudioRecorder(),
        microphoneAccess: @escaping () async -> Bool = AudioSource.requestMicrophoneAccess,
        makePlayback: @escaping MakePlayback = { try AudioPlayback(clip: $0, range: $1, update: $2) },
    ) {
        self.settings = settings
        state = AudioPanelState(source: settings.audioSource)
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
            let panel = AudioPanel(transparency: settings.$audioPanelTransparency)
            panel.onAction = { [weak self] action in
                Task { @MainActor in await self?.perform(action) }
            }
            self.panel = panel
        }
        panel?.update(state)
        panel?.show()
    }

    func perform(_ action: AudioPanelAction) async {
        guard !isTerminating else { return }
        defer { panel?.update(state) }
        switch (state.phase, action) {
        case let (.ready, .source(source, microphoneUID)):
            settings.audioSource = source
            state.source = source
            state.microphoneUID = microphoneUID
            state.message = nil
        case (.ready, .record):
            await startRecording()
        case (.ready, .close), (.starting, .close), (.readFailed, .discard), (.interrupted, .discard),
             (.cleanupFailed, .retry):
            cleanup()
        case (.readFailed, .retry), (.interrupted, .retry):
            await loadRecording()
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
        state.phase = .starting
        state.message = nil
        panel?.update(state)
        do {
            let source = state.source
            let uid = source.includesMicrophone ? state.microphoneUID : nil
            if source.includesMicrophone {
                let request = UUID()
                pendingStart = request
                let granted = await microphoneAccess()
                guard pendingStart == request, !isTerminating else { return }
                pendingStart = nil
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
        guard state.phase == .recording || state.phase == .paused else { return }
        state.phase = .busy
        panel?.update(state)
        stopRecorder(message: message)
        await loadRecording()
    }

    private func stopRecorder(message: String? = nil) {
        recordingWarning = message
        do {
            try recorder.stop()
        } catch {
            recordingWarning = message ?? error.localizedDescription
        }
    }

    private func loadRecording() async {
        guard let recording else { return }
        state.phase = .busy
        panel?.update(state)
        // Even an interrupted take may contain usable frames.
        do {
            let gaps = recordingWarning == nil ? recorder.gapFrames : []
            let result = try await Task.detached(priority: .userInitiated) {
                try AudioClip(recording: recording, gapFrames: gaps)
            }.value
            guard self.recording === recording else { return }
            clip = result
            var warning = recordingWarning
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
                gapWindows: result.gapWindows,
                message: warning,
            )
        } catch {
            guard self.recording === recording else { return }
            state = AudioPanelState(
                phase: .readFailed, source: state.source, microphoneUID: state.microphoneUID,
                message: "Couldn't read this recording. Retry to open it or discard it.",
            )
        }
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
        let directory = destination == nil ? settings.saveDirectory : nil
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

    var hasUnsavedRecording: Bool {
        recording != nil && state.phase != .cleanupFailed
    }

    func confirmTermination(confirmDiscard: @MainActor () -> Bool = AudioPanel.confirmDiscardOnQuit) -> Bool {
        if state.phase == .starting {
            cleanup()
        }
        guard !state.isBusy, !hasUnsavedRecording || confirmDiscard() else {
            show()
            return false
        }
        isTerminating = true
        return true
    }

    func pauseForTermination() async {
        // A pending screenshot can still prevent quitting. Keep the take until the app stops.
        if state.phase == .recording {
            await setRecordingPaused(true)
        } else if state.isReviewing {
            stopPlayback()
        }
        panel?.update(state)
    }

    func cancelTermination() {
        isTerminating = false
    }

    /// Call only after pending screenshots can no longer cancel the quit.
    func finishTermination(
        onDeletionFailure: @MainActor () -> AudioPanel.QuitChoice = AudioPanel.confirmQuitAfterDeletionFailure,
    ) -> Bool {
        guard isTerminating else { return false }
        while true {
            cleanup()
            guard recording != nil else { return true }
            switch onDeletionFailure() {
            case .retry: continue
            case .quitAnyway: return true
            case .cancel:
                cancelTermination()
                show()
                return false
            }
        }
    }

    func cleanup() {
        pendingStart = nil
        if state.phase == .recording || state.phase == .paused {
            stopRecorder()
            state.phase = .interrupted
            state.message = "Recording stopped. Review the full take or discard it."
        } else if state.isReviewing {
            stopPlayback()
        }
        do {
            try recording?.remove()
        } catch {
            AppLog.capture.error("Couldn't remove the temporary recording")
            // A cancelled quit must preserve the review state and trim.
            guard !isTerminating else { return }
            state = AudioPanelState(
                phase: .cleanupFailed, source: settings.audioSource,
                message: "The full recording is still on disk. Retry to delete it before quitting.",
            )
            panel?.update(state)
            return
        }
        clip = nil
        recordingWarning = nil
        recording = nil
        panel?.close()
        panel = nil
        state = AudioPanelState(source: settings.audioSource)
        if !isTerminating {
            offerNextRecording()
        }
    }

    func recoverInterruptedRecordings(in directory: URL = FileManager.default.temporaryDirectory) {
        interruptedFolders = AudioRecordingFile.sessionFolders(in: directory)
        offerNextRecording()
    }

    private func offerNextRecording() {
        guard state.phase == .ready else { return }
        while let folder = interruptedFolders.popLast() {
            guard let file = AudioRecordingFile(recovering: folder) else { continue }
            recording = file
            filename = FilenameFormatter.makeFilename(prefix: "audio", fileExtension: "wav")
            recordingWarning = "Recovered the full recording. Check the trim before saving."
            state.phase = .interrupted
            state.message = "OneShot found an unfinished recording. Review the full take or discard it."
            show()
            return
        }
    }
}
