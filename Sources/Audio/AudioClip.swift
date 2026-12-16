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

    init(recording: AudioRecordingFile) throws {
        let input = try AVAudioFile(forReading: recording.url, commonFormat: .pcmFormatFloat32, interleaved: true)
        guard input.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.recording = recording
        sampleRate = input.processingFormat.sampleRate
        totalFrames = input.length
        peaks = try Self.waveform(from: input)
    }

    func save(_ selection: Range<Int64>, in directory: SaveDirectory, filename: String) throws -> URL {
        try FileSaveService.publish(to: directory, filename: filename) { file in
            try export(selection, to: file)
        }.url
    }

    /// Save As and a file promise both supply an exact, previously chosen destination.
    func write(_ selection: Range<Int64>, to url: URL) throws {
        _ = try FileSaveService.publish(
            to: SaveDirectory(url: url.deletingLastPathComponent()),
            filename: url.lastPathComponent,
            replaceExisting: true,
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
