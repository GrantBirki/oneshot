import AppKit

@MainActor
final class WindowCaptureOverlayController {
    private var windows: [OverlayWindow] = []
    private let windowProvider: @MainActor () -> [WindowInfo]

    init(windowProvider: @escaping @MainActor () -> [WindowInfo] = WindowInfoProvider.windows) {
        self.windowProvider = windowProvider
    }

    func beginSelection(completion: @escaping (WindowInfo?) -> Void) {
        guard windows.isEmpty else {
            completion(nil)
            return
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(nil)
            return
        }

        let windowInfos = windowProvider()
        var didFinish = false
        let finish: (WindowInfo?) -> Void = { [weak self] result in
            guard let self, !didFinish else { return }
            didFinish = true
            end()
            completion(result)
        }

        for screen in screens {
            let window = OverlayWindow(contentRect: screen.frame)
            let view = WindowCaptureOverlayView(
                frame: window.contentView?.bounds ?? .zero,
                windowInfos: windowInfos,
                refreshWindowInfos: windowProvider,
            )
            view.onSelection = { windowInfo in
                finish(windowInfo)
            }
            view.onCancel = {
                finish(nil)
            }
            window.contentView = view
            window.orderFrontRegardless()
            windows.append(window)
        }

        let pointerLocation = NSEvent.mouseLocation
        let keyWindow = windows.first(where: { $0.frame.contains(pointerLocation) }) ?? windows.first
        if let keyWindow, let view = keyWindow.contentView {
            keyWindow.makeKeyAndOrderFront(nil)
            keyWindow.makeFirstResponder(view)
        }
    }

    private func end() {
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
    }

    func cancel() {
        end()
    }
}

@MainActor
final class WindowCaptureOverlayView: NSView {
    var onSelection: ((WindowInfo) -> Void)?
    var onCancel: (() -> Void)?

    private var highlightedWindow: WindowInfo?
    private var pressedWindow: WindowInfo?
    private let windowInfos: [WindowInfo]
    private let refreshWindowInfos: @MainActor () -> [WindowInfo]
    private var hoverTrackingArea: NSTrackingArea?
    private let dimmingLayer = CAShapeLayer()
    private let highlightLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        windowInfos = WindowInfoProvider.windows()
        refreshWindowInfos = WindowInfoProvider.windows
        super.init(frame: frameRect)
        configureView()
    }

    init(
        frame frameRect: NSRect,
        windowInfos: [WindowInfo],
        refreshWindowInfos: @escaping @MainActor () -> [WindowInfo],
    ) {
        self.windowInfos = windowInfos
        self.refreshWindowInfos = refreshWindowInfos
        super.init(frame: frameRect)
        configureView()
    }

    private func configureView() {
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        configureLayers()
        configureAccessibility()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLayerScale()
        updateHighlight(at: NSEvent.mouseLocation)
    }

    override func layout() {
        super.layout()
        updateLayers()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let options: NSTrackingArea.Options = [.mouseMoved, .activeAlways, .inVisibleRect]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let window else { return }
        window.makeKey()
        window.makeFirstResponder(self)
        updateHighlight(at: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        window.makeKey()
        window.makeFirstResponder(self)
        pressedWindow = validatedHighlight(at: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseUp(with event: NSEvent) {
        guard let window else { return }
        defer { pressedWindow = nil }
        confirm(pressedWindow, at: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyboardKeyCode.escape {
            onCancel?()
        } else if event.keyCode == KeyboardKeyCode.returnKey || event.keyCode == KeyboardKeyCode.keypadEnter {
            confirm(highlightedWindow, at: NSEvent.mouseLocation)
        }
    }

    override func cancelOperation(_: Any?) {
        onCancel?()
    }

    private func confirm(_ target: WindowInfo?, at point: CGPoint) {
        guard let target, validatedHighlight(at: point) == target else {
            onCancel?()
            return
        }
        onSelection?(target)
    }

    private func validatedHighlight(at point: CGPoint) -> WindowInfo? {
        guard let highlightedWindow, window?.frame.contains(point) != false,
              let current = WindowInfoProvider.window(at: point, in: refreshWindowInfos()),
              current.id == highlightedWindow.id,
              current.ownerPID == highlightedWindow.ownerPID,
              current.bounds == highlightedWindow.bounds
        else { return nil }
        return highlightedWindow
    }

    func updateHighlight(at screenPoint: CGPoint) {
        let nextWindow = window?.frame.contains(screenPoint) == false
            ? nil : WindowInfoProvider.window(at: screenPoint, in: windowInfos)
        guard nextWindow != highlightedWindow else { return }
        highlightedWindow = nextWindow
        updateLayers()
        updateAccessibilityValue()
        if let nextWindow {
            AccessibilityAnnouncer.announce("Selected \(nextWindow.accessibilityName)")
        }
    }

    private func configureLayers() {
        dimmingLayer.fillColor = NSColor.black.withAlphaComponent(0.25).cgColor
        dimmingLayer.fillRule = .evenOdd

        highlightLayer.fillColor = nil
        highlightLayer.strokeColor = NSColor.systemBlue.cgColor
        highlightLayer.lineWidth = 2
        highlightLayer.isHidden = true

        layer?.addSublayer(dimmingLayer)
        layer?.addSublayer(highlightLayer)
    }

    private func configureAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Window capture overlay")
        setAccessibilityHelp(
            "Move the pointer over a window and click or press Return to capture it. Press Escape to cancel.",
        )
        updateAccessibilityValue()
    }

    private func updateLayerScale() {
        let scale = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0
        dimmingLayer.contentsScale = scale
        highlightLayer.contentsScale = scale
    }

    private func updateLayers() {
        guard layer != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        dimmingLayer.frame = bounds
        highlightLayer.frame = bounds

        let highlight = highlightRect()
        if let dimmingPath = OverlayPathBuilder.dimmingPath(for: highlight, in: bounds, mode: .fullScreen) {
            dimmingLayer.path = dimmingPath
            dimmingLayer.isHidden = false
        } else {
            dimmingLayer.path = nil
            dimmingLayer.isHidden = true
        }
        if let highlight {
            highlightLayer.path = CGPath(rect: highlight, transform: nil)
            highlightLayer.isHidden = false
        } else {
            highlightLayer.path = nil
            highlightLayer.isHidden = true
        }

        CATransaction.commit()
    }

    private func highlightRect() -> CGRect? {
        guard let highlight = highlightedWindow?.bounds, let window else { return nil }
        return window.convertFromScreen(highlight)
    }

    private func updateAccessibilityValue() {
        setAccessibilityValue(highlightedWindow?.accessibilityName ?? "No window selected")
    }
}

struct WindowInfo: Equatable {
    let id: CGWindowID
    let ownerPID: pid_t
    let isSelectable: Bool
    let bounds: CGRect
    let passThroughFrame: CGRect?
    let ownerName: String?
    let title: String?

    var accessibilityName: String {
        switch (ownerName?.nonEmpty, title?.nonEmpty) {
        case let (.some(owner), .some(title)):
            "\(owner): \(title)"
        case let (.some(owner), .none):
            owner
        case let (.none, .some(title)):
            title
        case (.none, .none):
            "Window selected"
        }
    }
}

@MainActor
enum WindowInfoProvider {
    static func window(at point: CGPoint, in windows: [WindowInfo]) -> WindowInfo? {
        // A floating panel can cover a normal window even when we can't capture the panel.
        let front = windows.first {
            $0.bounds.contains(point) && $0.passThroughFrame?.contains(point) != true
        }
        return front?.isSelectable == true ? front : nil
    }

    static func windows() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID,
        ) as? [[String: Any]] else {
            return []
        }

        let pickerIDs = Set((NSApp?.windows ?? []).compactMap { window in
            window.contentView is WindowCaptureOverlayView ? CGWindowID(exactly: window.windowNumber) : nil
        })
        let screens = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        return windows(from: list, screens: screens, excludingPickerIDs: pickerIDs)
    }

    static func windows(
        from list: [[String: Any]],
        screens: [(frame: CGRect, visibleFrame: CGRect)],
        excludingPickerIDs pickerIDs: Set<CGWindowID>,
        executablePath: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.executableURL?.path },
    ) -> [WindowInfo] {
        guard let primary = screens.first else { return [] }
        let currentPID = getpid()
        return list.compactMap { info in
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  let windowID = info[kCGWindowNumber as String] as? CGWindowID,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID != currentPID || !pickerIDs.contains(windowID)
            else {
                return nil
            }

            if let alpha = info[kCGWindowAlpha as String] as? CGFloat, alpha == 0 {
                return nil
            }

            // Quartz and AppKit measure Y from opposite edges of the primary display.
            let bounds = ScreenCaptureCoordinateConverter.adjustedRect(for: cgBounds, screenFrame: primary.frame)
            let layer = info[kCGWindowLayer as String] as? Int
            // These system windows track the entire display, including the transparent area above apps.
            let trackingExecutable: String? = switch layer {
            case 20: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
            case 26: "/System/Library/CoreServices/MenuBarAgent.app/Contents/MacOS/MenuBarAgent"
            default: nil
            }
            let passThroughFrame: CGRect? = if let trackingExecutable,
                                               let screen = screens.first(where: { $0.frame == bounds }),
                                               executablePath(ownerPID) == trackingExecutable
            {
                screen.visibleFrame
            } else {
                nil
            }

            return WindowInfo(
                id: windowID,
                ownerPID: ownerPID,
                isSelectable: ownerPID != currentPID && layer == 0,
                bounds: bounds,
                passThroughFrame: passThroughFrame,
                ownerName: info[kCGWindowOwnerName as String] as? String,
                title: info[kCGWindowName as String] as? String,
            )
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
