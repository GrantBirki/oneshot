import AppKit
import UniformTypeIdentifiers

enum CaptureSessionState: Equatable {
    case idle
    case selecting
    case windowSelecting
    case scrolling
    case processing
}

struct CaptureSessionTracker {
    private(set) var state: CaptureSessionState = .idle

    mutating func begin(_ nextState: CaptureSessionState) -> Bool {
        guard state == .idle else {
            return false
        }
        state = nextState
        return true
    }

    mutating func transition(to nextState: CaptureSessionState) {
        state = nextState
    }

    mutating func finish(_ completedState: CaptureSessionState) {
        if state == completedState || state == .processing {
            state = .idle
        }
    }

    mutating func reset() {
        state = .idle
    }
}

enum CaptureError: LocalizedError, Sendable {
    case captureFailed(String)
    case encodingFailed(String)
    case scrollingRequiresSingleDisplay

    var errorDescription: String? {
        switch self {
        case let .captureFailed(message), let .encodingFailed(message):
            message
        case .scrollingRequiresSingleDisplay:
            "Scrolling capture must stay on one display."
        }
    }
}

struct PreviewActionCancelled: Error {}

@MainActor
final class CaptureManager {
    private let settings: SettingsStore
    private let selectionOverlay = SelectionOverlayController()
    private let windowOverlay = WindowCaptureOverlayController()
    private let outputCoordinator: OutputCoordinator
    private let previewController: PreviewController
    private let scrollingCaptureSession: ScrollingCaptureSession
    private let scrollingOverlay = ScrollingCaptureOverlayController()
    private var sessionTracker = CaptureSessionTracker()
    private var preparationTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var activeOutput: ScreenshotOutput?
    private var clipboardChangeCount = 0
    private var displayRevision = 0

    var onScrollingCaptureStateChange: ((Bool) -> Void)?

    var hasPendingTerminationWork: Bool {
        activeOutput != nil || captureTask != nil || scrollingCaptureSession.isActive
    }

    init(
        settings: SettingsStore,
        scrollingCaptureSession: ScrollingCaptureSession = ScrollingCaptureSession(),
        outputCoordinator: OutputCoordinator? = nil,
    ) {
        self.scrollingCaptureSession = scrollingCaptureSession
        self.settings = settings
        previewController = PreviewController()
        self.outputCoordinator = outputCoordinator ?? OutputCoordinator(settings: settings)
        NotificationCenter.default.addObserver(
            self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil,
        )
        self.outputCoordinator.setScheduledSaveFailureHandler { [weak self] id, error in
            guard let self, activeOutput?.id == id else { return }
            previewController.showRecovery(for: error)
        }
        self.outputCoordinator.setSaveHandler { [weak self] id, _ in
            guard let self, activeOutput?.id == id else { return }
            previewController.setSavedState(true)
        }
    }

    func preparePreviewForCapture() async -> Bool {
        if let output = activeOutput, let error = output.copyFailure,
           output.replacement == .discard || output.timeoutBehavior == .discard,
           await !outputCoordinator.isSaved(id: output.id)
        {
            previewController.showRecovery(for: error, retryTitle: "Save")
            return false
        }
        return await previewController.prepareForCapture()
    }

    func captureSelection() {
        guard ScreenCapturePermission.ensureAccess() else { return }
        prepareForCapture { [weak self] in
            self?.startSelectionCapture()
        }
    }

    func captureFullScreen() {
        guard ScreenCapturePermission.ensureAccess() else { return }
        prepareForCapture { [weak self] in
            self?.startFullScreenCapture()
        }
    }

    func captureWindow() {
        guard ScreenCapturePermission.ensureAccess() else { return }
        prepareForCapture { [weak self] in
            self?.startWindowCapture()
        }
    }

    func captureScrolling() {
        if sessionTracker.state == .scrolling || scrollingCaptureSession.isActive {
            scrollingCaptureSession.stop()
            return
        }
        guard ScreenCapturePermission.ensureAccess() else { return }
        prepareForCapture { [weak self] in
            self?.startScrollingSelection()
        }
    }

    func startScrollingSession(rect: CGRect) -> Bool {
        let started = scrollingCaptureSession.start(rect: rect) { [weak self] result in
            self?.finishScrollingCapture(result, anchorRect: rect)
        }
        guard started else { return false }
        sessionTracker.transition(to: .scrolling)
        updateScrollingCaptureState(isActive: true)
        return true
    }

    func cancelTermination() {
        previewController.cancelTermination()
        if sessionTracker.state == .idle {
            previewController.restoreAfterCapture()
        }
    }

    func prepareForTermination(
        confirmQuit: @MainActor (String) -> Bool = CaptureManager.confirmUnsavedQuit,
    ) async -> Bool {
        previewController.beginTermination()
        preparationTask?.cancel()
        preparationTask = nil

        switch sessionTracker.state {
        case .selecting:
            selectionOverlay.cancel()
            sessionTracker.reset()
        case .windowSelecting:
            windowOverlay.cancel()
            sessionTracker.reset()
        case .scrolling:
            // The session callback starts captureTask, which must finish before the pending save.
            guard await scrollingCaptureSession.stopAndWait(timeout: .seconds(5)) else {
                return quitWithPendingWork("OneShot is still finishing the scrolling screenshot.", confirmQuit)
            }
        case .idle, .processing:
            break
        }

        if let captureTask, await !waitForTask(captureTask, timeout: .seconds(5)) {
            return quitWithPendingWork("OneShot is still processing a screenshot.", confirmQuit)
        }
        if await !previewController.waitForCurrentAction(timeout: .seconds(5)) {
            return quitWithPendingWork("OneShot is still finishing a screenshot action.", confirmQuit)
        }

        guard let output = activeOutput else { return true }
        return await resolveOnQuit(output, confirmQuit: confirmQuit)
    }

    private func resolveOnQuit(_ output: ScreenshotOutput, confirmQuit: @MainActor (String) -> Bool) async -> Bool {
        if output.timeoutBehavior == .discard {
            // Keep the preview until quit commits, in case audio cleanup cancels it.
            if output.copyStatus == .copied {
                return true
            }
            if await outputCoordinator.isSaved(id: output.id) {
                return true
            }
            let message = "The screenshot was not copied. Your preview is set to discard without saving."
            let reason = output.copyFailure?.localizedDescription ?? message
            previewController.showRecovery(for: CaptureError.captureFailed(reason), retryTitle: "Save")
            return quitWithPendingWork(reason, confirmQuit)
        }
        do {
            try await saveAndComplete(id: output.id)
            previewController.hide()
            return true
        } catch {
            previewController.restoreAfterCapture()
            previewController.showRecovery(for: error)
            return quitWithPendingWork(error.localizedDescription, confirmQuit)
        }
    }

    private func quitWithPendingWork(_ reason: String, _ confirm: @MainActor (String) -> Bool) -> Bool {
        if confirm(reason) {
            return true
        }
        cancelTermination()
        return false
    }

    private static func confirmUnsavedQuit(_ reason: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit without saving this screenshot?"
        alert.informativeText = reason + " Cancel to keep it open. Quitting may discard the only copy."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func cleanup() {
        preparationTask?.cancel()
        preparationTask = nil
        captureTask?.cancel()
        captureTask = nil
        previewController.cancelCurrentAction()
        selectionOverlay.cancel()
        windowOverlay.cancel()
        scrollingCaptureSession.cancel()
        scrollingOverlay.hide()
        previewController.hide()
        sessionTracker.reset()
        updateScrollingCaptureState(isActive: false)
    }
}

private extension CaptureManager {
    @objc func displaysChanged(_: Notification) {
        displayRevision += 1
        switch sessionTracker.state {
        case .selecting, .windowSelecting:
            selectionOverlay.cancel()
            windowOverlay.cancel()
            finishSession(sessionTracker.state)
            presentCaptureFailure("The display layout changed. Select the area or window again.")
        case .scrolling:
            scrollingCaptureSession.displayChanged()
        case .processing, .idle:
            break
        }
    }

    func displaysUnchanged(since revision: Int) -> Bool {
        guard revision == displayRevision else {
            presentCaptureFailure("The display layout changed during capture. Please try again.")
            return false
        }
        return true
    }

    func presentDisplayCaptureFailure(rect: CGRect?) {
        if let rect, ScreenCaptureService.exceedsCaptureLimit(rect: rect) {
            presentCaptureFailure("This area is too large. Select a smaller area or capture one display at a time.")
        } else {
            presentCaptureFailure("OneShot could not capture the selected display area. Please try again.")
        }
    }

    func prepareForCapture(_ operation: @escaping @MainActor () -> Void) {
        guard preparationTask == nil, sessionTracker.state == .idle else {
            rejectConcurrentCapture()
            return
        }

        clipboardChangeCount = NSPasteboard.general.changeCount
        preparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let canProceed = await preparePreviewForCapture()
            preparationTask = nil
            guard canProceed, !Task.isCancelled else { return }
            operation()
        }
    }

    func startSelectionCapture() {
        guard beginSession(.selecting) else { return }
        AccessibilityAnnouncer.announce("Selection capture started")
        selectionOverlay.beginSelection(
            showSelectionCoordinates: settings.showSelectionCoordinates,
            visualCue: settings.selectionVisualCue,
            dimmingMode: settings.selectionDimmingMode,
            selectionDimmingColor: settings.selectionDimmingColor,
        ) { [weak self] selection in
            guard let self else { return }
            guard let selection else {
                finishSession(.selecting)
                return
            }
            sessionTracker.transition(to: .processing)
            let revision = displayRevision
            captureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    captureTask = nil
                    finishSession(.processing)
                }
                guard let image = await ScreenCaptureService.capture(
                    rect: selection.rect,
                    excludingWindowIDs: selection.excludeWindowIDs,
                ) else {
                    presentDisplayCaptureFailure(rect: selection.rect)
                    return
                }
                guard displaysUnchanged(since: revision) else { return }
                await handleCapture(image, displaySize: selection.rect.size, anchorRect: selection.rect)
            }
        }
    }

    func startFullScreenCapture() {
        guard beginSession(.processing) else { return }
        let revision = displayRevision
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                captureTask = nil
                finishSession(.processing)
            }
            guard let image = await ScreenCaptureService.captureFullScreen() else {
                presentDisplayCaptureFailure(rect: ScreenFrameHelper.allScreensFrame())
                return
            }
            guard displaysUnchanged(since: revision) else { return }
            let frame = ScreenFrameHelper.allScreensFrame()
            let size = frame?.size ?? NSSize(width: image.width, height: image.height)
            await handleCapture(image, displaySize: size, anchorRect: frame)
        }
    }

    func startWindowCapture() {
        guard beginSession(.windowSelecting) else { return }
        AccessibilityAnnouncer.announce("Window capture started")
        windowOverlay.beginSelection { [weak self] windowInfo in
            guard let self else { return }
            guard let windowInfo else {
                finishSession(.windowSelecting)
                return
            }
            sessionTracker.transition(to: .processing)
            let revision = displayRevision
            captureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    captureTask = nil
                    finishSession(.processing)
                }
                guard let image = await ScreenCaptureService.capture(windowID: windowInfo.id) else {
                    presentCaptureFailure("OneShot could not capture the selected window. It may have closed or moved.")
                    return
                }
                guard displaysUnchanged(since: revision) else { return }
                await handleCapture(image, displaySize: windowInfo.bounds.size, anchorRect: windowInfo.bounds)
            }
        }
    }

    func startScrollingSelection() {
        guard beginSession(.selecting) else { return }
        AccessibilityAnnouncer.announce("Scrolling capture started. Scroll downward and use Stop when finished.")
        selectionOverlay.beginSelection(
            showSelectionCoordinates: settings.showSelectionCoordinates,
            visualCue: settings.selectionVisualCue,
            dimmingMode: settings.selectionDimmingMode,
            selectionDimmingColor: settings.selectionDimmingColor,
        ) { [weak self] selection in
            guard let self else { return }
            guard let selection else {
                finishSession(.selecting)
                return
            }
            let rect = selection.rect
            let preflight = ScreenCaptureService.preflightScrollingCapture(rect: rect)
            guard preflight == .ready else {
                finishSession(.selecting)
                if preflight == .multipleDisplays {
                    presentCaptureFailure(CaptureError.scrollingRequiresSingleDisplay.localizedDescription)
                } else {
                    presentCaptureFailure("The scrolling capture selection is not valid.")
                }
                return
            }
            guard startScrollingSession(rect: rect) else {
                finishSession(.selecting)
                presentCaptureFailure("Scrolling capture could not be started.")
                return
            }
            scrollingOverlay.show(selectionRect: rect) { [weak self] in
                self?.scrollingCaptureSession.stop()
            }
        }
    }

    func finishScrollingCapture(_ result: ScrollingCaptureResult, anchorRect: CGRect) {
        scrollingOverlay.hide()
        updateScrollingCaptureState(isActive: false)
        guard result.reason != .cancelled, let image = result.image else {
            finishSession(.scrolling)
            if result.reason != .cancelled {
                presentCaptureFailure("OneShot could not capture any scrolling content.")
            }
            return
        }

        sessionTracker.transition(to: .processing)
        let displaySize = displaySize(for: image, baseRect: anchorRect)
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                captureTask = nil
                finishSession(.processing)
            }
            await handleCapture(image, displaySize: displaySize, anchorRect: anchorRect)
            switch result.reason {
            case .limitReached:
                UserErrorPresenter.show(
                    title: "Scrolling Capture Reached Its Limit",
                    message: "OneShot kept the content captured so far. Start a new capture for the remaining content.",
                )
            case .captureFailed:
                UserErrorPresenter.show(
                    title: "Scrolling Capture Stopped",
                    message: "The next frame failed. OneShot kept the screenshot through the last good frame.",
                )
            case .alignmentLost:
                UserErrorPresenter.show(
                    title: "Scrolling Capture Lost Its Place",
                    message: "OneShot kept the matching frames. Start there and scroll more slowly.",
                )
            case .displayChanged:
                UserErrorPresenter.show(
                    title: "Display Changed",
                    message: "OneShot kept the content captured so far. Select the area again to continue.",
                )
            case .userStopped, .cancelled:
                break
            }
        }
    }

    func handleCapture(_ image: CGImage, displaySize: NSSize, anchorRect: CGRect?) async {
        let signpostID = AppSignpost.begin("Capture process")
        defer { AppSignpost.end("Capture process", id: signpostID) }
        do {
            let widthScale = displaySize.width > 0 ? CGFloat(image.width) / displaySize.width : 1
            let heightScale = displaySize.height > 0 ? CGFloat(image.height) / displaySize.height : 1
            let scale = max(widthScale, heightScale, 1)
            let captured = try await CapturedImage(
                cgImage: image, displaySize: displaySize, scale: scale, preparePreview: settings.previewEnabled,
            )
            guard !Task.isCancelled, await previewController.resolveForReplacement() else { return }
            ScreenshotSoundPlayer.play(
                sound: settings.shutterSound,
                volume: settings.shutterSoundVolume,
                isEnabled: settings.shutterSoundEnabled,
            )
            if settings.previewEnabled {
                await handleCaptureWithPreview(captured, anchorRect: anchorRect)
            } else {
                await handleCaptureWithoutPreview(captured, anchorRect: anchorRect)
            }
        } catch {
            AppLog.capture.error("Failed to encode screenshot: \(String(describing: error), privacy: .private)")
            presentCaptureFailure("OneShot captured the screen but could not encode the image.")
        }
    }

    func handleCaptureWithPreview(_ captured: CapturedImage, anchorRect: CGRect?) async {
        let previewTimeout = settings.previewTimeout
        let output = await outputCoordinator.begin(
            pngData: captured.pngData,
            scheduleSave: PreviewSaveScheduler.shouldScheduleSave(previewTimeout: previewTimeout),
            clipboardChangeCount: clipboardChangeCount,
        )
        activeOutput = output
        let request = makePreviewRequest(captured: captured, output: output, anchorRect: anchorRect)
        let failure = output.timeoutBehavior == .discard ? output.copyFailure : nil
        if await previewController.show(request, copyFailure: failure) {
            await previewController.setSavedState(outputCoordinator.isSaved(id: output.id))
        }
    }

    func handleCaptureWithoutPreview(_ captured: CapturedImage, anchorRect: CGRect?) async {
        switch settings.previewDisabledOutputBehavior {
        case .saveToDisk:
            let output = await outputCoordinator.begin(
                pngData: captured.pngData, scheduleSave: false, clipboardChangeCount: clipboardChangeCount,
            )
            activeOutput = output
            do {
                try await saveAndComplete(id: output.id)
            } catch {
                let request = makePreviewRequest(captured: captured, output: output, anchorRect: anchorRect)
                _ = await previewController.show(request)
                previewController.showRecovery(for: error)
            }
        case .clipboardOnly:
            await outputCoordinator.copyClipboardOnly(
                pngData: captured.pngData, changeCount: clipboardChangeCount,
            ) { error in
                let alert = NSAlert()
                alert.messageText = error.localizedDescription
                alert.informativeText = "Copy this screenshot to replace the current clipboard, or discard it."
                alert.addButton(withTitle: "Copy Screenshot")
                alert.addButton(withTitle: "Discard Screenshot").hasDestructiveAction = true
                return alert.runModal() == .alertFirstButtonReturn
            }
        }
    }

    func makePreviewRequest(captured: CapturedImage, output: ScreenshotOutput, anchorRect: CGRect?) -> PreviewRequest {
        let saveID = output.id
        let save: PreviewRequest.Action = { [weak self] in try await self?.saveAndComplete(id: saveID) }
        let discard: PreviewRequest.Action = { [weak self] in try await self?.discardAndComplete(id: saveID) }
        let autoDismissAction: PreviewRequest.Action? = switch output.timeoutBehavior {
        case .saveToDisk: save
        case .discard: discard
        case nil: nil
        }
        return PreviewRequest(
            image: captured.previewImage,
            pngData: captured.pngData,
            filenamePrefix: settings.filenamePrefix,
            timeout: output.timeout,
            onSave: save,
            onDiscard: discard,
            onOpen: { [weak self] in
                guard let self else { return }
                let result = try await outputCoordinator.finalize(id: saveID)
                guard NSWorkspace.shared.open(result.url) else {
                    throw PreviewOpenError.failed
                }
                await outputCoordinator.finish(id: saveID)
                clearActiveOutput(id: saveID)
            },
            onSaveAs: { [weak self] in
                guard let self else { return }
                guard let url = chooseSaveURL() else {
                    throw PreviewActionCancelled()
                }
                _ = try await outputCoordinator.saveAndFinish(id: saveID, destination: .file(url))
                clearActiveOutput(id: saveID)
            },
            onCopy: { [weak self] in
                guard let self else { return }
                try await outputCoordinator.copy(id: saveID)
                if activeOutput?.id == saveID {
                    activeOutput?.copyStatus = .copied
                }
            },
            onReveal: { [weak self] in
                guard let self else { return }
                let result = try await outputCoordinator.finalize(id: saveID)
                NSWorkspace.shared.activateFileViewerSelecting([result.url])
            },
            onDismiss: { [weak self] in
                guard let self else { return }
                await outputCoordinator.finish(id: saveID)
                clearActiveOutput(id: saveID)
            },
            replacementBehavior: output.replacement,
            onAutoDismiss: autoDismissAction,
            anchorRect: anchorRect,
        )
    }

    func saveAndComplete(id: UUID) async throws {
        _ = try await outputCoordinator.saveAndFinish(id: id)
        clearActiveOutput(id: id)
    }

    func discardAndComplete(id: UUID) async throws {
        try await outputCoordinator.discard(id: id)
        clearActiveOutput(id: id)
    }

    func clearActiveOutput(id: UUID) {
        if activeOutput?.id == id {
            activeOutput = nil
        }
    }

    func chooseSaveURL() -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = FilenameFormatter.makeFilename(prefix: settings.filenamePrefix)
        panel.directoryURL = settings.saveDirectory?.verifiedURL
        return panel.runModal() == .OK ? panel.url : nil
    }

    func displaySize(for image: CGImage, baseRect: CGRect) -> NSSize {
        guard baseRect.width > 0 else {
            return NSSize(width: image.width, height: image.height)
        }
        let scale = CGFloat(image.width) / baseRect.width
        let height = scale > 0 ? CGFloat(image.height) / scale : CGFloat(image.height)
        return NSSize(width: baseRect.width, height: height)
    }

    func updateScrollingCaptureState(isActive: Bool) {
        onScrollingCaptureStateChange?(isActive)
    }

    func beginSession(_ state: CaptureSessionState) -> Bool {
        guard sessionTracker.begin(state) else {
            rejectConcurrentCapture()
            return false
        }
        return true
    }

    func finishSession(_ state: CaptureSessionState) {
        sessionTracker.finish(state)
        previewController.restoreAfterCapture()
    }

    func rejectConcurrentCapture() {
        NSSound.beep()
        AccessibilityAnnouncer.announce("OneShot is already capturing or resolving a screenshot")
    }

    func presentCaptureFailure(_ message: String) {
        UserErrorPresenter.showCaptureFailure(message)
    }

    func waitForTask(_ task: Task<Void, Never>, timeout: Duration) async -> Bool {
        await TaskCompletionRace.wait(for: task, timeout: timeout)
    }
}

@MainActor
enum TaskCompletionRace {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    static func wait(
        for task: Task<Void, Never>,
        timeout: Duration,
        sleeper: @escaping Sleep = { try await Task.sleep(for: $0) },
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let gate = TaskCompletionGate(continuation: continuation)
            Task { @MainActor in
                await task.value
                gate.resolve(true)
            }
            Task { @MainActor in
                do {
                    try await sleeper(timeout)
                    gate.resolve(false)
                } catch {
                    // The caller owns the task being observed. A cancelled timeout
                    // must not be mistaken for successful task completion.
                }
            }
        }
    }
}

@MainActor
private final class TaskCompletionGate {
    private var continuation: CheckedContinuation<Bool, Never>?

    init(continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resolve(_ completed: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: completed)
    }
}

enum PreviewSaveScheduler {
    static func shouldScheduleSave(previewTimeout: TimeInterval?) -> Bool {
        previewTimeout == nil
    }
}
