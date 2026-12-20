import Cocoa
import Combine

enum LaunchContext: Equatable, Sendable {
    case foreground
    case loginItem

    static func current(event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent) -> LaunchContext {
        let descriptor = event?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem))
        return descriptor?.booleanValue == true ? .loginItem : .foreground
    }
}

@MainActor
final class AppController {
    private let settings: SettingsStore
    private let hotkeyManager: HotkeyManager
    private let captureManager: CaptureManager
    private let audioController: AudioCaptureController
    private let handlers: HotkeyHandlers
    private let menuBarController: MenuBarController
    private let settingsWindowController: SettingsWindowController
    private let launchAtLoginManager: LaunchAtLoginManager
    private let launchContext: LaunchContext
    private var cancellables = Set<AnyCancellable>()

    init(launchContext: LaunchContext = .current()) {
        self.launchContext = launchContext
        settings = SettingsStore()
        hotkeyManager = HotkeyManager()
        captureManager = CaptureManager(settings: settings)
        audioController = AudioCaptureController(settings: settings)
        settingsWindowController = SettingsWindowController(settings: settings)
        launchAtLoginManager = LaunchAtLoginManager()

        handlers = HotkeyHandlers(
            selection: { [weak captureManager] in captureManager?.captureSelection() },
            scrolling: { [weak captureManager] in captureManager?.captureScrolling() },
            window: { [weak captureManager] in captureManager?.captureWindow() },
            fullScreen: { [weak captureManager] in captureManager?.captureFullScreen() },
            audio: { [weak audioController] in audioController?.show() },
        )
        menuBarController = MenuBarController(
            handlers: handlers,
            onAbout: { [weak settingsWindowController] in settingsWindowController?.showAbout() },
            onSettings: { [weak settingsWindowController] in settingsWindowController?.show() },
            onQuit: { NSApp.terminate(nil) },
            hotkeyProvider: { [weak settings] action in
                guard let settings, settings.hotkeyRegistrationStatuses[action] == .registered else { return nil }
                return settings.hotkeyConfiguration[action]
            },
        )

        captureManager.onScrollingCaptureStateChange = { [weak menuBarController] isActive in
            menuBarController?.setScrollingCaptureActive(isActive)
        }
    }

    func start() {
        AppLog.app.info("OneShot AppController start")
        menuBarController.setVisible(!settings.menuBarIconHidden)
        menuBarController.start()
        observeSettings()
        maybeShowSettingsOnLaunch()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            audioController.recoverInterruptedRecordings()
        }
    }

    func showSettings() {
        settingsWindowController.show()
    }

    func prepareForTermination() async -> Bool {
        await audioController.pauseForTermination()
        guard await captureManager.prepareForTermination() else {
            audioController.cancelTermination()
            return false
        }
        guard audioController.finishTermination() else {
            captureManager.cancelTermination()
            return false
        }
        return true
    }

    func confirmAudioTermination() -> Bool {
        audioController.confirmTermination()
    }

    func stop() {
        cancellables.removeAll()
        audioController.cleanup()
        captureManager.cleanup()
        hotkeyManager.shutdown()
    }

    private func observeSettings() {
        settings.$autoLaunchEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard let self else { return }
                let result = launchAtLoginManager.setEnabled(enabled)
                settings.applyLaunchAtLoginResult(result)
            }
            .store(in: &cancellables)

        settings.$menuBarIconHidden
            .removeDuplicates()
            .sink { [weak self] hidden in
                self?.menuBarController.setVisible(!hidden)
            }
            .store(in: &cancellables)

        settings.hotkeyConfigurationPublisher
            .sink { [weak self] configuration in
                self?.registerHotkeys(configuration)
            }
            .store(in: &cancellables)
    }

    private func maybeShowSettingsOnLaunch() {
        guard launchContext == .foreground else { return }
        settingsWindowController.show()
    }

    private func registerHotkeys(_ configuration: HotkeyConfiguration) {
        let statuses = hotkeyManager.replaceRegistrations(configuration: configuration, handlers: handlers)
        settings.updateHotkeyRegistrationStatuses(statuses)
        menuBarController.refreshHotkeys()
    }
}
