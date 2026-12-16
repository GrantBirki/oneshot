import AVFAudio
@testable import OneShot
import XCTest

@MainActor
final class AudioCaptureControllerTests: XCTestCase {
    private let recorder = TestRecorder()
    private let settings = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)

    func testRecordPauseReviewAndDiscard() async throws {
        let controller = AudioCaptureController(settings: settings, recorder: recorder) {
            XCTFail("System audio shouldn't request microphone access")
            return false
        }
        XCTAssertEqual(controller.state.phase, .ready)
        XCTAssertFalse(controller.hasUnsavedRecording)
        XCTAssertTrue(controller.confirmTermination())
        await controller.perform(.record)
        let url = try XCTUnwrap(recorder.url)
        XCTAssertEqual(recorder.source, .system)
        XCTAssertNil(recorder.microphoneUID)
        XCTAssertEqual(controller.state.phase, .recording)
        XCTAssertTrue(controller.hasUnsavedRecording)
        recorder.onProgress?(0.5, 0.25)
        await controller.perform(.pause)
        recorder.onProgress?(1, 0.5)
        XCTAssertEqual(controller.state.phase, .paused)
        XCTAssertEqual(controller.state.peaks, [0.25])
        XCTAssertEqual(controller.state.elapsed, 0.5)
        await controller.perform(.resume)
        await controller.perform(.stop)
        XCTAssertEqual(recorder.events, [.record, .pause, .resume, .stop])
        XCTAssertEqual(controller.state.phase, .review)
        XCTAssertEqual(controller.state.selection, 0 ..< 1024)
        await controller.perform(.trim(10 ..< 300))
        await controller.perform(.scrub(100))
        await controller.perform(.scrub(300))
        XCTAssertEqual(controller.state.playhead, 100)
        XCTAssertEqual(controller.state.phase, .review)
        await controller.perform(.seek(160))
        await controller.perform(.seek(300))
        XCTAssertEqual(controller.state.playhead, 160)
        await controller.perform(.stop)
        XCTAssertEqual(controller.state.playhead, 10)
        await controller.perform(.record)
        XCTAssertEqual(controller.state.selection, 10 ..< 300)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        await controller.perform(.discard)
        XCTAssertFalse(controller.hasUnsavedRecording)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testMicrophoneSelectionRequiresRecordAndResetsOnDiscard() async {
        var requests = 0
        let controller = AudioCaptureController(settings: settings, recorder: recorder) {
            requests += 1
            return true
        }
        for source in [AudioSource.microphone, .both] {
            await controller.perform(.source(source, microphoneUID: "external"))
            XCTAssertEqual(requests, 0)
            XCTAssertFalse(controller.hasUnsavedRecording)
            await controller.perform(.record)
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(recorder.source, source)
            XCTAssertEqual(recorder.microphoneUID, "external")
            await controller.perform(.source(.system, microphoneUID: nil))
            XCTAssertEqual(controller.state.source, source)
            await controller.perform(.stop)
            await controller.perform(.discard)
            XCTAssertEqual(controller.state.source, .system)
            XCTAssertNil(controller.state.microphoneUID)
            requests = 0
        }
    }

    func testDeniedMicrophoneCanRetryWithSystemOnly() async {
        let controller = AudioCaptureController(settings: settings, recorder: recorder) { false }
        await controller.perform(.source(.both, microphoneUID: "external"))
        await controller.perform(.record)
        XCTAssertEqual(controller.state.phase, .ready)
        XCTAssertEqual(controller.state.message, AudioRecordingError.microphoneAccess.localizedDescription)
        XCTAssertEqual(controller.state.source, .both)
        XCTAssertFalse(controller.hasUnsavedRecording)
        XCTAssertTrue(recorder.events.isEmpty)

        await controller.perform(.source(.system, microphoneUID: "external"))
        XCTAssertNil(controller.state.message)
        await controller.perform(.record)
        XCTAssertEqual(recorder.source, .system)
        XCTAssertNil(recorder.microphoneUID)
        controller.cleanup()
    }

    func testPermissionFailureAndPartialTake() async {
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        recorder.startError = .access
        await controller.perform(.record)
        XCTAssertEqual(controller.state.phase, .ready)
        XCTAssertEqual(controller.state.message, AudioRecordingError.access.localizedDescription)
        XCTAssertFalse(controller.hasUnsavedRecording)

        recorder.startError = nil
        recorder.stopError = .outputChanged
        await controller.perform(.record)
        await controller.perform(.stop)
        XCTAssertEqual(controller.state.phase, .review)
        XCTAssertEqual(controller.state.message, AudioRecordingError.outputChanged.localizedDescription)
        XCTAssertTrue(controller.hasUnsavedRecording)
        controller.cleanup()
    }

    func testSaveRetryKeepsTrimEvenWithClipboardOnlyScreenshots() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        settings.previewEnabled = false
        settings.previewDisabledOutputBehavior = .clipboardOnly
        settings.saveLocationOption = .custom
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        await controller.perform(.record)
        await controller.perform(.stop)
        await controller.perform(.trim(123 ..< 444))
        await controller.perform(.save)
        XCTAssertTrue(controller.state.saveFailed)
        XCTAssertEqual(controller.state.selection, 123 ..< 444)
        XCTAssertTrue(settings.selectCustomFolder(folder.path))
        await controller.perform(.retry)
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(urls.count, 1)
        let saved = try XCTUnwrap(urls.first)
        XCTAssertEqual(saved.pathExtension, "wav")
        XCTAssertEqual(try AVAudioFile(forReading: saved).length, 321)
        XCTAssertFalse(controller.hasUnsavedRecording)
        XCTAssertEqual(controller.state.phase, .ready)
    }

    func testPlaybackRendersOnlySelectionWithoutUsingSpeakers() throws {
        let recording = try AudioRecordingFile()
        try recorder.start(at: recording.url)
        let clip = try AudioClip(recording: recording)
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: clip.sampleRate, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let player = try AudioPlayback(clip: clip, range: 100 ..< 300, engine: engine) { _ in }
        defer { player.stop() }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertEqual(samples[0], 100.0 / 1024, accuracy: 0.00001)
        XCTAssertEqual(samples[199], 299.0 / 1024, accuracy: 0.00001)
        XCTAssertEqual(samples[200], 0)
    }
}

@MainActor
private final class TestRecorder: AudioRecording {
    var onInterruption: ((String) -> Void)?
    var onProgress: ((TimeInterval, Float) -> Void)?
    var startError: AudioRecordingError?
    var stopError: AudioRecordingError?
    var events: [AudioPanelAction] = []
    var url: URL?
    var source: AudioSource?
    var microphoneUID: String?

    func start(at url: URL, source: AudioSource = .system, microphoneUID: String? = nil) throws {
        if let startError {
            throw startError
        }
        events.append(.record)
        self.url = url
        self.source = source
        self.microphoneUID = microphoneUID
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        buffer.frameLength = 1024
        for frame in 0 ..< 1024 {
            samples[frame] = Float(frame) / 1024
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        file.close()
    }

    func pause() {
        events.append(.pause)
    }

    func resume() {
        events.append(.resume)
    }

    func stop() throws {
        events.append(.stop)
        if let stopError {
            throw stopError
        }
    }
}
