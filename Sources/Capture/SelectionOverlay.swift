import AppKit

@MainActor
final class SelectionOverlayController {
    private var windows: [OverlayWindow] = []
    private var views: [SelectionOverlayView] = []

    init() {}

    struct SelectionResult {
        let rect: CGRect
        let excludeWindowIDs: Set<CGWindowID>
    }

    func beginSelection(
        showSelectionCoordinates: Bool,
        visualCue: SelectionVisualCue,
        dimmingMode: SelectionDimmingMode,
        selectionDimmingColor: NSColor,
        completion: @escaping (SelectionResult?) -> Void,
    ) {
        guard windows.isEmpty else {
            completion(nil)
            return
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(nil)
            return
        }

        var didFinish = false
        let finish: (SelectionResult?) -> Void = { [weak self] result in
            guard let self, !didFinish else { return }
            didFinish = true
            end()
            completion(result)
        }
        let state = SelectionOverlayState(
            showSelectionCoordinates: showSelectionCoordinates,
            dimmingMode: dimmingMode,
            selectionDimmingColor: selectionDimmingColor,
            displays: screens.map { ($0.frame, $0.backingScaleFactor) },
        )
        let refreshViews: () -> Void = { [weak self] in
            guard let self else { return }
            views.forEach { $0.updateOverlay() }
        }
        let mouseLocation = NSEvent.mouseLocation

        let didSetKeyWindow = buildOverlayWindows(
            screens: screens,
            state: state,
            mouseLocation: mouseLocation,
            refreshViews: refreshViews,
            finish: finish,
        )

        ensureKeyWindow(screens: screens, didSetKeyWindow: didSetKeyWindow)

        if visualCue == .pulse, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            views.forEach { $0.showSelectionPulse(at: mouseLocation) }
        }
    }

    private func end() {
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        views.removeAll()
    }

    func cancel() {
        end()
    }

    private func buildOverlayWindows(
        screens: [NSScreen],
        state: SelectionOverlayState,
        mouseLocation: CGPoint,
        refreshViews: @escaping () -> Void,
        finish: @escaping (SelectionResult?) -> Void,
    ) -> Bool {
        var didSetKeyWindow = false

        for screen in screens {
            let window = OverlayWindow(contentRect: screen.frame)
            let view = SelectionOverlayView(frame: window.contentView?.bounds ?? .zero, state: state)
            view.onSelectionChanged = refreshViews
            view.onSelection = { [weak self] rect in
                let excludedWindowIDs = Set(self?.windows.map { CGWindowID($0.windowNumber) } ?? [])
                finish(SelectionResult(rect: rect, excludeWindowIDs: excludedWindowIDs))
            }
            view.onCancel = {
                finish(nil)
            }
            window.contentView = view
            window.orderFrontRegardless()
            if screen.frame.contains(mouseLocation) {
                window.makeKeyAndOrderFront(nil)
                didSetKeyWindow = true
                logKeyWindow(window, screen: screen, message: "made key window")
            }
            window.makeFirstResponder(view)
            windows.append(window)
            views.append(view)
        }

        return didSetKeyWindow
    }

    private func ensureKeyWindow(screens: [NSScreen], didSetKeyWindow: Bool) {
        if !didSetKeyWindow {
            windows.first?.makeKeyAndOrderFront(nil)
            if let window = windows.first, let screen = screens.first {
                logKeyWindow(window, screen: screen, message: "default key window")
            }
        }
        // Ensure a key window is set for event handling.
        if let keyWindow = windows.first(where: { $0.isKeyWindow }) ?? windows.first {
            keyWindow.makeKeyAndOrderFront(nil)
            #if DEBUG
                let windowNumber = keyWindow.windowNumber
                let appActive = NSApp.isActive
                AppLog.capture.debug(
                    "Reasserted selection key window \(windowNumber, privacy: .public)",
                )
                AppLog.capture.debug(
                    "Selection overlay appActive=\(appActive, privacy: .public)",
                )
            #endif
        }
    }

    private func logKeyWindow(_ window: NSWindow, screen: NSScreen, message: String) {
        #if DEBUG
            let frameDescription = String(describing: screen.frame)
            let windowNumber = window.windowNumber
            let appActive = NSApp.isActive
            AppLog.capture.debug(
                "\(message, privacy: .public) window=\(windowNumber, privacy: .public)",
            )
            AppLog.capture.debug(
                "Selection overlay screen=\(frameDescription, privacy: .public)",
            )
            AppLog.capture.debug(
                "Selection overlay appActive=\(appActive, privacy: .public)",
            )
        #endif
    }
}
