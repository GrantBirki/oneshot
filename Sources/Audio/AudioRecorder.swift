import AudioToolbox
import Foundation

enum AudioRecordingError: UInt8, LocalizedError {
    // Zero means the realtime writer hasn't reported an error.
    case noOutput = 1
    case unsupportedFormat
    case outputChanged
    case discontinuity
    case writeFailed
    case access

    var errorDescription: String? {
        switch self {
        case .noOutput: "Select a sound output in System Settings and try again."
        case .unsupportedFormat: "OneShot couldn't capture this output at its native audio format."
        case .outputChanged: "Recording stopped because the sound output or its format changed."
        case .discontinuity: "Recording stopped because macOS interrupted the audio stream."
        case .writeFailed: "OneShot couldn't write all the audio. Check the available disk space."
        case .access:
            "Check OneShot's access in System Settings → Privacy & Security → Screen & System Audio Recording."
        }
    }
}

@MainActor
final class AudioRecorder {
    var onInterruption: ((String) -> Void)?
    var onProgress: ((_ elapsed: TimeInterval, _ peak: Float) -> Void)?

    private lazy var system = AudioHardwareSystem.shared
    private var tap: AudioHardwareTap?
    private var device: AudioHardwareAggregateDevice?
    private var ioProc: AudioDeviceIOProcID?
    private var writer: AudioCaptureWriter?
    private var removeObservers: [() -> Void] = []
    private var timer: Timer?
    private var running = false

    isolated deinit {
        try? stop()
    }

    func start(at url: URL) throws {
        guard tap == nil else { return }
        do {
            guard let output = try system.defaultOutputDevice,
                  let stream = try output.streams.first(where: { try $0.direction == .output })
            else { throw AudioRecordingError.noOutput }
            let tap = try makeTap(output: output)
            self.tap = tap
            let device = try makeDevice(tap: tap)
            self.device = device
            let format = try Self.inputFormat(device: device, tap: tap, stream: stream)
            let writer = try AudioCaptureWriter(url: url, format: format)
            self.writer = writer
            try observe(system, selector: kAudioHardwarePropertyDefaultOutputDevice, writer: writer)
            try observe(output, selector: kAudioDevicePropertyNominalSampleRate, writer: writer)
            try observe(stream, selector: kAudioStreamPropertyVirtualFormat, writer: writer)
            try observe(tap, selector: kAudioTapPropertyFormat, writer: writer)
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, device.id, nil, Self.callback(for: writer)))
            guard try system.defaultOutputDevice?.id == output.id else { throw AudioRecordingError.outputChanged }
            try resume()
            startProgressTimer()
        } catch {
            try? stop()
            if let error = error as? AudioHardwareError, error.error == kAudioDevicePermissionsError {
                throw AudioRecordingError.access
            }
            throw error
        }
    }

    func pause() throws {
        guard running, let device, let ioProc else { return }
        try device.stop(IOProcID: ioProc)
        running = false
        writer?.resetClock()
    }

    func resume() throws {
        guard !running, let device, let ioProc else { return }
        try device.start(IOProcID: ioProc)
        running = true
    }

    func stop() throws {
        timer?.invalidate()
        timer = nil
        removeObservers.forEach { $0() }
        removeObservers.removeAll()
        if let device, let ioProc {
            if running {
                AudioDeviceStop(device.id, ioProc)
            }
            AudioDeviceDestroyIOProcID(device.id, ioProc)
        }
        running = false
        ioProc = nil
        if let device {
            try? system.destroyAggregateDevice(device)
        }
        device = nil
        if let tap {
            try? system.destroyProcessTap(tap)
        }
        tap = nil
        defer { writer = nil }
        try writer?.finish()
    }

    private func makeTap(output: AudioHardwareDevice) throws -> AudioHardwareTap {
        let process = try? system.process(for: getpid())
        let description = try CATapDescription(
            excludingProcesses: process.map { [$0.id] } ?? [],
            deviceUID: output.uid,
            stream: 0,
        )
        // OneShot may not have a Core Audio process yet if it hasn't played a shutter sound.
        if let identifier = Bundle.main.bundleIdentifier {
            description.bundleIDs = [identifier]
        }
        description.name = "OneShot"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard let tap = try system.makeProcessTap(description: description) else {
            throw AudioRecordingError.access
        }
        return tap
    }

    private func makeDevice(tap: AudioHardwareTap) throws -> AudioHardwareAggregateDevice {
        // Only the tap is an input. Adding the hardware itself could include a headset's microphone.
        let properties: [String: Any] = try [
            kAudioAggregateDeviceNameKey: "OneShot",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap.uid]],
        ]
        guard let device = try system.makeAggregateDevice(description: properties) else {
            throw AudioRecordingError.noOutput
        }
        return device
    }

    private static func inputFormat(
        device: AudioHardwareAggregateDevice, tap: AudioHardwareTap, stream: AudioHardwareStream,
    ) throws -> AudioStreamBasicDescription {
        let output = try stream.virtualFormat
        let tapped = try tap.format
        guard let input = try device.streams.first(where: { try $0.direction == .input })?.virtualFormat,
              input.mSampleRate == tapped.mSampleRate, input.mSampleRate == output.mSampleRate,
              input.mChannelsPerFrame == tapped.mChannelsPerFrame, input.mChannelsPerFrame == output.mChannelsPerFrame
        else { throw AudioRecordingError.unsupportedFormat }
        return input
    }

    private func observe(
        _ object: AudioHardwareObject, selector: AudioObjectPropertySelector, writer: AudioCaptureWriter,
    ) throws {
        let listener: AudioObjectPropertyListenerBlock = { _, _ in writer.outputChanged() }
        var address = PropertyAddress(selector)
        try Self.check(AudioObjectAddPropertyListenerBlock(object.id, &address, .main, listener))
        removeObservers.append {
            AudioObjectRemovePropertyListenerBlock(object.id, &address, .main, listener)
        }
    }

    /// Construct the block outside MainActor. Core Audio calls it directly on its I/O thread.
    private nonisolated static func callback(for writer: AudioCaptureWriter) -> AudioDeviceIOBlock {
        { _, input, timestamp, _, _ in
            writer.append(input, at: timestamp.pointee)
        }
    }

    private func startProgressTimer() {
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let writer = self.writer else { return }
                if let failure = writer.failure {
                    self.timer?.invalidate()
                    self.onInterruption?(failure.localizedDescription)
                } else if self.running {
                    self.onProgress?(writer.elapsed, writer.takePeak())
                }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func check(_ status: OSStatus) throws {
        if status != noErr {
            throw AudioHardwareError(status)
        }
    }
}
