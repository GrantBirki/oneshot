#if DEBUG
    @testable import OneShot
    import XCTest

    @MainActor
    final class DevLaunchTests: XCTestCase {
        func testReplacesAllOlderDevCopiesWithoutQuittingCurrentOrRelease() async {
            let current = App(100, launched: 3)
            let older = App(900, launched: 1)
            let direct = App(901)
            let release = App(101, launched: 4, bundleID: "com.grantbirki.oneshot")

            let start = await DevLaunch.replaceOtherCopies(
                current: current, running: [older, direct, current, release],
            )

            XCTAssertTrue(start)
            XCTAssertEqual(older.quitRequests, 1)
            XCTAssertEqual(direct.quitRequests, 1)
            XCTAssertTrue(older.isTerminated)
            XCTAssertTrue(direct.isTerminated)
            XCTAssertEqual(current.quitRequests, 0)
            XCTAssertEqual(release.quitRequests, 0)
        }

        func testReleaseLaunchLeavesDevRunning() async {
            let release = App(200, bundleID: "com.grantbirki.oneshot")
            let dev = App(100)
            let start = await DevLaunch.replaceOtherCopies(current: release, running: [release, dev])
            XCTAssertTrue(start)
            XCTAssertEqual(dev.quitRequests, 0)
        }

        func testCanceledQuitStopsNewLaunchWithoutRetrying() async {
            let older = App(100)
            older.cancelQuit = true
            let start = await DevLaunch.replaceOtherCopies(current: App(101), running: [older], timeout: .zero)
            XCTAssertFalse(start)
            XCTAssertFalse(older.isTerminated)
            XCTAssertEqual(older.quitRequests, 1)
        }

        func testOverlappingLaunchDefersToNewerCopyBeforeQuittingAnything() async {
            let older = App(100, launched: 1)
            let current = App(101, launched: 2)
            let newer = App(102, launched: 3)
            let start = await DevLaunch.replaceOtherCopies(current: current, running: [older, current, newer])
            XCTAssertFalse(start)
            XCTAssertEqual(older.quitRequests, 0)
            XCTAssertEqual(newer.quitRequests, 0)
        }

        func testConcurrentDirectLaunchHasOneWinnerWithoutLaunchDates() async {
            let first = App(100)
            let second = App(101)
            first.isFinishedLaunching = false
            second.isFinishedLaunching = false
            let copies = [first, second]

            let startFirst = await DevLaunch.replaceOtherCopies(current: first, running: copies)
            let startSecond = await DevLaunch.replaceOtherCopies(current: second, running: copies)
            XCTAssertFalse(startFirst)
            XCTAssertTrue(startSecond)
            XCTAssertTrue(first.isTerminated)
            XCTAssertEqual(second.quitRequests, 0)
        }
    }

    private final class App: DevLaunchApplication {
        let bundleIdentifier: String?
        let processIdentifier: pid_t
        let launchDate: Date?
        var isFinishedLaunching = true
        var isTerminated = false
        var cancelQuit = false
        var quitRequests = 0

        init(_ pid: pid_t, launched: TimeInterval? = nil, bundleID: String = "com.grantbirki.oneshot.dev") {
            processIdentifier = pid
            bundleIdentifier = bundleID
            launchDate = launched.map(Date.init(timeIntervalSinceReferenceDate:))
        }

        func terminate() -> Bool {
            quitRequests += 1
            if !cancelQuit {
                Task { self.isTerminated = true }
            }
            return true
        }

        nonisolated static func == (lhs: App, rhs: App) -> Bool {
            lhs === rhs
        }
    }
#endif
