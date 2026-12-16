import AVFoundation
import Darwin

/// Keep Core Audio on the private staging descriptor, even if the destination folder moves.
enum WaveWriter {
    static func write(
        to file: FileHandle,
        format: AVAudioFormat,
        _ writeSamples: (AudioFileID) throws -> Void,
    ) throws {
        var output: AudioFileID?
        // Core Audio writes a standard RIFF/WAVE until the data requires RF64.
        let status = AudioFileInitializeWithCallbacks(
            Unmanaged.passUnretained(file).toOpaque(),
            read,
            write,
            { lseek(WaveWriter.descriptor($0), 0, SEEK_END) },
            { ftruncate(WaveWriter.descriptor($0), $1) == 0 ? noErr : errno },
            kAudioFileRF64Type,
            format.streamDescription,
            [],
            &output,
        )
        guard status == noErr, let output else { throw CocoaError(.fileWriteUnknown) }
        do {
            try writeSamples(output)
        } catch {
            AudioFileClose(output)
            throw error
        }
        guard AudioFileClose(output) == noErr else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func descriptor(_ context: UnsafeMutableRawPointer) -> Int32 {
        Unmanaged<FileHandle>.fromOpaque(context).takeUnretainedValue().fileDescriptor
    }

    private static let read: AudioFile_ReadProc = { context, offset, count, bytes, actual in
        let result = pread(descriptor(context), bytes, Int(count), offset)
        guard result >= 0 else { return errno }
        actual.pointee = UInt32(result)
        return noErr
    }

    private static let write: AudioFile_WriteProc = { context, offset, count, bytes, actual in
        let result = pwrite(descriptor(context), bytes, Int(count), offset)
        guard result >= 0 else { return errno }
        actual.pointee = UInt32(result)
        return result == count ? noErr : kAudioFileUnspecifiedError
    }
}
