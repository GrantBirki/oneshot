import AppKit

typealias ScrollingFrameCapture = @Sendable () async -> CGImage?

enum ScrollingCompletionReason: Equatable, Sendable {
    case userStopped
    case limitReached
    case captureFailed
    case alignmentLost
    case displayChanged
    case cancelled
}

struct ScrollingCaptureResult: @unchecked Sendable {
    let image: CGImage?
    let reason: ScrollingCompletionReason
}

struct ScrollingSessionClock: Sendable {
    let now: @Sendable () -> ContinuousClock.Instant
    let sleep: @Sendable (Duration) async -> Void

    static let continuous = ScrollingSessionClock(
        now: { ContinuousClock.now },
        sleep: { duration in
            try? await Task.sleep(for: duration)
        },
    )
}

@MainActor
final class ScrollingCaptureSession {
    private let targetFrameInterval: Duration
    private let maximumConsecutiveFailures: Int
    private let stitcher: ScrollingStitcher
    private let makeFrameCapture: @Sendable (CGRect) async -> ScrollingFrameCapture?
    private let clock: ScrollingSessionClock
    private var captureTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var captureRect: CGRect = .zero
    private var onFinish: ((ScrollingCaptureResult) -> Void)?
    private var requestedCompletionReason: ScrollingCompletionReason?

    init(
        captureInterval: TimeInterval = 0.1,
        maximumConsecutiveFailures: Int = 5,
        stitcher: ScrollingStitcher = ScrollingStitcher(),
        clock: ScrollingSessionClock = .continuous,
        makeFrameCapture: @escaping @Sendable (CGRect) async -> ScrollingFrameCapture? = { rect in
            guard let context = await ScreenCaptureService.makeScrollingCaptureContext(rect: rect) else {
                return nil
            }
            return {
                await ScreenCaptureService.captureFrame(context: context)
            }
        },
    ) {
        let sanitizedInterval = captureInterval.isFinite
            ? min(max(captureInterval, 0.1), 3600)
            : 0.1
        targetFrameInterval = .nanoseconds(Int64((sanitizedInterval * 1_000_000_000).rounded()))
        self.maximumConsecutiveFailures = max(1, maximumConsecutiveFailures)
        self.stitcher = stitcher
        self.clock = clock
        self.makeFrameCapture = makeFrameCapture
    }

    convenience init(
        captureInterval: TimeInterval = 0.1,
        maximumConsecutiveFailures: Int = 5,
        stitcher: ScrollingStitcher = ScrollingStitcher(),
        clock: ScrollingSessionClock = .continuous,
        captureImage: @escaping @Sendable (CGRect) async -> CGImage?,
    ) {
        self.init(
            captureInterval: captureInterval,
            maximumConsecutiveFailures: maximumConsecutiveFailures,
            stitcher: stitcher,
            clock: clock,
        ) { rect in
            {
                await captureImage(rect)
            }
        }
    }

    var isActive: Bool {
        captureTask != nil
    }

    @discardableResult
    func start(rect: CGRect, onFinish: @escaping (ScrollingCaptureResult) -> Void) -> Bool {
        guard captureTask == nil else { return false }
        captureRect = rect
        self.onFinish = onFinish
        requestedCompletionReason = nil
        AccessibilityAnnouncer.announce("Scrolling capture started")
        captureTask = Task(priority: .userInitiated) { [weak self] in
            await self?.captureLoop()
        }
        return true
    }

    func stop() {
        guard isActive, requestedCompletionReason == nil else { return }
        requestedCompletionReason = .userStopped
        sleepTask?.cancel()
    }

    func stopAndWait(timeout: Duration) async -> Bool {
        guard let captureTask else { return true }
        stop()
        return await TaskCompletionRace.wait(for: captureTask, timeout: timeout)
    }

    func displayChanged() {
        interrupt(reason: .displayChanged)
    }

    func cancel() {
        interrupt(reason: .cancelled)
    }

    private func interrupt(reason: ScrollingCompletionReason) {
        guard isActive, requestedCompletionReason != .cancelled else { return }
        requestedCompletionReason = reason
        sleepTask?.cancel()
        captureTask?.cancel()
    }

    private func captureLoop() async {
        await stitcher.reset()
        guard !Task.isCancelled, let captureFrame = await makeFrameCapture(captureRect) else {
            finish(with: nil, reason: Task.isCancelled ? requestedCompletionReason ?? .cancelled : .captureFailed)
            return
        }

        let completionReason = await collectFrames(captureFrame)
        let signpostID = AppSignpost.begin("Scrolling final composition")
        let finalImage = await stitcher.finish()
        AppSignpost.end("Scrolling final composition", id: signpostID)
        let reason = Task.isCancelled ? requestedCompletionReason ?? .cancelled : completionReason
        finish(with: finalImage, reason: reason)
    }

    private func collectFrames(_ captureFrame: ScrollingFrameCapture) async -> ScrollingCompletionReason {
        var consecutiveFailures = 0
        while !Task.isCancelled {
            // Stop wakes the timer but never cancels a frame. Sample once after the request,
            // even if the previous screenshot or its registration was still in flight.
            let finalFrame = requestedCompletionReason == .userStopped
            let startedAt = clock.now()
            let image = await captureFrame()
            guard !Task.isCancelled else { break }

            let failure: ScrollingCompletionReason?
            if let image {
                switch await stitcher.add(image) {
                case .accepted, .ignored(.noMovement), .ignored(.reverseMovement):
                    failure = nil
                case .ignored(.horizontalDrift), .ignored(.discontinuousMovement):
                    failure = .alignmentLost
                case .ignored(.registrationFailed), .ignored(.incompatibleFrame):
                    failure = .captureFailed
                case .limitReached:
                    return .limitReached
                }
            } else {
                failure = .captureFailed
            }

            if finalFrame {
                return failure ?? .userStopped
            }
            consecutiveFailures = failure == nil ? 0 : consecutiveFailures + 1
            if let failure, consecutiveFailures >= maximumConsecutiveFailures {
                return failure
            }
            await sleepAfterFrame(startedAt: startedAt)
        }
        return .cancelled
    }

    private func sleepAfterFrame(startedAt: ContinuousClock.Instant) async {
        let elapsed = startedAt.duration(to: clock.now())
        let remaining = targetFrameInterval - elapsed
        guard requestedCompletionReason == nil, remaining > .zero else { return }
        let timer = Task { await clock.sleep(remaining) }
        sleepTask = timer
        await timer.value
        sleepTask = nil
    }

    private func finish(with image: CGImage?, reason: ScrollingCompletionReason) {
        let callback = onFinish
        onFinish = nil
        captureTask = nil
        requestedCompletionReason = nil

        switch reason {
        case .limitReached:
            AccessibilityAnnouncer.announce("Scrolling capture stopped at the size limit")
        case .captureFailed:
            AccessibilityAnnouncer.announce("Scrolling capture could not capture the next frame")
        case .alignmentLost:
            AccessibilityAnnouncer.announce("Scrolling capture could not match the next frame")
        case .displayChanged:
            AccessibilityAnnouncer.announce("Scrolling capture stopped because the display changed")
        case .userStopped:
            AccessibilityAnnouncer.announce("Scrolling capture stopped")
        case .cancelled:
            break
        }
        callback?(ScrollingCaptureResult(image: image, reason: reason))
    }
}
