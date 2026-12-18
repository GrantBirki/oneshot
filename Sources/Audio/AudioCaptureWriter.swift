import Accelerate
import AudioToolbox
import AVFAudio
import Synchronization

/// One Core Audio I/O callback owns the file and sample clock until the device stops.
/// The UI reads only atomic counters. No audio buffers escape the callback.
final class AudioCaptureWriter: @unchecked Sendable {
    private let url: URL
    private let format: AudioStreamBasicDescription
    private let mixer: AudioMixer?
    private var file: ExtAudioFileRef?
    private let hostTicksPerSecond = Double(AVAudioTime.hostTime(forSeconds: 1))
    private var previous: (time: AudioTimeStamp, frames: UInt32)?
    private(set) var gapFrames: [Int64] = []
    private let frameCount = Atomic<Int64>(0)
    private let peak = Atomic<UInt32>(0)
    private let failureCode = Atomic<UInt8>(0)

    init(
        url: URL, format: AudioStreamBasicDescription,
        microphoneFormat: AudioStreamBasicDescription? = nil, maxFrames: Int = 0,
    ) throws {
        self.url = url
        // Reserve once. Never grow the marker buffer on the realtime thread.
        gapFrames.reserveCapacity(1024)
        guard format.isCapturePCM else { throw AudioRecordingError.unsupportedFormat }
        var diskFormat = format
        diskFormat.mFormatFlags &= ~kAudioFormatFlagIsNonInterleaved
        diskFormat.mBytesPerFrame = 4 * format.mChannelsPerFrame
        diskFormat.mBytesPerPacket = diskFormat.mBytesPerFrame
        if let microphoneFormat {
            mixer = try AudioMixer(system: format, microphone: microphoneFormat, maxFrames: maxFrames)
            self.format = diskFormat
        } else {
            mixer = nil
            self.format = format
        }
        var client = self.format
        try check(ExtAudioFileCreateWithURL(
            url as CFURL, kAudioFileCAFType, &diskFormat, nil, 0, &file,
        ))
        guard let file else { throw AudioRecordingError.writeFailed }
        guard chmod(url.path, 0o600) == 0 else { throw POSIXError.current }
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

    func fail(_ error: AudioRecordingError) {
        _ = failureCode.compareExchange(expected: 0, desired: error.rawValue, ordering: .relaxed)
    }

    func resetClock() {
        previous = nil
    }

    func append(_ input: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        guard failureCode.load(ordering: .relaxed) == 0, let file else { return }
        if let mixer {
            guard var mixed = mixer.mix(input) else { return fail(.discontinuity) }
            write(&mixed, at: time, to: file)
        } else {
            write(input, at: time, to: file)
        }
    }

    private func write(_ input: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp, to file: ExtAudioFileRef) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = format.mChannelsPerFrame
        guard buffers.count == (planar ? Int(channels) : 1) else {
            return fail(.discontinuity)
        }

        let bytes = buffers[0].mDataByteSize
        if bytes == 0 {
            guard buffers.allSatisfy({ $0.mDataByteSize == 0 }) else { return fail(.discontinuity) }
            return
        }
        guard bytes.isMultiple(of: format.mBytesPerFrame) else { return fail(.discontinuity) }
        let frames = bytes / format.mBytesPerFrame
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
        let start = frameCount.wrappingAdd(Int64(frames), ordering: .relaxed).oldValue
        trackGap(at: start, time: time, frames: frames)
    }

    private func trackGap(at start: Int64, time: AudioTimeStamp, frames: UInt32) {
        guard time.mFlags.contains([.sampleTimeValid, .hostTimeValid]),
              time.mSampleTime.isFinite, time.mHostTime > 0
        else {
            resetClock()
            return
        }
        defer { previous = (time, frames) }
        guard let previous, time.mHostTime > previous.time.mHostTime,
              gapFrames.count < gapFrames.capacity
        else { return }

        // A speaker waking can reset sample time without losing any audio. Require the
        // host timestamps of the input buffers to corroborate at least 50 ms of missing audio.
        let rate = format.mSampleRate
        let minimumGap = 0.05 * rate
        let sampleGap = time.mSampleTime - previous.time.mSampleTime - Double(previous.frames)
        guard sampleGap >= minimumGap else { return }
        let elapsed = Double(time.mHostTime - previous.time.mHostTime) / hostTicksPerSecond
        let hostGap = (elapsed * rate).rounded() - Double(previous.frames)
        guard hostGap >= minimumGap, abs(hostGap - sampleGap) <= 0.005 * rate else { return }
        gapFrames.append(start)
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
