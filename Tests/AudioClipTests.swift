import AVFoundation
@testable import OneShot
import XCTest

final class AudioClipTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    func testGapChecksSoundOnBothSidesInTheSameChannel() throws {
        // Silence, right-channel sound, left-channel sound, then quiet background noise.
        var samples = [Float](repeating: 0, count: 9600 * 2)
        for frame in 2400 ..< 4800 {
            samples[frame * 2 + 1] = 0.1
        }
        for frame in 4800 ..< 9600 {
            samples[frame * 2] = frame < 7200 ? 0.1 : 0.001
        }
        let clip = try makeClip(samples, gaps: [0, 1200, 2400, 3600, 4800, 6000, 7200, 8400, 9600])
        XCTAssertEqual(clip.gapWindows, [3120 ..< 4080, 5520 ..< 6480])
    }

    func testTrimPreservesEverySelectedSampleAcrossBufferBoundaries() throws {
        let frames = 18293
        var samples = (0 ..< frames * 2).map { Float($0) / Float(frames) }
        samples[14] = -0.0
        samples[15] = 1e-35
        samples[16384] = -2.5
        samples[frames * 2 - 1] = 3.125
        let destination = folder.appendingPathComponent("selection.wav")

        for rate in [44100.0, 48000, 96000] {
            let clip = try makeClip(samples, rate: rate)
            XCTAssertEqual(clip.sampleRate, rate)
            XCTAssertEqual(clip.totalFrames, Int64(frames))
            XCTAssertLessThanOrEqual(clip.peaks.count, 1024)
            XCTAssertEqual(clip.peaks.max(), 3.125)

            try clip.write(7 ..< 18291, to: destination)

            let decoded = try readWave(destination, rate: rate, channels: 2)
            XCTAssertEqual(decoded.map(\.bitPattern), samples[14 ..< 36582].map(\.bitPattern))
        }
    }

    func testSingleFrameAndWholeTakeKeepDistinctChannels() throws {
        let samples: [Float] = [-0.25, 0.5, -1.5, 0, 0, 1e-12]
        let clip = try makeClip(samples)
        XCTAssertEqual(clip.peaks, [0.5, 1.5, 1e-12])
        let name = FilenameFormatter.makeFilename(prefix: "audio", fileExtension: "wav")
        XCTAssertTrue(name.hasPrefix("audio_"))
        XCTAssertTrue(name.hasSuffix(".wav"))
        let directory = SaveDirectory(url: folder)

        let first = try clip.save(0 ..< 3, in: directory, filename: name)
        let second = try clip.save(2 ..< 3, in: directory, filename: name)

        XCTAssertEqual(first.lastPathComponent, name)
        XCTAssertEqual(second.lastPathComponent, "\(first.deletingPathExtension().lastPathComponent)-2.wav")
        XCTAssertEqual(try readWave(first, channels: 2), samples)
        XCTAssertEqual(try readWave(second, channels: 2), [0, 1e-12])
    }

    func testInvalidTrimLeavesDestinationAndNoPartialFiles() throws {
        let clip = try makeClip([0, 1, 2], channels: 1)
        let destination = folder.appendingPathComponent("existing.wav")
        let existing = Data("original".utf8)
        try existing.write(to: destination)

        for range: Range<Int64> in [0 ..< 0, -1 ..< 1, 0 ..< 4] {
            XCTAssertThrowsError(try clip.write(range, to: destination))
        }

        XCTAssertEqual(try Data(contentsOf: destination), existing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["existing.wav"])
    }

    func testSaveRejectsReplacedFolderAndCanRetryElsewhere() throws {
        let clip = try makeClip([0, 0.125, 0], channels: 1)
        let target = folder.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let directory = try SaveDirectory(url: target, identifier: SaveDirectory.identifier(for: target))
        try FileManager.default.moveItem(at: target, to: folder.appendingPathComponent("moved"))
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)

        XCTAssertThrowsError(try clip.save(1 ..< 2, in: directory, filename: "clip.wav"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])

        let recovered = folder.appendingPathComponent("recovered.wav")
        try clip.write(1 ..< 2, to: recovered)
        XCTAssertEqual(try readWave(recovered, channels: 1), [0.125])
    }

    private func makeClip(
        _ samples: [Float], rate: Double = 48000, channels: UInt32 = 2, gaps: [Int64] = [],
    ) throws -> AudioClip {
        let file = try AudioRecordingFile()
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: true,
        ))
        let frames = UInt32(samples.count) / channels
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try XCTUnwrap(buffer.floatChannelData)[0].update(from: samples, count: samples.count)
        let output = try AVAudioFile(
            forWriting: file.url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: true,
        )
        try output.write(from: buffer)
        output.close()
        return try AudioClip(recording: file, gapFrames: gaps)
    }

    private func readWave(_ url: URL, rate: Double = 48000, channels: UInt32) throws -> [Float] {
        XCTAssertEqual(try Data(contentsOf: url).prefix(4), Data("RIFF".utf8))
        let audio = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        XCTAssertEqual(audio.fileFormat.sampleRate, rate)
        XCTAssertEqual(audio.fileFormat.channelCount, channels)
        XCTAssertEqual(audio.fileFormat.commonFormat, .pcmFormatFloat32)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
        var result: [Float] = []
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            result.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength * channels)))
        }
        return result
    }
}
