#if DEBUG
    import AppKit

    @MainActor
    protocol DevLaunchApplication: Equatable {
        var bundleIdentifier: String? { get }
        var launchDate: Date? { get }
        var processIdentifier: pid_t { get }
        var isFinishedLaunching: Bool { get }
        var isTerminated: Bool { get }
        func terminate() -> Bool
    }

    extension NSRunningApplication: DevLaunchApplication {}

    @MainActor
    enum DevLaunch {
        static let bundleID = "com.grantbirki.oneshot.dev"

        static func replaceOtherCopies<App: DevLaunchApplication>(
            current: App, running: [App], timeout: Duration = .seconds(10),
        ) async -> Bool {
            guard current.bundleIdentifier == bundleID else { return true }
            let others = running.filter { $0 != current && $0.bundleIdentifier == bundleID && !$0.isTerminated }

            // Elect one winner before sending any quit requests if two builds launch together.
            let superseded = others.contains { other in
                if let launch = current.launchDate, let peer = other.launchDate {
                    return (peer, other.processIdentifier) > (launch, current.processIdentifier)
                }
                // Direct launches can lack a launch date. PIDs only break ties during startup.
                return !other.isFinishedLaunching && other.processIdentifier > current.processIdentifier
            }
            guard !superseded else { return false }

            for other in others {
                _ = other.terminate()
            }

            // Wait for menu items and hotkeys to be released. A canceled quit keeps the old app in charge.
            let deadline = ContinuousClock.now + timeout
            while others.contains(where: { !$0.isTerminated }) {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return true
        }
    }
#endif
