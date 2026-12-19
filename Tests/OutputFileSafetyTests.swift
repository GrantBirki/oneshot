import Foundation
@testable import OneShot
import XCTest

final class OutputFileSafetyTests: XCTestCase {
    private let files = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suiteName = "OutputFileSafetyTests.\(UUID().uuidString)"
    private let replacement = Data("unrelated file".utf8)
    private var defaults: UserDefaults!
    private var settings: SettingsStore!
    private let pngData = makeTestPNGData()

    private var folder: URL {
        root.appendingPathComponent("Pictures/Shots")
    }

    private var moved: URL {
        root.appendingPathComponent("moved.png")
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settings = SettingsStore(defaults: defaults)
        settings.autoCopyToClipboard = false
        settings.saveLocationOption = .custom
        XCTAssertTrue(settings.selectCustomFolder(folder.path))
    }

    override func tearDown() {
        defaults?.removePersistentDomain(forName: suiteName)
        try? files.removeItem(at: root)
        super.tearDown()
    }

    @MainActor
    func testDiscardPreservesReplacementDirectoryAndContents() async throws {
        let (coordinator, saved) = try await moveEarlySave()
        try files.createDirectory(at: saved.url, withIntermediateDirectories: false)
        let child = saved.url.appendingPathComponent("keep.txt")
        try replacement.write(to: child)

        try await discardAndCheckCompletion(coordinator, id: saved.id)

        XCTAssertEqual(try Data(contentsOf: child), replacement)
        XCTAssertEqual(try Data(contentsOf: moved), pngData)
    }

    @MainActor
    func testDiscardPreservesReplacementSymlinkAndTarget() async throws {
        let (coordinator, saved) = try await moveEarlySave()
        try files.createSymbolicLink(at: saved.url, withDestinationURL: moved)

        try await discardAndCheckCompletion(coordinator, id: saved.id)

        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: saved.url.path), moved.path)
        XCTAssertEqual(try Data(contentsOf: moved), pngData)
    }

    @MainActor
    func testDiscardPreservesReplacementFile() async throws {
        let (coordinator, saved) = try await moveEarlySave()
        try replacement.write(to: saved.url)

        try await discardAndCheckCompletion(coordinator, id: saved.id)

        XCTAssertEqual(try Data(contentsOf: saved.url), replacement)
        XCTAssertEqual(try Data(contentsOf: moved), pngData)
    }

    @MainActor
    func testDiscardPreservesSameLengthEditToEarlySave() async throws {
        let (coordinator, id) = await beginCapture()
        let saved = try await coordinator.finalize(id: id)
        let edited = Data(repeating: 1, count: pngData.count)
        let handle = try FileHandle(forWritingTo: saved.url)
        try handle.write(contentsOf: edited)
        try handle.close()
        let current = await coordinator.isSaved(id: id)
        XCTAssertFalse(current)

        try await discardAndCheckCompletion(coordinator, id: id)

        XCTAssertEqual(try Data(contentsOf: saved.url), edited)
    }

    @MainActor
    func testSaveAndFinishPreservesTruncatedFileAndSavesFreshCopy() async throws {
        let (coordinator, id) = await beginCapture()
        let saved = try await coordinator.finalize(id: id)
        let handle = try FileHandle(forWritingTo: saved.url)
        try handle.truncate(atOffset: 0)
        try handle.close()

        let result = try await coordinator.saveAndFinish(id: id)

        XCTAssertNotEqual(result.url, saved.url)
        XCTAssertFalse(result.wasAlreadySaved)
        XCTAssertEqual(try Data(contentsOf: result.url), pngData)
        XCTAssertTrue(try Data(contentsOf: saved.url).isEmpty)
    }

    @MainActor
    func testDiscardSucceedsWhenEarlySaveIsGone() async throws {
        let (coordinator, saved) = try await moveEarlySave()

        try await discardAndCheckCompletion(coordinator, id: saved.id)

        XCTAssertEqual(try Data(contentsOf: moved), pngData)
    }

    @MainActor
    func testFinalizeDoesNotReuseOrOverwriteReplacementFile() async throws {
        let (coordinator, saved) = try await moveEarlySave()
        try replacement.write(to: saved.url)

        let result = try await coordinator.finalize(id: saved.id)
        XCTAssertNotEqual(result.url, saved.url)
        XCTAssertFalse(result.wasAlreadySaved)
        XCTAssertEqual(try Data(contentsOf: result.url), pngData)
        XCTAssertEqual(try Data(contentsOf: saved.url), replacement)
    }

    @MainActor
    func testSaveRejectsReplacementFolderAfterBegin() async throws {
        let (coordinator, id) = await beginCapture()
        try replaceFolder()

        try await assertSaveRejectsReplacement(coordinator, id: id)
    }

    @MainActor
    func testSaveRejectsSymlinkInPlaceOfAncestorAfterBegin() async throws {
        let (coordinator, id) = await beginCapture()
        let parent = folder.deletingLastPathComponent()
        try files.moveItem(at: parent, to: root.appendingPathComponent("original"))
        let target = root.appendingPathComponent("other")
        try files.createDirectory(at: target.appendingPathComponent("Shots"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: parent, withDestinationURL: target)

        try await assertSaveRejectsReplacement(coordinator, id: id)
    }

    @MainActor
    func testReloadingSettingsDoesNotApproveReplacementFolder() async throws {
        try replaceFolder()
        settings = SettingsStore(defaults: defaults)
        let (coordinator, id) = await beginCapture()

        try await assertSaveRejectsReplacement(coordinator, id: id)
    }

    @MainActor
    func testLegacyCustomPathRequiresConfirmationBeforeSaving() async throws {
        defaults.removeObject(forKey: SettingsStoreKeys.customFolderID)
        settings = SettingsStore(defaults: defaults)
        let (coordinator, id) = await beginCapture()
        try await assertSaveRejectsReplacement(coordinator, id: id)

        XCTAssertTrue(settings.selectCustomFolder(folder.path))
        settings = SettingsStore(defaults: defaults)
        let (confirmed, nextID) = await beginCapture()
        let saved = try await confirmed.saveAndFinish(id: nextID)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(saved.url.lastPathComponent)), pngData)
    }

    func testMissingFolderWithTrailingSpaceDoesNotSelectItsSibling() {
        XCTAssertFalse(settings.selectCustomFolder(folder.path + " "))
        XCTAssertFalse(settings.selectCustomFolder(folder.path + "\0suffix"))
    }

    @MainActor
    func testRejectedCustomFolderBlocksNewSavesUntilConfirmed() async throws {
        let (pending, previousID) = await beginCapture()
        let requested = root.appendingPathComponent("missing")
        XCTAssertFalse(settings.selectCustomFolder(requested.path))
        XCTAssertNil(settings.saveDirectory)
        let (coordinator, id) = await beginCapture()
        try await assertSaveRejectsReplacement(coordinator, id: id)

        let previous = try await pending.saveAndFinish(id: previousID)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(previous.url.lastPathComponent)), pngData)

        settings = SettingsStore(defaults: defaults)
        XCTAssertNil(settings.saveDirectory)
        settings.saveLocationOption = .downloads
        XCTAssertNotNil(settings.saveDirectory)
        settings.saveLocationOption = .custom
        XCTAssertNil(settings.saveDirectory)
        try files.createDirectory(at: requested, withIntermediateDirectories: false)
        XCTAssertTrue(settings.selectCustomFolder(requested.path))
        XCTAssertEqual(settings.saveDirectory?.verifiedURL?.path, requested.resolvingSymlinksInPath().path)
    }

    func testChangedParentDuringPublicationRollsBackOnlyTheNewScreenshot() throws {
        let directory = try XCTUnwrap(settings.saveDirectory).openForWriting()
        let url = folder.appendingPathComponent("screenshot.png")
        try pngData.write(to: url)
        let file = try PinnedFile(FileHandle(forReadingFrom: url))
        try replaceFolder()
        try replacement.write(to: url)

        XCTAssertThrowsError(try SavedScreenshot(url: url, directory: directory, file: file))

        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.appendingPathComponent("original").path), [])
        XCTAssertEqual(try Data(contentsOf: url), replacement)
    }

    @MainActor
    func testSavePreservesTrailingSpaceInSelectedFolderName() async throws {
        let selected = folder.deletingLastPathComponent().appendingPathComponent("Shots ")
        try files.createDirectory(at: selected, withIntermediateDirectories: false)
        XCTAssertTrue(settings.selectCustomFolder(selected.path))
        let (coordinator, id) = await beginCapture()

        let result = try await coordinator.saveAndFinish(id: id)

        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), [])
        let expected = selected.appendingPathComponent(result.url.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: expected), pngData)
    }

    @MainActor
    private func beginCapture() async -> (OutputCoordinator, UUID) {
        let coordinator = OutputCoordinator(settings: settings, clipboardCopy: { _, _ in })
        let id = await coordinator.begin(pngData: pngData, scheduleSave: false).id
        return (coordinator, id)
    }

    @MainActor
    private func discardAndCheckCompletion(_ coordinator: OutputCoordinator, id: UUID) async throws {
        try await coordinator.discard(id: id)
        let pending = await coordinator.pendingOutputCountForTesting()
        XCTAssertEqual(pending, 0)
    }

    @MainActor
    private func moveEarlySave() async throws -> (OutputCoordinator, SavedOutput) {
        let (coordinator, id) = await beginCapture()
        let saved = try await coordinator.finalize(id: id)
        try files.moveItem(at: saved.url, to: moved)
        return (coordinator, saved)
    }

    private func replaceFolder() throws {
        try files.moveItem(at: folder, to: root.appendingPathComponent("original"))
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    @MainActor
    private func assertSaveRejectsReplacement(_ coordinator: OutputCoordinator, id: UUID) async throws {
        do {
            _ = try await coordinator.finalize(id: id)
            XCTFail("Expected the configured save to reject the replacement folder")
        } catch OutputError.saveFailed {
            try await assertSaveAsRecoversPNG(coordinator, id: id)
        }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), [])
    }

    @MainActor
    private func assertSaveAsRecoversPNG(_ coordinator: OutputCoordinator, id: UUID) async throws {
        let recovery = root.appendingPathComponent("recovered.png")
        _ = try await coordinator.saveAndFinish(id: id, destination: .file(recovery))
        XCTAssertEqual(try Data(contentsOf: recovery), pngData)
        XCTAssertEqual(try files.attributesOfItem(atPath: recovery.path)[.posixPermissions] as? Int, 0o600)
    }
}
