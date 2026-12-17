@testable import OneShot
import XCTest

@MainActor
final class AudioSettingsTests: XCTestCase {
    func testAudioPreferencesSurviveRelaunch() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.audioSource, .system)
        XCTAssertEqual(settings.audioPanelTransparency, 0.55)
        XCTAssertNil(defaults.object(forKey: SettingsStoreKeys.audioPanelTransparency))
        settings.audioPanelTransparency = 1
        XCTAssertEqual(SettingsStore(defaults: defaults).audioPanelTransparency, 1)

        settings.audioPanelTransparency = 0.35
        for source in [AudioSource.microphone, .both, .system] {
            settings.audioSource = source
            let restored = SettingsStore(defaults: defaults)
            let controller = AudioCaptureController(settings: restored)
            XCTAssertEqual(controller.state.source, source)
            XCTAssertEqual(controller.state.phase, .ready)
            XCTAssertNil(controller.state.microphoneUID)
            XCTAssertEqual(restored.audioPanelTransparency, 0.35)
        }
    }

    func testInvalidAudioPreferencesAreHandled() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("unknown", forKey: SettingsStoreKeys.audioSource)
        defaults.set(Double.nan, forKey: SettingsStoreKeys.audioPanelTransparency)
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.audioSource, .system)
        XCTAssertEqual(settings.audioPanelTransparency, 0.55)
        XCTAssertEqual(defaults.double(forKey: SettingsStoreKeys.audioPanelTransparency), 0.55)

        settings.audioPanelTransparency = -0.2
        XCTAssertEqual(settings.audioPanelTransparency, 0)
        XCTAssertEqual(defaults.double(forKey: SettingsStoreKeys.audioPanelTransparency), 0)
        settings.audioPanelTransparency = 1.2
        XCTAssertEqual(settings.audioPanelTransparency, 1)
        settings.audioPanelTransparency = .infinity
        XCTAssertEqual(settings.audioPanelTransparency, 0.55)
        XCTAssertEqual(defaults.double(forKey: SettingsStoreKeys.audioPanelTransparency), 0.55)
    }
}
