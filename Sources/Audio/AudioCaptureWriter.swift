import Accelerate
import AudioToolbox
import AVFAudio
import Synchronization

/// One Core Audio I/O callback owns the file and sample clock until the device stops.
/// The UI reads only atomic counters. No audio buffers escape the callback.
final class AudioCaptureWriter: @unchecked Sendable {
    private let url: URL
    private let format: AudioStreamBasicDescription
    private var file: ExtAudioFileRef?
    private var nextSampleTime: Float64?
    private let frameCount = Atomic<Int64>(0)
    private let peak = Atomic<UInt32>(0)
    private let failureCode = Atomic<UInt8>(0)

    init(url: URL, format: AudioStreamBasicDescription) throws {
        self.url = url
        self.format = format
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mBitsPerChannel == 32, format.mFramesPerPacket == 1,
              format.mChannelsPerFrame > 0, format.mSampleRate > 0,
              format.mBytesPerFrame == (planar ? 1 : format.mChannelsPerFrame) * 4
        else { throw AudioRecordingError.unsupportedFormat }

        var client = format
        var diskFormat = format
        diskFormat.mFormatFlags &= ~kAudioFormatFlagIsNonInterleaved
        diskFormat.mBytesPerFrame = 4 * format.mChannelsPerFrame
        diskFormat.mBytesPerPacket = diskFormat.mBytesPerFrame
        try check(ExtAudioFileCreateWithURL(
            url as CFURL, kAudioFileCAFType, &diskFormat, nil, 0, &file,
        ))
        guard let file else { throw AudioRecordingError.writeFailed }
        try check(ExtAudioFileSetProperty(
            file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client,
        ))
        // Allocate Core Audio's asynchronous write buffer before starting the realtime thread.
        try check(ExtAudioFileWriteAsync(file, 0, nil))
    }

    deinit {
        if let file {
            ExtAudioFileDispose(file)
        }
    }

    var elapsed: TimeInterval {
        Double(frameCount.load(ordering: .relaxed)) / format.mSampleRate
    }

    func takePeak() -> Float {
        Float(bitPattern: peak.exchange(0, ordering: .relaxed))
    }

    var failure: AudioRecordingError? {
        AudioRecordingError(rawValue: failureCode.load(ordering: .relaxed))
    }

    func outputChanged() {
        fail(.outputChanged)
    }

    private func fail(_ error: AudioRecordingError) {
        _ = failureCode.compareExchange(expected: 0, desired: error.rawValue, ordering: .relaxed)
    }

    func resetClock() {
        nextSampleTime = nil
    }

    func append(_ input: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        guard failureCode.load(ordering: .relaxed) == 0, let file else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = format.mChannelsPerFrame
        guard buffers.count == (planar ? Int(channels) : 1) else {
            return fail(.discontinuity)
        }

        let bytes = buffers[0].mDataByteSize
        guard bytes > 0 else { return }
        guard bytes.isMultiple(of: format.mBytesPerFrame) else { return fail(.discontinuity) }
        let frames = bytes / format.mBytesPerFrame
        if time.mFlags.contains(.sampleTimeValid) {
            if let nextSampleTime, abs(nextSampleTime - time.mSampleTime) >= 1 {
                return fail(.discontinuity)
            }
            nextSampleTime = time.mSampleTime + Double(frames)
        } else {
            nextSampleTime = nil
        }

        var maximum: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize == bytes,
                  buffer.mNumberChannels == (planar ? 1 : channels)
            else { return fail(.discontinuity) }
            var magnitude: Float = 0
            vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &magnitude, vDSP_Length(bytes / 4))
            maximum = max(maximum, magnitude)
        }
        guard ExtAudioFileWriteAsync(file, frames, input) == noErr else { return fail(.writeFailed) }
        // Nonnegative Float bit patterns sort in the same order as their magnitudes.
        _ = peak.max(maximum.bitPattern, ordering: .relaxed)
        _ = frameCount.wrappingAdd(Int64(frames), ordering: .relaxed)
    }

    func finish() throws {
        guard let file else { return }
        self.file = nil
        try check(ExtAudioFileDispose(file))
        if let failure {
            throw failure
        }
        guard try AVAudioFile(forReading: url).length == frameCount.load(ordering: .relaxed) else {
            throw AudioRecordingError.writeFailed
        }
    }

    private func check(_ result: OSStatus) throws {
        guard result == noErr else { throw AudioRecordingError.writeFailed }
    }
}
