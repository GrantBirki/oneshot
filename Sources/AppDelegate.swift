import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appController: AppController?
    private var terminationInProgress = false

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

        guard appController.confirmAudioTermination() else { return .terminateCancel }

        terminationInProgress = true
        Task { @MainActor [weak self, weak sender] in
            guard let self else { return }
            let safeToTerminate = await appController.prepareForTermination()
            terminationInProgress = false
            sender?.reply(toApplicationShouldTerminate: safeToTerminate)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_: Notification) {
        appController?.stop()
    }
}
