import AppKit
import AVFAudio
@testable import OneShot
import XCTest

@MainActor
final class AudioRecoveryTests: XCTestCase {
    private let files = FileManager.default
    private let recorder = TestRecorder()
    private let settings = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)

    func testReadFailureKeepsTakeForRetryAndExport() async throws {
        let output = try makeFolder()
        defer { try? files.removeItem(at: output) }
        settings.saveLocationOption = .custom
        XCTAssertTrue(settings.selectCustomFolder(output.path))
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        recorder.stopError = .inputChanged
        await controller.perform(.record)
        let url = try XCTUnwrap(recorder.url)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        await controller.perform(.stop)
        XCTAssertEqual(controller.state.phase, .readFailed)
        XCTAssertTrue(controller.hasUnsavedRecording)
        XCTAssertTrue(files.fileExists(atPath: url.path))
        await controller.perform(.record)
        await controller.perform(.retry)
        XCTAssertEqual(controller.state.phase, .readFailed)
        XCTAssertFalse(controller.confirmTermination { false })

        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        await controller.perform(.retry)
        XCTAssertEqual(controller.state.phase, .review)
        XCTAssertEqual(controller.state.message, AudioRecordingError.inputChanged.localizedDescription)
        XCTAssertEqual(controller.state.selection, 0 ..< 1024)
        await controller.perform(.save)
        let saved = try XCTUnwrap(files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try AVAudioFile(forReading: saved).length, 1024)
        XCTAssertFalse(files.fileExists(atPath: url.path))
        XCTAssertFalse(controller.hasUnsavedRecording)
        XCTAssertEqual(recorder.events, [.record, .stop])
    }

    func testUnreadableTakeCanBeDiscardedAndDeletionRetried() async throws {
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        await controller.perform(.record)
        let url = try XCTUnwrap(recorder.url)
        try Data().write(to: url)
        await controller.perform(.stop)
        XCTAssertEqual(controller.state.phase, .readFailed)
        let folder = url.deletingLastPathComponent()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        await controller.perform(.discard)
        XCTAssertEqual(controller.state.phase, .cleanupFailed)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await controller.perform(.retry)
        XCTAssertEqual(controller.state.phase, .ready)
        XCTAssertFalse(files.fileExists(atPath: folder.path))
        XCTAssertEqual(recorder.events, [.record, .stop])
    }

    func testRetryAfterSavingTrimOnlyDeletesTheFullTake() async throws {
        let output = try makeFolder()
        defer { try? files.removeItem(at: output) }
        settings.saveLocationOption = .custom
        XCTAssertTrue(settings.selectCustomFolder(output.path))
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        await controller.perform(.record)
        await controller.perform(.stop)
        await controller.perform(.trim(100 ..< 300))
        let url = try XCTUnwrap(recorder.url)
        let folder = url.deletingLastPathComponent()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        await controller.perform(.save)
        XCTAssertEqual(controller.state.phase, .cleanupFailed)
        XCTAssertFalse(controller.hasUnsavedRecording)
        XCTAssertTrue(controller.confirmTermination { false })
        XCTAssertFalse(controller.finishTermination { .cancel })
        XCTAssertEqual(controller.state.phase, .cleanupFailed)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 1024)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await controller.perform(.retry)
        XCTAssertEqual(controller.state.phase, .ready)
        XCTAssertFalse(files.fileExists(atPath: url.path))
        let saved = try files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(try AVAudioFile(forReading: XCTUnwrap(saved.first)).length, 200)
    }

    func testQuitDeletionFailurePreservesReviewAndRetriesBeforeExit() async throws {
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        await controller.perform(.record)
        await controller.perform(.stop)
        await controller.perform(.trim(100 ..< 300))
        let url = try XCTUnwrap(recorder.url)
        let folder = url.deletingLastPathComponent()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        XCTAssertTrue(controller.confirmTermination { true })
        await controller.pauseForTermination()
        XCTAssertFalse(controller.finishTermination { .cancel })
        XCTAssertEqual(controller.state.phase, .review)
        XCTAssertEqual(controller.state.selection, 100 ..< 300)
        XCTAssertTrue(controller.hasUnsavedRecording)

        XCTAssertTrue(controller.confirmTermination { true })
        var failures = 0
        XCTAssertTrue(controller.finishTermination {
            failures += 1
            guard failures == 1 else { return .cancel }
            XCTAssertEqual(chmod(folder.path, 0o700), 0)
            return .retry
        })
        XCTAssertEqual(failures, 1)
        XCTAssertFalse(files.fileExists(atPath: url.path))
        XCTAssertFalse(controller.hasUnsavedRecording)
    }

    func testQuitDeletionFailureStopsCaptureAndRequiresConsentToLeaveFullTake() async throws {
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        await controller.perform(.record)
        let url = try XCTUnwrap(recorder.url)
        let folder = url.deletingLastPathComponent()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            controller.cleanup()
        }
        XCTAssertTrue(controller.confirmTermination { true })
        XCTAssertFalse(controller.finishTermination { .cancel })
        XCTAssertEqual(recorder.events, [.record, .stop])
        XCTAssertEqual(controller.state.phase, .interrupted)
        await controller.perform(.retry)
        XCTAssertEqual(controller.state.selection, 0 ..< 1024)
        XCTAssertTrue(controller.confirmTermination { true })
        var asked = false
        XCTAssertTrue(controller.finishTermination {
            asked = true
            return .quitAnyway
        })
        XCTAssertTrue(asked)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 1024)
    }

    func testRecoverySkipsActiveTakeAndReviewsUnfinishedTakeOnlyOnce() async throws {
        let root = try makeFolder()
        defer { try? files.removeItem(at: root) }
        let live = try AudioRecordingFile(in: root)
        try recorder.start(at: live.url)
        let folder = try makeInterruptedFolder(in: root)
        let recovered = folder.appendingPathComponent("recording.caf")
        let unrelated = folder.appendingPathComponent("unrelated")
        try Data([1]).write(to: unrelated)
        try files.copyItem(at: live.url, to: recovered)
        let controller = AudioCaptureController(settings: settings, recorder: recorder)
        controller.recoverInterruptedRecordings(in: root)
        XCTAssertEqual(controller.state.phase, .interrupted)
        XCTAssertTrue(controller.hasUnsavedRecording)
        XCTAssertNil(AudioRecordingFile(recovering: folder))
        await controller.perform(.retry)
        XCTAssertEqual(controller.state.phase, .review)
        XCTAssertEqual(controller.state.selection, 0 ..< 1024)
        await controller.perform(.discard)
        XCTAssertEqual(controller.state.phase, .ready)
        XCTAssertFalse(files.fileExists(atPath: recovered.path))
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([1]))
        XCTAssertTrue(files.fileExists(atPath: live.url.path))
        XCTAssertEqual(recorder.events, [.record])
    }

    func testRecoveryRejectsSymlinksAndPublicFolders() throws {
        let root = try makeFolder()
        defer { try? files.removeItem(at: root) }
        let folder = try makeInterruptedFolder(in: root)
        let target = root.appendingPathComponent("other.caf")
        let url = folder.appendingPathComponent("recording.caf")
        try Data([1]).write(to: target)
        try files.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertNil(AudioRecordingFile(recovering: folder))
        try files.removeItem(at: url)
        try files.copyItem(at: target, to: url)
        let link = root.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertNil(AudioRecordingFile(recovering: link))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertNil(AudioRecordingFile(recovering: folder))
        XCTAssertEqual(try Data(contentsOf: target), Data([1]))
    }

    func testCloseOrQuitInvalidatesPendingPermissionEvenIfQuitIsCancelled() async {
        for quit in [false, true] {
            weak var pending: AudioCaptureController?
            let controller = AudioCaptureController(settings: settings, recorder: recorder) {
                if quit {
                    XCTAssertEqual(pending?.confirmTermination(), true)
                    pending?.cancelTermination()
                } else {
                    await pending?.perform(.close)
                }
                return true
            }
            pending = controller
            await controller.perform(.source(.both, microphoneUID: nil))
            await controller.perform(.record)
            XCTAssertEqual(controller.state.phase, .ready)
            XCTAssertTrue(recorder.events.isEmpty)
        }
    }

    private func makeFolder() throws -> URL {
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func makeInterruptedFolder(in root: URL) throws -> URL {
        // Recreate an unlocked session with the same layout a previous launch would leave behind.
        let folder = try AudioRecordingFile(in: root).url.deletingLastPathComponent()
        try files.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700],
        )
        return folder
    }
}
