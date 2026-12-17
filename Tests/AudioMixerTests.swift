import AVFAudio
@testable import OneShot
import XCTest

final class AudioMixerTests: XCTestCase {
    func testMonoMicrophoneIsCenteredAndMixedFileKeepsSystemRateAndFloatHeadroom() throws {
        let microphone = try buffer([[1, -0.5]])
        for interleaved in [false, true] {
            let system = try buffer([[0.5, -1], [1.5, 0.25]], interleaved: interleaved)
            let recording = try AudioRecordingFile()
            let writer = try AudioCaptureWriter(
                url: recording.url, format: system.format.streamDescription.pointee,
                microphoneFormat: microphone.format.streamDescription.pointee, maxFrames: 2,
            )
            withBuffers(microphone, system) { buffers in
                writer.append(buffers.unsafePointer, at: AudioTimeStamp())
            }
            XCTAssertEqual(writer.takePeak(), 1.25)
            XCTAssertEqual(writer.elapsed, 2 / 96000)
            try writer.finish()
            let file = try AVAudioFile(forReading: recording.url)
            XCTAssertEqual(file.fileFormat.sampleRate, 96000)
            XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatFloat32)
            XCTAssertEqual(file.length, 2)
            let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2))
            try file.read(into: output)
            let channels = try XCTUnwrap(output.floatChannelData)
            XCTAssertEqual(Array(UnsafeBufferPointer(start: channels[0], count: 2)), [0.75, -0.75])
            XCTAssertEqual(Array(UnsafeBufferPointer(start: channels[1], count: 2)), [1.25, -0.125])
        }
    }

    func testStereoInputsPreserveChannelOrderAcrossLayouts() throws {
        for micPlanar in [true, false] {
            for tapPlanar in [true, false] {
                let mic = try buffer([[1, -0.5], [-1, 0.5]], interleaved: !micPlanar)
                let tap = try buffer([[0.5, 0.5], [-0.5, 0]], interleaved: !tapPlanar)
                let mixer = try AudioMixer(
                    system: tap.format.streamDescription.pointee, microphone: mic.format.streamDescription.pointee,
                    maxFrames: 16,
                )
                try withBuffers(mic, tap) { buffers in
                    let result = try XCTUnwrap(mixer.mix(buffers.unsafePointer))
                    let samples = try XCTUnwrap(result.mBuffers.mData?.assumingMemoryBound(to: Float.self))
                    XCTAssertEqual(result.mBuffers.mDataByteSize, 16)
                    XCTAssertEqual(Array(UnsafeBufferPointer(start: samples, count: 4)), [0.75, -0.75, 0, 0.25])
                }
            }
        }
    }

    func testUnexpectedLayoutAndUnequalLengthsStopBeforeWriting() throws {
        let mic = try buffer([[1, -1]])
        let tap = try buffer([[0, 0], [0, 0]])
        let format = tap.format.streamDescription.pointee
        let micFormat = mic.format.streamDescription.pointee
        let mixer = try AudioMixer(system: format, microphone: micFormat, maxFrames: 2)
        XCTAssertNil(mixer.mix(mic.audioBufferList))
        withBuffers(tap, mic) { XCTAssertNil(mixer.mix($0.unsafePointer)) }
        let tooSmall = try AudioMixer(system: format, microphone: micFormat, maxFrames: 1)
        let recording = try AudioRecordingFile()
        let writer = try AudioCaptureWriter(
            url: recording.url, format: format, microphoneFormat: micFormat, maxFrames: 2,
        )
        withBuffers(mic, tap) { buffers in
            XCTAssertNil(tooSmall.mix(buffers.unsafePointer))
            let inputs = Array(buffers)
            for index in buffers.indices {
                buffers[index].mDataByteSize = 0
                buffers[index].mData = nil
            }
            writer.append(buffers.unsafePointer, at: AudioTimeStamp())
            XCTAssertNil(writer.failure)
            XCTAssertEqual(writer.elapsed, 0)
            for index in buffers.indices {
                buffers[index] = inputs[index]
            }
            writer.append(buffers.unsafePointer, at: AudioTimeStamp())
            buffers[0].mDataByteSize -= 1
            XCTAssertNil(mixer.mix(buffers.unsafePointer))
            buffers[0].mDataByteSize += 1
            buffers[1].mDataByteSize /= 2
            writer.append(buffers.unsafePointer, at: AudioTimeStamp())
            buffers[1].mDataByteSize *= 2
            buffers[1].mData = nil
            XCTAssertNil(mixer.mix(buffers.unsafePointer))
        }
        XCTAssertEqual(writer.failure, .discontinuity)
        XCTAssertThrowsError(try writer.finish())
        XCTAssertEqual(try AVAudioFile(forReading: recording.url).length, 2)
    }

    func testRejectsUnsupportedChannelLayoutsAndUnsynchronizedRates() throws {
        var mic = try buffer([[1, -1]]).format.streamDescription.pointee
        let tap = try buffer([[0, 0], [0, 0]]).format.streamDescription.pointee
        XCTAssertThrowsError(try AudioMixer(system: mic, microphone: tap, maxFrames: 2))
        XCTAssertThrowsError(try AudioMixer(system: tap, microphone: mic, maxFrames: 0))
        mic.mSampleRate = 44100
        XCTAssertThrowsError(try AudioMixer(system: tap, microphone: mic, maxFrames: 2))
    }

    private func buffer(_ channels: [[Float]], interleaved: Bool = true) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 96000,
            channels: UInt32(channels.count), interleaved: interleaved,
        ))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        buffer.frameLength = 2
        let data = try XCTUnwrap(buffer.floatChannelData)
        for (index, samples) in channels.enumerated() {
            data[index][0] = samples[0]
            data[index][buffer.stride] = samples[1]
        }
        return buffer
    }

    private func withBuffers(
        _ first: AVAudioPCMBuffer, _ second: AVAudioPCMBuffer,
        _ body: (UnsafeMutableAudioBufferListPointer) throws -> Void,
    ) rethrows {
        let buffers = Array(UnsafeMutableAudioBufferListPointer(first.mutableAudioBufferList)) +
            Array(UnsafeMutableAudioBufferListPointer(second.mutableAudioBufferList))
        let list = AudioBufferList.allocate(maximumBuffers: buffers.count)
        defer { list.unsafeMutablePointer.deallocate() }
        for (index, buffer) in buffers.enumerated() {
            list[index] = buffer
        }
        try withExtendedLifetime((first, second)) { try body(list) }
    }
}
