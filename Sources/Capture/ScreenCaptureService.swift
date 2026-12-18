import AppKit
import ScreenCaptureKit

struct DisplayCaptureContext: @unchecked Sendable {
    let filter: SCContentFilter
    let region: DisplayCaptureRegion
    let configuration: SCStreamConfiguration
}

enum ScreenCaptureService {
    private struct ScreenCaptureTarget {
        let frame: CGRect
        let displayID: CGDirectDisplayID
        let captureRect: CGRect
        let scale: CGFloat
        let isWideGamut: Bool
    }

    @MainActor
    static func exceedsCaptureLimit(rect: CGRect) -> Bool {
        let scale = screenTargets(intersecting: rect).map(\.scale).max() ?? 1
        return CaptureLayout.exceedsCaptureLimit(rect: rect, scale: scale)
    }

    static func captureFullScreen() async -> CGImage? {
        guard let frame = await MainActor.run(body: { ScreenFrameHelper.allScreensFrame() }) else { return nil }
        return await capture(rect: frame, excludingWindowIDs: [])
    }

    static func capture(rect: CGRect, excludingWindowID: CGWindowID? = nil) async -> CGImage? {
        await capture(rect: rect, excludingWindowIDs: excludingWindowID.map { [$0] } ?? [])
    }

    static func capture(rect: CGRect, excludingWindowIDs: Set<CGWindowID>) async -> CGImage? {
        guard !rect.isNull, !rect.isEmpty else { return nil }

        let targets = await screenTargets(intersecting: rect)
        guard let scale = targets.map(\.scale).max(),
              !CaptureLayout.exceedsCaptureLimit(rect: rect, scale: scale),
              targets.reduce(CGRect.null, { $0.union($1.captureRect) }) == rect
        else { return nil }

        guard let content = await shareableContent() else { return nil }
        let displaysByID = scDisplaysByID(in: content)
        guard !displaysByID.isEmpty else { return nil }

        let audioWindows = await MainActor.run {
            NSApp.windows.compactMap { window in
                window is AudioPanel ? CGWindowID(exactly: window.windowNumber) : nil
            }
        }
        let excludedWindows = scWindows(for: excludingWindowIDs.union(audioWindows), in: content)

        var pieces: [CapturedPiece] = []

        let isWideGamut = targets.contains(where: \.isWideGamut)
        for target in targets {
            guard let display = displaysByID[target.displayID],
                  let piece = await captureDisplay(
                      display: display,
                      target: target,
                      excludedWindows: excludedWindows,
                      isWideGamut: isWideGamut,
                  )
            else { return nil }
            pieces.append(piece)
        }

        if pieces.count == 1 {
            return pieces[0].image
        }

        return CaptureCompositor.composite(pieces)
    }

    static func capture(windowID: CGWindowID) async -> CGImage? {
        guard let content = await shareableContent(),
              let window = scWindow(for: windowID, in: content)
        else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = max(CGFloat(filter.pointPixelScale), 1)
        let windowFrame = window.frame
        let isWideGamut = await MainActor.run { CaptureColorSpace.isWideGamut(windowFrame: windowFrame) }
        guard !CaptureLayout.exceedsCaptureLimit(rect: filter.contentRect, scale: scale) else { return nil }
        let size = filter.contentRect.size
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))

        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.captureResolution = .best
        config.colorSpaceName = CaptureColorSpace.name(isWideGamut: isWideGamut)
        config.showsCursor = false

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return image.width == width && image.height == height ? image : nil
        } catch {
            AppLog.capture.error(
                "ScreenCaptureKit window capture failed: \(String(describing: error), privacy: .public)",
            )
            return nil
        }
    }

    @MainActor
    static func preflightScrollingCapture(rect: CGRect) -> ScrollingCapturePreflightResult {
        ScrollingCapturePreflight.evaluate(rect: rect, screenFrames: NSScreen.screens.map(\.frame))
    }

    static func makeScrollingCaptureContext(rect: CGRect) async -> DisplayCaptureContext? {
        let targets = await screenTargets(intersecting: rect)
        guard targets.count == 1, let screenTarget = targets.first, screenTarget.captureRect == rect
        else { return nil }
        guard let content = await shareableContent(),
              let display = scDisplay(for: screenTarget.displayID, in: content)
        else { return nil }
        guard let currentApp = currentApplication(in: content) else { return nil }
        let filter = SCContentFilter(display: display, excludingApplications: [currentApp], exceptingWindows: [])
        return context(for: screenTarget, filter: filter, isWideGamut: screenTarget.isWideGamut)
    }

    static func captureFrame(context: DisplayCaptureContext) async -> CGImage? {
        let signpostID = AppSignpost.begin("ScreenCaptureKit frame capture")
        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: context.filter,
                configuration: context.configuration,
            )
            AppSignpost.end("ScreenCaptureKit frame capture", id: signpostID)
            return context.region.croppedImage(image)
        } catch {
            AppSignpost.end("ScreenCaptureKit frame capture", id: signpostID)
            AppLog.capture.error(
                "ScreenCaptureKit display capture failed: \(String(describing: error), privacy: .public)",
            )
            return nil
        }
    }
}

private extension ScreenCaptureService {
    @MainActor
    private static func screenTargets(intersecting rect: CGRect) -> [ScreenCaptureTarget] {
        let displayKey = NSDeviceDescriptionKey("NSScreenNumber")
        var targets: [ScreenCaptureTarget] = []
        for screen in NSScreen.screens {
            let intersection = rect.intersection(screen.frame)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            guard let displayID = screen.deviceDescription[displayKey] as? CGDirectDisplayID else { return [] }
            targets.append(ScreenCaptureTarget(
                frame: screen.frame,
                displayID: displayID,
                captureRect: intersection,
                scale: screen.backingScaleFactor,
                isWideGamut: screen.canRepresent(.p3),
            ))
        }
        return targets
    }

    private static func context(
        for target: ScreenCaptureTarget,
        filter: SCContentFilter,
        isWideGamut: Bool,
    ) -> DisplayCaptureContext? {
        let scale = CGFloat(filter.pointPixelScale)
        guard scale == target.scale else { return nil }
        let region = DisplayCaptureRegion(rect: target.captureRect, screenFrame: target.frame, scale: scale)
        guard CGRect(origin: .zero, size: target.frame.size).contains(region.sourceRect),
              !CaptureLayout.exceedsCaptureLimit(rect: region.sourceRect, scale: scale)
        else { return nil }
        let config = SCStreamConfiguration()
        config.sourceRect = region.sourceRect
        config.width = region.width
        config.height = region.height
        config.captureResolution = .best
        config.colorSpaceName = CaptureColorSpace.name(isWideGamut: isWideGamut)
        config.showsCursor = false
        return DisplayCaptureContext(filter: filter, region: region, configuration: config)
    }

    private static func captureDisplay(
        display: SCDisplay,
        target: ScreenCaptureTarget,
        excludedWindows: [SCWindow],
        isWideGamut: Bool,
    ) async -> CapturedPiece? {
        let filter = if excludedWindows.isEmpty {
            SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        } else {
            SCContentFilter(display: display, excludingWindows: excludedWindows)
        }

        guard let context = context(for: target, filter: filter, isWideGamut: isWideGamut),
              let image = await captureFrame(context: context)
        else { return nil }
        return CapturedPiece(image: image, pointRect: target.captureRect, nativeScale: target.scale)
    }

    private static func shareableContent() async -> SCShareableContent? {
        do {
            return try await SCShareableContent.current
        } catch {
            AppLog.capture.error(
                "Failed to fetch ScreenCaptureKit shareable content: \(String(describing: error), privacy: .public)",
            )
            return nil
        }
    }

    private static func scDisplaysByID(in content: SCShareableContent) -> [CGDirectDisplayID: SCDisplay] {
        Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })
    }

    private static func scDisplay(for displayID: CGDirectDisplayID, in content: SCShareableContent) -> SCDisplay? {
        content.displays.first { $0.displayID == displayID }
    }

    private static func scWindow(for windowID: CGWindowID?, in content: SCShareableContent) -> SCWindow? {
        guard let windowID else { return nil }
        return content.windows.first { $0.windowID == windowID }
    }

    private static func scWindows(for windowIDs: Set<CGWindowID>, in content: SCShareableContent) -> [SCWindow] {
        guard !windowIDs.isEmpty else { return [] }
        return content.windows.filter { windowIDs.contains($0.windowID) }
    }

    private static func currentApplication(in content: SCShareableContent) -> SCRunningApplication? {
        let pid = NSRunningApplication.current.processIdentifier
        return content.applications.first { $0.processID == pid }
    }
}
