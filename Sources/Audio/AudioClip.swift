import Accelerate
import AVFoundation

struct AudioClip: Sendable {
    private let recording: AudioRecordingFile
    var url: URL {
        recording.url
    }

    let sampleRate: Double
    let totalFrames: Int64
    let peaks: [Float]
    let gapWindows: [Range<Int64>]

    init(recording: AudioRecordingFile, gapFrames: [Int64] = []) throws {
        let input = try AVAudioFile(forReading: recording.url, commonFormat: .pcmFormatFloat32, interleaved: true)
        guard input.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.recording = recording
        sampleRate = input.processingFormat.sampleRate
        totalFrames = input.length
        peaks = try Self.waveform(from: input)
        gapWindows = Self.audibleGaps(in: input, at: gapFrames)
    }

    /// Only flag a break in ongoing sound. Require at least -40 dBFS RMS in the
    /// same channel for the 10 ms on either side, and keep both windows inside the trim.
    private static func audibleGaps(in input: AVAudioFile, at frames: [Int64]) -> [Range<Int64>] {
        guard !frames.isEmpty else { return [] }
        let span = Int64((input.processingFormat.sampleRate * 0.01).rounded())
        guard span > 0, let count = AVAudioFrameCount(exactly: 2 * span),
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: count)
        else { return [] }
        let channels = Int(input.processingFormat.channelCount)
        return frames.compactMap { frame in
            guard frame >= span, frame <= input.length - span else { return nil }
            input.framePosition = frame - span
            guard (try? input.read(into: buffer, frameCount: count)) != nil,
                  buffer.frameLength == count, let samples = buffer.floatChannelData?[0]
            else { return nil }

            for channel in 0 ..< channels {
                var before: Float = 0
                var after: Float = 0
                vDSP_rmsqv(samples + channel, channels, &before, vDSP_Length(span))
                vDSP_rmsqv(samples + channel + Int(span) * channels, channels, &after, vDSP_Length(span))
                if before >= 0.01, after >= 0.01 {
                    return (frame - span) ..< (frame + span)
                }
            }
            return nil
        }
    }

    func save(_ selection: Range<Int64>, in directory: SaveDirectory, filename: String) throws -> URL {
        try FileSaveService.publish(to: directory, filename: filename) { file in
            try export(selection, to: file)
        }.url
    }

    /// Save As supplies the exact destination chosen in the save panel.
    func write(_ selection: Range<Int64>, to url: URL) throws {
        _ = try FileSaveService.publish(
            to: SaveDirectory(url: url.deletingLastPathComponent()),
            filename: url.lastPathComponent,
            collision: .replace,
        ) { file in
            try export(selection, to: file)
        }
    }

    private func export(_ selection: Range<Int64>, to file: FileHandle) throws {
        guard !selection.isEmpty, selection.lowerBound >= 0, selection.upperBound <= totalFrames else {
            throw CocoaError(.fileWriteUnknown)
        }
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        try WaveWriter.write(to: file, format: input.processingFormat) { destination in
            try input.readFrames(selection) { samples, count, offset in
                let bytes = UInt32(count * MemoryLayout<Float>.size)
                var written = bytes
                let byteOffset = offset * Int64(input.processingFormat.streamDescription.pointee.mBytesPerFrame)
                let status = AudioFileWriteBytes(destination, false, byteOffset, &written, samples)
                guard status == noErr, written == bytes else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }

    private static func waveform(from input: AVAudioFile) throws -> [Float] {
        let framesPerPeak = (input.length + 1023) / 1024
        let channels = Int(input.processingFormat.channelCount)
        var peaks = [Float](repeating: 0, count: Int((input.length + framesPerPeak - 1) / framesPerPeak))
        try input.readFrames(0 ..< input.length) { samples, count, offset in
            var index = 0
            while index < count {
                let frame = offset + Int64(index / channels)
                let bucket = Int(frame / framesPerPeak)
                let length = min(count - index, Int(framesPerPeak - frame % framesPerPeak) * channels)
                var peak: Float = 0
                vDSP_maxmgv(samples + index, 1, &peak, vDSP_Length(length))
                peaks[bucket] = max(peaks[bucket], peak)
                index += length
            }
        }
        return peaks
    }
}

private extension AVAudioFile {
    func readFrames(
        _ range: Range<Int64>,
        consume: (UnsafePointer<Float>, Int, Int64) throws -> Void,
    ) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: 8192),
              let samples = buffer.floatChannelData?[0]
        else { throw CocoaError(.fileReadUnknown) }

        framePosition = range.lowerBound
        var position = range.lowerBound
        while position < range.upperBound {
            let frames = min(Int64(buffer.frameCapacity), range.upperBound - position)
            try read(into: buffer, frameCount: AVAudioFrameCount(frames))
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let count = Int(buffer.frameLength) * Int(processingFormat.channelCount)
            try consume(samples, count, position - range.lowerBound)
            position += Int64(buffer.frameLength)
        }
    }
}
