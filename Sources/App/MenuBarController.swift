import Cocoa

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let handlers: HotkeyHandlers
    private let onAbout: () -> Void
    private let onSettings: () -> Void
    private let onQuit: () -> Void
    private let hotkeyProvider: (HotkeyAction) -> Hotkey?
    private var menu: NSMenu?
    private let selectionItem: NSMenuItem
    private let scrollingItem: NSMenuItem
    private let windowItem: NSMenuItem
    private let fullScreenItem: NSMenuItem
    private let audioItem: NSMenuItem
    private let aboutItem: NSMenuItem
    private var isScrollingCaptureActive = false

    init(
        handlers: HotkeyHandlers,
        onAbout: @escaping () -> Void,
        onSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        hotkeyProvider: @escaping (HotkeyAction) -> Hotkey?,
    ) {
        self.handlers = handlers
        self.onAbout = onAbout
        self.onSettings = onSettings
        self.onQuit = onQuit
        self.hotkeyProvider = hotkeyProvider
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        selectionItem = NSMenuItem(
            title: "Capture Selection",
            action: #selector(captureSelection),
            keyEquivalent: "",
        )
        scrollingItem = NSMenuItem(
            title: "Capture Scrolling",
            action: #selector(captureScrolling),
            keyEquivalent: "",
        )
        windowItem = NSMenuItem(
            title: "Capture Window",
            action: #selector(captureWindow),
            keyEquivalent: "",
        )
        fullScreenItem = NSMenuItem(
            title: "Capture Full Screen",
            action: #selector(captureFullScreen),
            keyEquivalent: "",
        )
        audioItem = NSMenuItem(title: "Capture Audio", action: #selector(captureAudio), keyEquivalent: "")
        aboutItem = NSMenuItem(
            title: "About OneShot",
            action: #selector(openAbout),
            keyEquivalent: "",
        )
        super.init()

        selectionItem.target = self
        scrollingItem.target = self
        windowItem.target = self
        fullScreenItem.target = self
        audioItem.target = self
        aboutItem.target = self
    }

    func start() {
        if let button = statusItem.button {
            Self.configureButton(button)
        } else {
            AppLog.app.error("Status item button unavailable")
        }
        let menu = buildMenu()
        menu.delegate = self
        statusItem.menu = menu
        self.menu = menu
        updateScrollingTitle()
        refreshHotkeys()
        AppLog.app.info("Menu bar item started")
    }

    static func configureButton(_ button: NSStatusBarButton) {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OneShot"
        button.setAccessibilityLabel(name)
        button.setAccessibilityHelp("Open OneShot capture and settings commands.")
        guard let aperture = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: name) else {
            button.title = name
            return
        }

        #if DEBUG
            button.image = aperture.withSymbolConfiguration(.init(paletteColors: [.systemRed])) ?? aperture
        #else
            button.image = aperture
        #endif
        button.imagePosition = .imageOnly
    }

    func setVisible(_ isVisible: Bool) {
        statusItem.isVisible = isVisible
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        menu.addItem(selectionItem)

        menu.addItem(scrollingItem)

        menu.addItem(windowItem)

        menu.addItem(fullScreenItem)

        menu.addItem(audioItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ",",
        )
        settingsItem.keyEquivalentModifierMask = .command
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit OneShot",
            action: #selector(quit),
            keyEquivalent: "q",
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    func refreshHotkeys() {
        applyHotkey(hotkeyProvider(.selection), to: selectionItem)
        applyHotkey(hotkeyProvider(.fullScreen), to: fullScreenItem)
        applyHotkey(hotkeyProvider(.window), to: windowItem)
        applyHotkey(hotkeyProvider(.scrolling), to: scrollingItem)
        applyHotkey(hotkeyProvider(.audio), to: audioItem)
    }

    func menuNeedsUpdate(_: NSMenu) {
        refreshHotkeys()
    }

    private func applyHotkey(_ value: Hotkey?, to item: NSMenuItem) {
        guard let hotkey = value,
              let keyEquivalent = HotkeyFormatter.keyEquivalent(for: hotkey.keyCode)
        else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        item.keyEquivalent = keyEquivalent
        item.keyEquivalentModifierMask = hotkey.modifiers
    }

    @objc private func captureSelection() {
        handlers.selection()
    }

    @objc private func captureWindow() {
        handlers.window()
    }

    @objc private func captureScrolling() {
        handlers.scrolling()
    }

    @objc private func captureFullScreen() {
        handlers.fullScreen()
    }

    @objc private func captureAudio() {
        handlers.audio()
    }

    @objc private func openSettings() {
        onSettings()
    }

    @objc private func openAbout() {
        onAbout()
    }

    @objc private func quit() {
        onQuit()
    }

    func setScrollingCaptureActive(_ isActive: Bool) {
        isScrollingCaptureActive = isActive
        updateScrollingTitle()
    }

    private func updateScrollingTitle() {
        let title = isScrollingCaptureActive ? "Stop Scrolling Capture" : "Capture Scrolling"
        scrollingItem.title = title
        scrollingItem.state = isScrollingCaptureActive ? .on : .off
    }
}
