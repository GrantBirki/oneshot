import AVFAudio
@testable import OneShot
import XCTest

final class AudioCaptureWriterTests: XCTestCase {
    func testRecordingPreservesSamplesAndOmitsPausedTime() throws {
        for rate in [44100.0, 48000, 96000] {
            for interleaved in [true, false] {
                let recording = try AudioRecordingFile()
                let buffer = try stereoBuffer(rate: rate, interleaved: interleaved)
                let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
                let attributes = try FileManager.default.attributesOfItem(atPath: recording.url.path)
                XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
                writer.append(buffer.audioBufferList, at: timestamp(0, hostSeconds: 0))
                writer.append(buffer.audioBufferList, at: timestamp(2, hostSeconds: 2 / rate))
                XCTAssertEqual(writer.takePeak(), 1.5)
                XCTAssertEqual(writer.takePeak(), 0)
                writer.resetClock()
                writer.append(buffer.audioBufferList, at: timestamp(rate, hostSeconds: 1))
                XCTAssertEqual(writer.elapsed, 6 / rate)
                try writer.finish()
                XCTAssertTrue(writer.gapFrames.isEmpty)

                let file = try AVAudioFile(
                    forReading: recording.url, commonFormat: .pcmFormatFloat32, interleaved: true,
                )
                XCTAssertEqual(file.fileFormat.sampleRate, rate)
                XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatFloat32)
                XCTAssertEqual(file.fileFormat.channelCount, 2)
                XCTAssertEqual(file.length, 6)
                let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 6))
                try file.read(into: output)
                let samples = try XCTUnwrap(output.floatChannelData?[0])
                let expected: [Float] = [1e-10, 1.222, -0.33333, -1.5]
                let actual = UnsafeBufferPointer(start: samples, count: Int(output.frameLength) * 2)
                XCTAssertEqual(actual.map(\.bitPattern), (expected + expected + expected).map(\.bitPattern))
            }
        }
    }

    func testClockJumpsKeepEverySampleInOrderWithoutAddingSilence() throws {
        for interleaved in [true, false] {
            let recording = try AudioRecordingFile()
            let buffer = try stereoBuffer(rate: 48000, interleaved: interleaved)
            let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
            let samples = try XCTUnwrap(buffer.floatChannelData)
            // A one-frame gap, a large jump, then a clock restart and a contiguous buffer.
            let times: [Double] = [0, 3, 480_000, 0, 2]
            var expected: [Float] = []
            for (index, time) in times.enumerated() {
                samples[0][0] = Float(index)
                writer.append(buffer.audioBufferList, at: timestamp(time))
                expected += [Float(index), 1.222, -0.33333, -1.5]
            }
            XCTAssertNil(writer.failure)
            XCTAssertEqual(writer.elapsed, 10.0 / 48000)
            writer.resetClock()
            try writer.finish()
            XCTAssertTrue(writer.gapFrames.isEmpty)

            let file = try AVAudioFile(forReading: recording.url, commonFormat: .pcmFormatFloat32, interleaved: true)
            XCTAssertEqual(file.length, 10)
            let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 10))
            try file.read(into: output)
            let data = try XCTUnwrap(output.floatChannelData?[0])
            let actual = UnsafeBufferPointer(start: data, count: Int(output.frameLength) * 2)
            XCTAssertEqual(actual.map(\.bitPattern), expected.map(\.bitPattern))
        }
    }

    func testConfirmedGapsUseSavedFramePositionsAndSurvivePause() throws {
        for rate in [44100.0, 48000, 96000] {
            let recording = try AudioRecordingFile()
            let buffer = try stereoBuffer(rate: rate, interleaved: true)
            let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
            writer.append(buffer.audioBufferList, at: timestamp(0, hostSeconds: 0))
            // The sample clock reports 50 ms missing. The host clock agrees within 2 ms.
            writer.append(buffer.audioBufferList, at: timestamp(2 + rate / 20, hostSeconds: 2 / rate + 0.052))
            writer.resetClock()
            writer.append(buffer.audioBufferList, at: timestamp(rate, hostSeconds: 1))
            writer.append(buffer.audioBufferList, at: timestamp(rate + 2 + rate / 10, hostSeconds: 1.1 + 2 / rate))
            try writer.finish()
            XCTAssertEqual(writer.gapFrames, [2, 6])
            XCTAssertEqual(try AVAudioFile(forReading: recording.url).length, 8)
        }
    }

    func testSmallGapsClockResetsAndDisagreeingClocksAreQuiet() throws {
        let recording = try AudioRecordingFile()
        let buffer = try stereoBuffer(rate: 48000, interleaved: true)
        let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
        let gaps: [(sample: Double, host: Double)] = [
            (0.049, 0.049), (0.051, 0.049), (0.049, 0.051),
            (0.1, 0.106), (0.1, 0), (0, 0.1), (-0.1, 0.1), (0.1, -0.1),
        ]
        for gap in gaps {
            writer.resetClock()
            writer.append(buffer.audioBufferList, at: timestamp(48000, hostSeconds: 1))
            let next = timestamp(48002 + 48000 * gap.sample, hostSeconds: 1 + 2.0 / 48000 + gap.host)
            writer.append(buffer.audioBufferList, at: next)
        }
        try writer.finish()
        XCTAssertTrue(writer.gapFrames.isEmpty)
    }

    func testMissingOrInvalidClockBreaksGapDetectionUntilTheNextValidPair() throws {
        let recording = try AudioRecordingFile()
        let buffer = try stereoBuffer(rate: 48000, interleaved: true)
        let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
        var hostOnly = timestamp(48000, hostSeconds: 1)
        hostOnly.mFlags = .hostTimeValid
        for invalid in [timestamp(48000), hostOnly, timestamp(.nan, hostSeconds: 1)] {
            writer.resetClock()
            writer.append(buffer.audioBufferList, at: timestamp(0, hostSeconds: 0))
            writer.append(buffer.audioBufferList, at: invalid)
            writer.append(buffer.audioBufferList, at: timestamp(96000, hostSeconds: 2))
            writer.append(buffer.audioBufferList, at: timestamp(144_000, hostSeconds: 3))
        }
        try writer.finish()
        XCTAssertEqual(writer.gapFrames, [6, 14, 22])
    }

    func testOutputChangeStillStopsAfterClockReset() throws {
        let recording = try AudioRecordingFile()
        let buffer = try stereoBuffer(rate: 48000, interleaved: true)
        let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
        writer.append(buffer.audioBufferList, at: timestamp(100))
        writer.append(buffer.audioBufferList, at: timestamp(0))
        writer.fail(.outputChanged)
        writer.append(buffer.audioBufferList, at: timestamp(2))
        XCTAssertEqual(writer.failure, .outputChanged)
        XCTAssertThrowsError(try writer.finish())
        XCTAssertEqual(try AVAudioFile(forReading: recording.url).length, 4)
    }

    func testMicrophoneOnlyKeepsMonoLevelAndStopsOnDisconnect() throws {
        let recording = try AudioRecordingFile()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        buffer.frameLength = 1
        let sample: Float = -0.123456
        buffer.floatChannelData?[0][0] = sample
        let writer = try AudioCaptureWriter(url: recording.url, format: format.streamDescription.pointee)
        writer.append(buffer.audioBufferList, at: timestamp(0))
        writer.fail(.inputChanged)
        writer.append(buffer.audioBufferList, at: timestamp(1))
        XCTAssertThrowsError(try writer.finish()) {
            XCTAssertEqual($0 as? AudioRecordingError, .inputChanged)
        }
        let file = try AVAudioFile(forReading: recording.url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.sampleRate, 44100)
        XCTAssertEqual(file.length, 1)
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1))
        try file.read(into: output)
        XCTAssertEqual(output.floatChannelData?[0][0], sample)
    }

    func testPlanarInputIgnoresEmptyBuffersButStopsWhenOnlyOneChannelIsEmpty() throws {
        let recording = try AudioRecordingFile()
        let buffer = try stereoBuffer(rate: 48000, interleaved: false)
        let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
        writer.append(buffer.audioBufferList, at: timestamp(0))

        withExtendedLifetime(buffer) {
            let channels = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let bytes = channels[1].mDataByteSize
            channels[0].mDataByteSize = 0
            channels[1].mDataByteSize = 0
            writer.append(channels.unsafePointer, at: timestamp(2))
            XCTAssertNil(writer.failure)

            channels[1].mDataByteSize = bytes
            writer.append(channels.unsafePointer, at: timestamp(2))
            XCTAssertEqual(writer.failure, .discontinuity)
        }
        XCTAssertThrowsError(try writer.finish())
        XCTAssertEqual(try AVAudioFile(forReading: recording.url).length, 2)
    }

    func testChangedChannelCountDoesNotAppendCorruptedFrames() throws {
        let recording = try AudioRecordingFile()
        let buffer = try stereoBuffer(rate: 48000, interleaved: true)
        let writer = try AudioCaptureWriter(url: recording.url, format: buffer.format.streamDescription.pointee)
        writer.append(buffer.audioBufferList, at: timestamp(0))
        var changed = buffer.audioBufferList.pointee
        changed.mBuffers.mNumberChannels = 1
        writer.append(&changed, at: timestamp(2))
        XCTAssertEqual(writer.failure, .discontinuity)
        XCTAssertThrowsError(try writer.finish())
        XCTAssertEqual(try AVAudioFile(forReading: recording.url).length, 2)
    }

    func testUnsupportedInputAndFileCreationFailure() throws {
        let recording = try AudioRecordingFile()
        let integerFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true,
        ))
        let integer = integerFormat.streamDescription.pointee
        XCTAssertThrowsError(try AudioCaptureWriter(url: recording.url, format: integer)) {
            XCTAssertEqual($0 as? AudioRecordingError, .unsupportedFormat)
        }
        let buffer = try stereoBuffer(rate: 48000, interleaved: true)
        let missing = recording.url.appendingPathComponent("missing.caf")
        XCTAssertThrowsError(try AudioCaptureWriter(url: missing, format: buffer.format.streamDescription.pointee)) {
            XCTAssertEqual($0 as? AudioRecordingError, .writeFailed)
        }
    }

    private func stereoBuffer(rate: Double, interleaved: Bool) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: rate,
            channels: 2,
            interleaved: interleaved,
        ))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        buffer.frameLength = 2
        let channels = try XCTUnwrap(buffer.floatChannelData)
        channels[0][0] = 1e-10
        channels[0][buffer.stride] = -0.33333
        channels[1][0] = 1.222
        channels[1][buffer.stride] = -1.5
        return buffer
    }

    private func timestamp(_ sample: Double, hostSeconds: Double? = nil) -> AudioTimeStamp {
        var time = AudioTimeStamp()
        time.mSampleTime = sample
        time.mFlags = .sampleTimeValid
        if let hostSeconds {
            time.mHostTime = AVAudioTime.hostTime(forSeconds: 100_000) + AVAudioTime.hostTime(forSeconds: hostSeconds)
            time.mFlags.insert(.hostTimeValid)
        }
        return time
    }
}
