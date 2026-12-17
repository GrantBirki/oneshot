import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appController: AppController?
    private var terminationInProgress = false
    private var previousTerminationFailed = false

    func applicationDidFinishLaunching(_: Notification) {
        AppLog.app.info("OneShot did finish launching")
        let context = LaunchContext.current()
        #if DEBUG
            if Bundle.main.bundleIdentifier == DevLaunch.bundleID,
               ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
               NSClassFromString("XCTestCase") == nil
            {
                let copies = NSRunningApplication.runningApplications(withBundleIdentifier: DevLaunch.bundleID)
                Task {
                    guard await DevLaunch.replaceOtherCopies(current: .current, running: copies) else {
                        AppLog.app.info("Another OneShot Dev instance is staying open")
                        NSApp.terminate(nil)
                        return
                    }
                    start(context)
                }
                return
            }
        #endif
        start(context)
    }

    private func start(_ context: LaunchContext) {
        appController = AppController(launchContext: context)
        appController?.start()
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        appController?.showSettings()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appController else { return .terminateNow }
        guard !terminationInProgress else { return .terminateLater }

        let forceQuit = previousTerminationFailed && appController.hasPendingTerminationWork
        if forceQuit {
            let alert = NSAlert()
            alert.messageText = "Quit and discard the unsaved screenshot?"
            alert.informativeText = "OneShot could not safely finish the pending screenshot. Quitting now may discard it."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }

        guard appController.confirmAudioTermination() else { return .terminateCancel }
        if forceQuit {
            appController.stop()
            return .terminateNow
        }
        previousTerminationFailed = false

        terminationInProgress = true
        Task { @MainActor [weak self, weak sender] in
            guard let self else { return }
            let safeToTerminate = await appController.prepareForTermination()
            terminationInProgress = false
            previousTerminationFailed = !safeToTerminate
            sender?.reply(toApplicationShouldTerminate: safeToTerminate)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_: Notification) {
        appController?.stop()
    }
}
