import AppKit

struct SavedOutput: Equatable, Sendable {
    let id: UUID
    let url: URL
    let wasAlreadySaved: Bool
}

struct ScreenshotOutput {
    enum CopyStatus: Equatable {
        case disabled, copied, failed(ClipboardError)
    }

    let id = UUID()
    let timeout: TimeInterval?
    let timeoutBehavior: PreviewAutoDismissBehavior?
    let replacement: PreviewReplacementBehavior
    var copyStatus: CopyStatus = .disabled

    var copyFailure: ClipboardError? {
        if case let .failed(error) = copyStatus {
            return error
        }
        return nil
    }

    @MainActor
    init(settings: SettingsStore) {
        timeout = settings.previewEnabled ? settings.previewTimeout : nil
        timeoutBehavior = timeout == nil ? nil : settings.previewAutoDismissBehavior
        replacement = settings.previewEnabled ? settings.previewReplacementBehavior : .saveImmediately
    }
}

enum OutputDestination: Equatable, Sendable {
    case configured
    case file(URL)
}

enum OutputError: LocalizedError, Sendable {
    case missingOutput
    case saveFailed(String)
    case deleteFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingOutput:
            "The screenshot is no longer available."
        case .saveFailed:
            "The screenshot could not be saved."
        case .deleteFailed:
            "The saved screenshot could not be deleted."
        }
    }

    var failureReason: String? {
        switch self {
        case .missingOutput:
            nil
        case let .saveFailed(reason), let .deleteFailed(reason):
            reason
        }
    }
}

actor OutputStore {
    typealias SaveFile = @Sendable (Data, SaveDirectory, String) throws -> SavedScreenshot
    typealias DeleteFile = @Sendable (SavedScreenshot) throws -> Void

    private struct PendingOutput: Sendable {
        let pngData: Data
        let snapshot: OutputSettingsSnapshot
        var savedFile: SavedScreenshot?
    }

    private var outputs: [UUID: PendingOutput] = [:]
    private let saveFile: SaveFile
    private let deleteFile: DeleteFile

    init(
        saveFile: @escaping SaveFile = { data, directory, filename in
            try FileSaveService.save(pngData: data, to: directory, filename: filename)
        },
        deleteFile: @escaping DeleteFile = { try $0.discard() },
    ) {
        self.saveFile = saveFile
        self.deleteFile = deleteFile
    }

    func insert(id: UUID, pngData: Data, snapshot: OutputSettingsSnapshot) {
        outputs[id] = PendingOutput(pngData: pngData, snapshot: snapshot, savedFile: nil)
    }

    func pngData(id: UUID) throws(OutputError) -> Data {
        guard let output = outputs[id] else {
            throw .missingOutput
        }
        return output.pngData
    }

    func save(id: UUID, date: Date) throws(OutputError) -> SavedOutput {
        guard var output = outputs[id] else { throw .missingOutput }
        do {
            if let saved = output.savedFile, try saved.isCurrent() {
                return SavedOutput(id: id, url: saved.url, wasAlreadySaved: true)
            }
            guard let directory = output.snapshot.directory else { throw CocoaError(.fileNoSuchFile) }
            let filename = FilenameFormatter.makeFilename(prefix: output.snapshot.filenamePrefix, date: date)
            let saved = try saveFile(output.pngData, directory, filename)
            output.savedFile = saved
            outputs[id] = output
            return SavedOutput(id: id, url: saved.url, wasAlreadySaved: false)
        } catch {
            throw .saveFailed(String(describing: error))
        }
    }

    func saveAndFinish(
        id: UUID,
        destination: OutputDestination,
        date: Date,
    ) throws(OutputError) -> SavedOutput {
        let result: SavedOutput
        switch destination {
        case .configured:
            result = try save(id: id, date: date)
        case let .file(url):
            guard let output = outputs[id] else { throw .missingOutput }
            do {
                let saved = try FileSaveService.save(pngData: output.pngData, toFile: url, replaceExisting: true)
                result = SavedOutput(id: id, url: saved, wasAlreadySaved: false)
            } catch {
                throw .saveFailed(String(describing: error))
            }
        }
        outputs.removeValue(forKey: id)
        return result
    }

    func finish(id: UUID) {
        outputs.removeValue(forKey: id)
    }

    func discard(id: UUID) throws(OutputError) {
        guard let output = outputs[id] else { return }
        if let saved = output.savedFile {
            do {
                try deleteFile(saved)
            } catch where Self.isMissingFileError(error) {
                // The requested terminal state has already been reached.
            } catch {
                throw .deleteFailed(String(describing: error))
            }
        }
        outputs.removeValue(forKey: id)
    }

    func pendingCount() -> Int {
        outputs.count
    }

    func isSaved(id: UUID) -> Bool {
        (try? outputs[id]?.savedFile?.isCurrent()) == true
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain,
           error.code == CocoaError.fileNoSuchFile.rawValue
           || error.code == CocoaError.fileReadNoSuchFile.rawValue
        {
            return true
        }
        if error.domain == NSPOSIXErrorDomain,
           error.code == Int(POSIXErrorCode.ENOENT.rawValue)
        {
            return true
        }
        guard let underlyingError = error.userInfo[NSUnderlyingErrorKey] as? Error else {
            return false
        }
        return isMissingFileError(underlyingError)
    }
}

@MainActor
final class OutputCoordinator {
    typealias ClipboardCopy = @MainActor @Sendable (Data, Int?) async throws -> Void
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private let settings: SettingsStore
    private let dateProvider: @Sendable () -> Date
    private let clipboardCopy: ClipboardCopy
    private let sleeper: Sleep
    private var onSave: ((UUID, URL) -> Void)?
    private var onScheduledSaveFailure: ((UUID, OutputError) -> Void)?
    private let store: OutputStore
    private var scheduledTasks: [UUID: Task<Void, Never>] = [:]

    init(
        settings: SettingsStore,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        clipboardCopy: @escaping ClipboardCopy = { data, count in
            try await ClipboardService.copy(pngData: data, expectedChangeCount: count)
        },
        sleeper: @escaping Sleep = { duration in try await Task.sleep(for: duration) },
        onSave: ((UUID, URL) -> Void)? = nil,
        onScheduledSaveFailure: ((UUID, OutputError) -> Void)? = nil,
        store: OutputStore = OutputStore(),
    ) {
        self.settings = settings
        self.dateProvider = dateProvider
        self.clipboardCopy = clipboardCopy
        self.sleeper = sleeper
        self.onSave = onSave
        self.onScheduledSaveFailure = onScheduledSaveFailure
        self.store = store
    }

    func begin(pngData: Data, scheduleSave: Bool = true, clipboardChangeCount: Int? = nil) async -> ScreenshotOutput {
        let snapshot = OutputSettingsSnapshot(settings: settings)
        var output = ScreenshotOutput(settings: settings)
        let id = output.id
        await store.insert(id: id, pngData: pngData, snapshot: snapshot)

        if snapshot.autoCopyToClipboard {
            do {
                try await clipboardCopy(pngData, clipboardChangeCount)
                output.copyStatus = .copied
            } catch {
                output.copyStatus = .failed(error as? ClipboardError ?? .writeFailed)
                AppLog.output.error("Failed to copy screenshot to the clipboard: \(String(describing: error), privacy: .private)")
                AccessibilityAnnouncer.announce("Screenshot could not be copied to the clipboard")
            }
        }

        if scheduleSave {
            scheduleSaveTask(id: id, delay: snapshot.saveDelaySeconds)
        }
        return output
    }

    func finalize(id: UUID) async throws(OutputError) -> SavedOutput {
        cancelScheduledSave(id: id)
        let signpostID = AppSignpost.begin("File save")
        defer { AppSignpost.end("File save", id: signpostID) }

        do {
            let result = try await store.save(id: id, date: dateProvider())
            if !result.wasAlreadySaved {
                onSave?(id, result.url)
            }
            return result
        } catch {
            log(error)
            throw error
        }
    }

    func finish(id: UUID) async {
        cancelScheduledSave(id: id)
        await store.finish(id: id)
    }

    func saveAndFinish(
        id: UUID,
        destination: OutputDestination = .configured,
    ) async throws(OutputError) -> SavedOutput {
        cancelScheduledSave(id: id)
        let signpostID = AppSignpost.begin("File save")
        defer { AppSignpost.end("File save", id: signpostID) }

        do {
            let result = try await store.saveAndFinish(id: id, destination: destination, date: dateProvider())
            if !result.wasAlreadySaved {
                onSave?(id, result.url)
            }
            return result
        } catch {
            log(error)
            throw error
        }
    }

    func copy(id: UUID) async throws {
        let changeCount = NSPasteboard.general.changeCount
        let data = try await store.pngData(id: id)
        try await clipboardCopy(data, changeCount)
    }

    func copyClipboardOnly(pngData: Data, changeCount: Int, shouldRetry: (Error) -> Bool) async {
        var expected: Int? = changeCount
        while !Task.isCancelled {
            do {
                try await clipboardCopy(pngData, expected)
                return
            } catch {
                guard !Task.isCancelled, shouldRetry(error) else { return }
                // The user explicitly chose to replace the current clipboard. Guard the new copy too.
                expected = nil
            }
        }
    }

    func discard(id: UUID) async throws(OutputError) {
        cancelScheduledSave(id: id)
        do {
            try await store.discard(id: id)
        } catch {
            log(error)
            throw error
        }
    }

    func pendingOutputCountForTesting() async -> Int {
        await store.pendingCount()
    }

    func isSaved(id: UUID) async -> Bool {
        await store.isSaved(id: id)
    }

    func setScheduledSaveFailureHandler(_ handler: @escaping (UUID, OutputError) -> Void) {
        onScheduledSaveFailure = handler
    }

    func setSaveHandler(_ handler: @escaping (UUID, URL) -> Void) {
        onSave = handler
    }

    private func scheduleSaveTask(id: UUID, delay: Double) {
        let duration = Duration.seconds(max(delay, 0))
        scheduledTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if duration > .zero {
                    try await sleeper(duration)
                }
                try Task.checkCancellation()
                let result = try await store.save(id: id, date: dateProvider())
                if !result.wasAlreadySaved {
                    onSave?(id, result.url)
                }
            } catch is CancellationError {
                return
            } catch let error as OutputError {
                log(error)
                onScheduledSaveFailure?(id, error)
            } catch {
                let outputError = OutputError.saveFailed(String(describing: error))
                log(outputError)
                onScheduledSaveFailure?(id, outputError)
            }
            scheduledTasks.removeValue(forKey: id)
        }
    }

    private func cancelScheduledSave(id: UUID) {
        scheduledTasks.removeValue(forKey: id)?.cancel()
    }

    private func log(_ error: OutputError) {
        AppLog.output.error("Output operation failed: \(error.failureReason ?? error.localizedDescription, privacy: .private)")
        AccessibilityAnnouncer.announce(error.localizedDescription)
    }
}

struct OutputSettingsSnapshot: Sendable {
    let autoCopyToClipboard: Bool
    let saveDelaySeconds: Double
    let directory: SaveDirectory?
    let filenamePrefix: String

    @MainActor
    init(settings: SettingsStore) {
        autoCopyToClipboard = settings.autoCopyToClipboard
        saveDelaySeconds = settings.saveDelaySeconds
        directory = settings.saveDirectory
        filenamePrefix = settings.filenamePrefix
    }
}
