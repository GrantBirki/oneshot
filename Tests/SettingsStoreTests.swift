import AppKit
import Carbon.HIToolbox
import Combine
@testable import OneShot
import XCTest

final class SettingsStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "SettingsStoreTests")
        defaults.removePersistentDomain(forName: "SettingsStoreTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "SettingsStoreTests")
        defaults = nil
        super.tearDown()
    }

    func testDefaultsAreApplied() {
        let settings = SettingsStore(defaults: defaults)
        XCTAssertFalse(settings.autoLaunchEnabled)
        XCTAssertFalse(settings.menuBarIconHidden)
        XCTAssertTrue(settings.showSelectionCoordinates)
        XCTAssertEqual(settings.saveDelaySeconds, 7)
        XCTAssertTrue(settings.previewTimeoutEnabled)
        XCTAssertEqual(settings.previewTimeout, 7)
        XCTAssertTrue(settings.previewEnabled)
        XCTAssertEqual(settings.previewAutoDismissBehavior, .saveToDisk)
        XCTAssertEqual(settings.previewReplacementBehavior, .saveImmediately)
        XCTAssertEqual(settings.previewDisabledOutputBehavior, .saveToDisk)
        XCTAssertEqual(settings.selectionDimmingMode, .fullScreen)
        XCTAssertEqual(
            settings.selectionDimmingColorHex,
            ColorHexCodec.defaultSelectionDimmingColorHex,
        )
        XCTAssertEqual(settings.selectionVisualCue, .none)
        XCTAssertTrue(settings.autoCopyToClipboard)
        XCTAssertEqual(settings.saveLocationOption, .downloads)
        XCTAssertEqual(settings.filenamePrefix, "screenshot")
        XCTAssertTrue(settings.shutterSoundEnabled)
        XCTAssertEqual(settings.shutterSound, .shutter)
        XCTAssertEqual(settings.shutterSoundVolume, 1.0)
        XCTAssertNil(settings.hotkeySelection)
        XCTAssertNil(settings.hotkeyFullScreen)
        XCTAssertNil(settings.hotkeyWindow)
        XCTAssertNil(settings.hotkeyScrolling)
        XCTAssertNil(settings.hotkeyAudio)
    }

    func testValuesPersistToDefaults() {
        var settings = SettingsStore(defaults: defaults)
        settings.autoLaunchEnabled = true
        settings.menuBarIconHidden = true
        settings.showSelectionCoordinates = false
        settings.saveDelaySeconds = 3
        settings.previewTimeoutEnabled = false
        settings.previewEnabled = false
        settings.previewAutoDismissBehavior = .discard
        settings.previewReplacementBehavior = .discard
        settings.previewDisabledOutputBehavior = .clipboardOnly
        settings.selectionDimmingMode = .selectionOnly
        settings.selectionDimmingColorHex = "#336699CC"
        settings.selectionVisualCue = .none
        settings.autoCopyToClipboard = false
        settings.saveLocationOption = .desktop
        XCTAssertTrue(settings.selectCustomFolder("/tmp"))
        settings.filenamePrefix = "grab"
        settings.shutterSoundEnabled = false
        settings.shutterSound = .sonyA7II
        settings.shutterSoundVolume = 0.35
        settings.hotkeySelection = HotkeyParser.parse("ctrl+z")
        settings.hotkeyFullScreen = HotkeyParser.parse("ctrl+shift+z")
        settings.hotkeyWindow = HotkeyParser.parse("ctrl+w")
        settings.hotkeyScrolling = HotkeyParser.parse("ctrl+shift+s")

        settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.autoLaunchEnabled)
        XCTAssertTrue(settings.menuBarIconHidden)
        XCTAssertFalse(settings.showSelectionCoordinates)
        XCTAssertEqual(settings.saveDelaySeconds, 3)
        XCTAssertFalse(settings.previewTimeoutEnabled)
        XCTAssertNil(settings.previewTimeout)
        XCTAssertFalse(settings.previewEnabled)
        XCTAssertEqual(settings.previewAutoDismissBehavior, .discard)
        XCTAssertEqual(settings.previewReplacementBehavior, .discard)
        XCTAssertEqual(settings.previewDisabledOutputBehavior, .clipboardOnly)
        XCTAssertEqual(settings.selectionDimmingMode, .selectionOnly)
        XCTAssertEqual(settings.selectionDimmingColorHex, "#336699CC")
        XCTAssertEqual(settings.selectionVisualCue, .none)
        XCTAssertFalse(settings.autoCopyToClipboard)
        XCTAssertEqual(settings.saveLocationOption, .desktop)
        XCTAssertEqual(settings.customSavePath, "/tmp")
        XCTAssertEqual(settings.filenamePrefix, "grab")
        XCTAssertFalse(settings.shutterSoundEnabled)
        XCTAssertEqual(settings.shutterSound, .sonyA7II)
        XCTAssertEqual(settings.shutterSoundVolume, 0.35, accuracy: 0.0001)
        XCTAssertEqual(settings.hotkeySelection, HotkeyParser.parse("ctrl+z"))
        XCTAssertEqual(settings.hotkeyFullScreen, HotkeyParser.parse("ctrl+shift+z"))
        XCTAssertEqual(settings.hotkeyWindow, HotkeyParser.parse("ctrl+w"))
        XCTAssertEqual(settings.hotkeyScrolling, HotkeyParser.parse("ctrl+shift+s"))
    }

    func testAudioShortcutUpdatesImmediatelyAndCanBeCleared() throws {
        let settings = SettingsStore(defaults: defaults)
        let audioKey = try XCTUnwrap(HotkeyParser.parse("ctrl+shift+a"))
        var published: [Hotkey?] = []
        let subscription = settings.hotkeyConfigurationPublisher.sink { published.append($0[.audio]) }
        defer { subscription.cancel() }

        XCTAssertEqual(settings.setHotkey(audioKey, for: .audio), .accepted)
        XCTAssertEqual(settings.setHotkey(audioKey, for: .selection), .duplicate(.audio))
        XCTAssertEqual(SettingsStore(defaults: defaults).hotkeyAudio, audioKey)
        XCTAssertEqual(settings.setHotkey(nil, for: .audio), .accepted)
        XCTAssertNil(SettingsStore(defaults: defaults).hotkeyAudio)
        XCTAssertEqual(published, [nil, audioKey, nil])
    }

    func testPreviewTimeoutUsesSaveDelay() {
        let settings = SettingsStore(defaults: defaults)
        settings.saveDelaySeconds = 5
        settings.previewTimeoutEnabled = true
        XCTAssertEqual(settings.previewTimeout, 5)
    }

    func testSaveDelayClampsToZero() {
        var settings = SettingsStore(defaults: defaults)
        settings.saveDelaySeconds = -5
        XCTAssertEqual(settings.saveDelaySeconds, 0)

        settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.saveDelaySeconds, 0)
    }

    func testSaveDelayClampsToMaximum() {
        var settings = SettingsStore(defaults: defaults)
        settings.saveDelaySeconds = 100_000
        XCTAssertEqual(settings.saveDelaySeconds, 3600)

        settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.saveDelaySeconds, 3600)
    }

    func testInvalidSaveDelaysMigrateToDefault() {
        for invalidValue in [Double.nan, .infinity, -.infinity] {
            defaults.set(invalidValue, forKey: SettingsStoreKeys.saveDelaySeconds)

            let settings = SettingsStore(defaults: defaults)

            XCTAssertEqual(settings.saveDelaySeconds, SettingsStore.defaultSaveDelaySeconds)
            XCTAssertEqual(
                defaults.double(forKey: SettingsStoreKeys.saveDelaySeconds),
                SettingsStore.defaultSaveDelaySeconds,
            )
        }
    }

    func testHotkeyAssignmentRejectsDuplicateWithoutChangingStoredValue() throws {
        let settings = SettingsStore(defaults: defaults)
        let selection = try XCTUnwrap(HotkeyParser.parse("control+g"))
        let originalWindow = try XCTUnwrap(HotkeyParser.parse("control+w"))
        settings.hotkeySelection = selection
        settings.hotkeyWindow = originalWindow

        let result = settings.setHotkey(selection, for: .window)

        XCTAssertEqual(result, .duplicate(.selection))
        XCTAssertEqual(settings.hotkeyWindow, originalWindow)
        XCTAssertEqual(
            settings.hotkeyMessage(for: .window),
            "This shortcut is already used for selection.",
        )
    }

    func testHotkeyConfigurationPublisherEmitsAggregateChanges() throws {
        let settings = SettingsStore(defaults: defaults)
        let expected = try XCTUnwrap(HotkeyParser.parse("control+g"))
        var configurations: [HotkeyConfiguration] = []
        let cancellable = settings.hotkeyConfigurationPublisher.sink { configurations.append($0) }

        settings.setHotkey(expected, for: .selection)

        XCTAssertEqual(configurations.last?.selection, expected)
        XCTAssertNil(configurations.last?.window)
        withExtendedLifetime(cancellable) {}
    }

    func testLaunchAtLoginFailureRevertsPreferenceToActualState() {
        let settings = SettingsStore(defaults: defaults)
        settings.autoLaunchEnabled = true

        settings.applyLaunchAtLoginResult(.failed(actualStatus: .disabled))

        XCTAssertFalse(settings.autoLaunchEnabled)
        XCTAssertEqual(settings.launchAtLoginStatus, .disabled)
        XCTAssertNotNil(settings.launchAtLoginMessage)
    }

    func testLaunchAtLoginStatusRefreshReconcilesToggle() {
        let settings = SettingsStore(defaults: defaults)
        settings.autoLaunchEnabled = true

        settings.updateLaunchAtLoginStatus(.disabled)
        XCTAssertFalse(settings.autoLaunchEnabled)

        settings.updateLaunchAtLoginStatus(.requiresApproval)
        XCTAssertTrue(settings.autoLaunchEnabled)
        XCTAssertEqual(settings.launchAtLoginStatus, .requiresApproval)
    }

    func testClearingHotkeyPersists() {
        var settings = SettingsStore(defaults: defaults)
        settings.hotkeySelection = nil

        settings = SettingsStore(defaults: defaults)
        XCTAssertNil(settings.hotkeySelection)
    }

    func testClearingHotkeyWritesSentinelValues() {
        let settings = SettingsStore(defaults: defaults)
        settings.hotkeyScrolling = HotkeyParser.parse("ctrl+shift+s")
        settings.hotkeyScrolling = nil

        XCTAssertEqual(defaults.integer(forKey: SettingsStoreKeys.hotkeyScrollingKeyCode), -1)
        XCTAssertEqual(defaults.integer(forKey: SettingsStoreKeys.hotkeyScrollingModifiers), 0)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertNil(reloaded.hotkeyScrolling)
    }

    func testLegacyPreviewTimeoutMigratesToSaveDelay() {
        defaults.set(3.5, forKey: "settings.previewTimeoutSeconds")

        let settings = SettingsStore(defaults: defaults)

        XCTAssertEqual(settings.saveDelaySeconds, 3.5)
        XCTAssertNil(defaults.object(forKey: "settings.previewTimeoutSeconds"))
    }

    func testLegacyHotkeyMigratesToStoredKeys() {
        defaults.set("ctrl+z", forKey: "settings.hotkeySelection")

        let settings = SettingsStore(defaults: defaults)

        XCTAssertEqual(settings.hotkeySelection, HotkeyParser.parse("ctrl+z"))
        XCTAssertNil(defaults.object(forKey: "settings.hotkeySelection"))
        XCTAssertNotNil(defaults.object(forKey: "settings.hotkeySelection.keyCode"))
        XCTAssertNotNil(defaults.object(forKey: "settings.hotkeySelection.modifiers"))
    }

    func testStoredHotkeyRejectsSentinelKeyCode() {
        defaults.set(-1, forKey: "settings.hotkeySelection.keyCode")
        defaults.set(0, forKey: "settings.hotkeySelection.modifiers")

        let settings = SettingsStore(defaults: defaults)

        XCTAssertNil(settings.hotkeySelection)
    }

    func testStoredHotkeyLoadsUIntValues() {
        defaults.set(UInt(6), forKey: "settings.hotkeySelection.keyCode")
        defaults.set(UInt(NSEvent.ModifierFlags.control.rawValue), forKey: "settings.hotkeySelection.modifiers")

        let settings = SettingsStore(defaults: defaults)

        XCTAssertEqual(settings.hotkeySelection?.keyCode, 6)
        XCTAssertTrue(settings.hotkeySelection?.modifiers.contains(.control) ?? false)
    }

    func testStoredHotkeyRejectsUnmodifiedKey() {
        defaults.set(Int(kVK_ANSI_D), forKey: "settings.hotkeySelection.keyCode")
        defaults.set(0, forKey: "settings.hotkeySelection.modifiers")

        let settings = SettingsStore(defaults: defaults)

        XCTAssertNil(settings.hotkeySelection)
    }

    func testStoredHotkeyRejectsNegativeModifiersWithoutTrapping() {
        defaults.set(Int(kVK_ANSI_D), forKey: SettingsStoreKeys.hotkeySelectionKeyCode)
        defaults.set(-1, forKey: SettingsStoreKeys.hotkeySelectionModifiers)

        let settings = SettingsStore(defaults: defaults)

        XCTAssertNil(settings.hotkeySelection)
        XCTAssertEqual(defaults.integer(forKey: SettingsStoreKeys.hotkeySelectionKeyCode), -1)
        XCTAssertEqual(defaults.integer(forKey: SettingsStoreKeys.hotkeySelectionModifiers), 0)
    }

    func testStoredHotkeyRejectsOversizedUnsignedKeyCodeWithoutTrapping() {
        defaults.set(UInt.max, forKey: SettingsStoreKeys.hotkeySelectionKeyCode)
        defaults.set(UInt(NSEvent.ModifierFlags.control.rawValue), forKey: SettingsStoreKeys.hotkeySelectionModifiers)

        let settings = SettingsStore(defaults: defaults)

        XCTAssertNil(settings.hotkeySelection)
        XCTAssertEqual(defaults.integer(forKey: SettingsStoreKeys.hotkeySelectionKeyCode), -1)
    }

    func testInvalidSelectionDimmingColorFallsBackToDefault() {
        defaults.set("invalid", forKey: "settings.selectionDimmingColorHex")

        let settings = SettingsStore(defaults: defaults)

        XCTAssertEqual(
            settings.selectionDimmingColorHex,
            ColorHexCodec.defaultSelectionDimmingColorHex,
        )
    }

    func testInvalidEnumRawValuesFallBackToDefaults() {
        defaults.set("invalid", forKey: SettingsStoreKeys.previewAutoDismissBehavior)
        defaults.set("invalid", forKey: SettingsStoreKeys.previewReplacementBehavior)
        defaults.set("invalid", forKey: SettingsStoreKeys.previewDisabledOutputBehavior)
        defaults.set("invalid", forKey: SettingsStoreKeys.selectionDimmingMode)
        defaults.set("invalid", forKey: SettingsStoreKeys.selectionVisualCue)
        defaults.set("invalid", forKey: SettingsStoreKeys.saveLocationOption)
        defaults.set("invalid", forKey: SettingsStoreKeys.shutterSound)

        let settings = SettingsStore(defaults: defaults)

        XCTAssertEqual(settings.previewAutoDismissBehavior, .saveToDisk)
        XCTAssertEqual(settings.previewReplacementBehavior, .saveImmediately)
        XCTAssertEqual(settings.previewDisabledOutputBehavior, .saveToDisk)
        XCTAssertEqual(settings.selectionDimmingMode, .fullScreen)
        XCTAssertEqual(settings.selectionVisualCue, .none)
        XCTAssertEqual(settings.saveLocationOption, .downloads)
        XCTAssertEqual(settings.shutterSound, .shutter)
    }

    func testShutterSoundVolumeClampsToRange() {
        let settings = SettingsStore(defaults: defaults)
        settings.shutterSoundVolume = 1.5
        XCTAssertEqual(settings.shutterSoundVolume, 1.0)
        settings.shutterSoundVolume = -0.2
        XCTAssertEqual(settings.shutterSoundVolume, 0.0)
    }

    func testInvalidStoredShutterSoundVolumesAreRepaired() {
        for invalidValue in [Double.nan, .infinity, -.infinity] {
            defaults.set(invalidValue, forKey: SettingsStoreKeys.shutterSoundVolume)

            let settings = SettingsStore(defaults: defaults)

            XCTAssertEqual(settings.shutterSoundVolume, 1.0)
            XCTAssertEqual(defaults.double(forKey: SettingsStoreKeys.shutterSoundVolume), 1.0)
        }
    }

    func testInvalidAssignedShutterSoundVolumesFallBackToDefault() {
        let settings = SettingsStore(defaults: defaults)

        for invalidValue in [Double.nan, .infinity, -.infinity] {
            settings.shutterSoundVolume = invalidValue

            XCTAssertEqual(settings.shutterSoundVolume, 1.0)
            XCTAssertEqual(defaults.double(forKey: SettingsStoreKeys.shutterSoundVolume), 1.0)
        }
    }
}
