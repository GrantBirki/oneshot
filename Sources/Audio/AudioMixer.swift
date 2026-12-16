import Accelerate
import AudioToolbox

extension AudioStreamBasicDescription {
    var isCapturePCM: Bool {
        let planar = mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        return mFormatID == kAudioFormatLinearPCM && mFormatFlags & kAudioFormatFlagIsFloat != 0 &&
            mFormatFlags & kAudioFormatFlagIsBigEndian == 0 && mBitsPerChannel == 32 && mFramesPerPacket == 1 &&
            mChannelsPerFrame > 0 && mChannelsPerFrame <= UInt32.max / 4 && mSampleRate > 0 &&
            mBytesPerFrame == (planar ? 1 : mChannelsPerFrame) * 4
    }
}

/// Core Audio delivers the synchronized microphone stream first, then the output tap.
/// The I/O callback owns this scratch space. Its result is valid until the next mix.
final class AudioMixer {
    private let system: Stream
    private let microphone: Stream
    private let maxFrames: Int
    private let samples: UnsafeMutablePointer<Float>

    init(system: AudioStreamBasicDescription, microphone: AudioStreamBasicDescription, maxFrames: Int) throws {
        guard system.isCapturePCM, microphone.isCapturePCM, system.mSampleRate == microphone.mSampleRate,
              microphone.mChannelsPerFrame == 1 || microphone.mChannelsPerFrame == system.mChannelsPerFrame,
              maxFrames > 0, maxFrames <= Int(UInt32.max / 4 / system.mChannelsPerFrame)
        else { throw AudioRecordingError.unsupportedFormat }

        self.microphone = Stream(microphone, offset: 0)
        self.system = Stream(system, offset: self.microphone.count)
        self.maxFrames = maxFrames
        samples = .allocate(capacity: maxFrames * self.system.channels)
    }

    deinit {
        samples.deallocate()
    }

    func mix(_ input: UnsafePointer<AudioBufferList>) -> AudioBufferList? {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard buffers.count == microphone.count + system.count else { return nil }
        let frames = Int(buffers[0].mDataByteSize) / (4 * microphone.stride)
        guard frames <= maxFrames else { return nil }
        if frames == 0 {
            guard buffers.allSatisfy({ $0.mDataByteSize == 0 }) else { return nil }
            return AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer())
        }
        // Average the sources for headroom. Float samples outside ±1 stay unclipped.
        var gain: Float = 0.5
        for channel in 0 ..< system.channels {
            let micChannel = microphone.channels == 1 ? 0 : channel
            guard let output = system.samples(in: buffers, channel: channel, frames: frames),
                  let mic = microphone.samples(in: buffers, channel: micChannel, frames: frames)
            else { return nil }
            vDSP_vasm(
                output, system.stride, mic, microphone.stride, &gain,
                samples + channel, system.channels, vDSP_Length(frames),
            )
        }
        let buffer = AudioBuffer(
            mNumberChannels: UInt32(system.channels),
            mDataByteSize: UInt32(frames * system.channels * 4), mData: samples,
        )
        return AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
    }

    private struct Stream {
        let channels: Int
        let stride: Int
        let offset: Int
        var count: Int {
            channels / stride
        }

        init(_ format: AudioStreamBasicDescription, offset: Int) {
            channels = Int(format.mChannelsPerFrame)
            stride = Int(format.mBytesPerFrame) / 4
            self.offset = offset
        }

        func samples(
            in buffers: UnsafeMutableAudioBufferListPointer, channel: Int, frames: Int,
        ) -> UnsafePointer<Float>? {
            let buffer = buffers[offset + channel / stride]
            guard buffer.mNumberChannels == stride, buffer.mDataByteSize == frames * stride * 4,
                  let data = buffer.mData else { return nil }
            return UnsafePointer(data.assumingMemoryBound(to: Float.self) + channel % stride)
        }
    }
}
