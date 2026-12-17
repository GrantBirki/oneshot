import AVFAudio
import CoreAudio
@testable import OneShot
import XCTest

@MainActor
final class AudioRecorderTests: XCTestCase {
    func testRepeatedFormatNotificationsIgnoreMetadataButDetectSampleChanges() throws {
        let original = try format()
        let expected = AudioStreamLayout(original)
        var refreshed = original
        refreshed.mFormatFlags |= kAudioFormatFlagIsNonMixable
        refreshed.mReserved = 1
        XCTAssertEqual(AudioStreamLayout(refreshed), expected)
        XCTAssertNotEqual(try AudioStreamLayout(format(rate: 44100)), expected)
        XCTAssertNotEqual(try AudioStreamLayout(format(channels: 1)), expected)
        XCTAssertNotEqual(try AudioStreamLayout(format(interleaved: false)), expected)
        refreshed.mFormatFlags &= ~kAudioFormatFlagIsFloat
        XCTAssertNotEqual(AudioStreamLayout(refreshed), expected)
    }

    func testPrivateAggregateOnlyIncludesTheRequestedSources() throws {
        let system = AudioRecorder.deviceProperties(tapUID: "tap", microphoneUID: nil)
        XCTAssertEqual(system[kAudioAggregateDeviceIsPrivateKey] as? Bool, true)
        XCTAssertNil(system[kAudioAggregateDeviceSubDeviceListKey])
        let taps = try XCTUnwrap(system[kAudioAggregateDeviceTapListKey] as? [[String: String]])
        XCTAssertEqual(taps, [[kAudioSubTapUIDKey: "tap"]])

        let mixed = AudioRecorder.deviceProperties(tapUID: "tap", microphoneUID: "mic")
        XCTAssertEqual(mixed[kAudioAggregateDeviceMainSubDeviceKey] as? String, "tap")
        let devices = try XCTUnwrap(mixed[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]])
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?[kAudioSubDeviceUIDKey] as? String, "mic")
        XCTAssertEqual(devices.first?[kAudioSubDeviceDriftCompensationKey] as? Bool, true)
    }

    func testSingleSourceKeepsNativeLayoutAndMixedCaptureUsesTheTapClock() throws {
        let tap = try format(rate: 96000)
        let mic = try format(channels: 1)
        let synced = try format(rate: 96000, channels: 1)
        let system = try AudioRecorder.inputFormat(inputs: [tap], output: tap, tapped: tap, microphone: nil)
        let microphone = try AudioRecorder.inputFormat(inputs: [mic], output: nil, tapped: nil, microphone: mic)
        let mixed = try AudioRecorder.inputFormat(inputs: [synced, tap], output: tap, tapped: tap, microphone: mic)
        XCTAssertEqual(AudioStreamLayout(system), AudioStreamLayout(tap))
        XCTAssertEqual(AudioStreamLayout(microphone), AudioStreamLayout(mic))
        XCTAssertEqual(AudioStreamLayout(mixed), AudioStreamLayout(tap))
    }

    func testRejectsMissingReorderedAndUnsynchronizedStreams() throws {
        let tap = try format()
        let mic = try format(channels: 1)
        let otherRate = try format(rate: 44100)
        let unsynced = try format(rate: 44100, channels: 1)
        for inputs in [[tap], [tap, mic], [mic, otherRate], [unsynced, tap], [mic, mic, tap]] {
            XCTAssertThrowsError(try AudioRecorder.inputFormat(
                inputs: inputs, output: tap, tapped: tap, microphone: mic,
            )) { XCTAssertEqual($0 as? AudioRecordingError, .unsupportedFormat) }
        }
        XCTAssertThrowsError(try AudioRecorder.inputFormat(
            inputs: [tap], output: otherRate, tapped: tap, microphone: nil,
        ))
    }

    private func format(
        rate: Double = 48000, channels: UInt32 = 2, interleaved: Bool = true,
    ) throws -> AudioStreamBasicDescription {
        let audio = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved,
        ))
        return audio.streamDescription.pointee
    }
}
