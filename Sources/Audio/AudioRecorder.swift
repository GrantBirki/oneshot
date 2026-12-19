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
    case noInput
    case inputChanged
    case microphoneAccess

    var errorDescription: String? {
        switch self {
        case .noOutput: "Select a sound output in System Settings and try again."
        case .noInput: "Choose an available microphone and try again."
        case .unsupportedFormat: "OneShot couldn't record the selected audio sources at their native format."
        case .outputChanged: "Recording stopped because the sound output or its format changed."
        case .inputChanged: "Recording stopped because the microphone or its format changed."
        case .discontinuity: "Recording stopped because macOS delivered an invalid audio buffer."
        case .writeFailed: "OneShot couldn't write all the audio. Check the available disk space."
        case .access:
            "Check OneShot's access in System Settings → Privacy & Security → Screen & System Audio Recording."
        case .microphoneAccess:
            "Allow OneShot in System Settings → Privacy & Security → Microphone."
        }
    }
}

/// HAL may announce a format again when a device starts. Ignore metadata that doesn't affect PCM.
struct AudioStreamLayout: Equatable, Sendable {
    private let rate: Double
    private let channels: UInt32
    private let format: AudioFormatID
    private let flags: AudioFormatFlags
    private let bits: UInt32
    private let frameBytes: UInt32

    init(_ description: AudioStreamBasicDescription) {
        rate = description.mSampleRate
        channels = description.mChannelsPerFrame
        format = description.mFormatID
        flags = description.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian |
            kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsNonInterleaved)
        bits = description.mBitsPerChannel
        frameBytes = description.mBytesPerFrame
    }
}

@MainActor
protocol AudioRecording: AnyObject {
    var gapFrames: [Int64] { get }
    var onInterruption: ((String) -> Void)? { get set }
    var onProgress: ((TimeInterval, Float) -> Void)? { get set }
    func start(at url: URL, source: AudioSource, microphoneUID: String?) throws
    func pause() throws
    func resume() throws
    func stop() throws
}

@MainActor
final class AudioRecorder: AudioRecording {
    var onInterruption: ((String) -> Void)?
    var onProgress: ((_ elapsed: TimeInterval, _ peak: Float) -> Void)?

    private lazy var system = AudioHardwareSystem.shared
    private var tap: AudioHardwareTap?
    private var microphone: AudioHardwareDevice?
    private var aggregate: AudioHardwareAggregateDevice?
    private var device: AudioHardwareDevice? {
        aggregate ?? microphone
    }

    private var ioProc: AudioDeviceIOProcID?
    private var writer: AudioCaptureWriter?
    private var removeObservers: [() -> Void] = []
    private var timer: Timer?
    private var running = false
    private(set) var gapFrames: [Int64] = []

    isolated deinit {
        try? stop()
    }

    func start(at url: URL, source: AudioSource, microphoneUID: String?) throws {
        guard device == nil else { return }
        gapFrames = []
        do {
            if source.includesMicrophone {
                microphone = try AudioSource.microphoneDevice(uid: microphoneUID)
            }
            var output: AudioHardwareDevice?
            if source.includesSystem {
                output = try system.defaultOutputDevice
                guard let output else { throw AudioRecordingError.noOutput }
                let tap = try makeTap(output: output)
                self.tap = tap
                let aggregate = try makeDevice(tap: tap)
                self.aggregate = aggregate
                if source.includesMicrophone, try aggregate.clockSource?.id != tap.id {
                    try aggregate.setClockSource(tap)
                }
            }
            guard let device else { throw AudioRecordingError.noInput }
            let writer = try prepareWriter(at: url, device: device, output: output, followInput: microphoneUID == nil)
            self.writer = writer
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, device.id, nil, Self.callback(for: writer)))
            try resume()
            startProgressTimer()
        } catch {
            try? stop()
            if let error = error as? AudioHardwareError, error.error == kAudioDevicePermissionsError {
                throw source.includesSystem ? AudioRecordingError.access : AudioRecordingError.microphoneAccess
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
        if let aggregate {
            try? system.destroyAggregateDevice(aggregate)
        }
        aggregate = nil
        microphone = nil
        if let tap {
            try? system.destroyProcessTap(tap)
        }
        tap = nil
        defer { writer = nil }
        try writer?.finish()
        gapFrames = writer?.gapFrames ?? []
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
        let properties = try Self.deviceProperties(tapUID: tap.uid, microphoneUID: microphone?.uid)
        guard let device = try system.makeAggregateDevice(description: properties) else {
            throw AudioRecordingError.noOutput
        }
        return device
    }

    static func deviceProperties(tapUID: String, microphoneUID: String?) -> [String: Any] {
        var properties: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OneShot",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        // The tap supplies the clock. Only the explicitly selected microphone follows it.
        if let microphoneUID {
            properties[kAudioAggregateDeviceMainSubDeviceKey] = tapUID
            properties[kAudioAggregateDeviceSubDeviceListKey] = [[
                kAudioSubDeviceUIDKey: microphoneUID,
                kAudioSubDeviceDriftCompensationKey: true,
                kAudioSubDeviceDriftCompensationQualityKey: kAudioAggregateDriftCompensationMaxQuality,
            ]]
        }
        return properties
    }

    private func prepareWriter(
        at url: URL, device: AudioHardwareDevice, output: AudioHardwareDevice?, followInput: Bool,
    ) throws -> AudioCaptureWriter {
        let streams = try device.streams.filter { try $0.direction == .input }
        let inputs = try streams.map { try $0.virtualFormat }
        let outputStream = try output?.streams.first { try $0.direction == .output }
        let micStreams = try microphone?.streams.filter { try $0.direction == .input }
        if let micStreams, micStreams.count != 1 {
            throw micStreams.isEmpty ? AudioRecordingError.noInput : AudioRecordingError.unsupportedFormat
        }
        let micStream = micStreams?.first
        let tapped = try tap?.format
        let format = try Self.inputFormat(
            inputs: inputs, output: outputStream?.virtualFormat, tapped: tapped, microphone: micStream?.virtualFormat,
        )
        let writer: AudioCaptureWriter
        if inputs.count == 2 {
            let maximum = try device.bufferFrameSizeRange.mMaximum
            guard let frames = Int(exactly: maximum) else { throw AudioRecordingError.unsupportedFormat }
            let capacity = max(frames, (try? device.largestVariableBufferFrameSize) ?? 0)
            writer = try AudioCaptureWriter(url: url, format: format, microphoneFormat: inputs[0], maxFrames: capacity)
        } else {
            writer = try AudioCaptureWriter(url: url, format: format)
        }

        if let aggregate {
            try observe(aggregate, kAudioDevicePropertyNominalSampleRate, writer, .outputChanged) {
                try aggregate.nominalSampleRate == format.mSampleRate
            }
            for (stream, input) in zip(streams, inputs) {
                let failure: AudioRecordingError = stream.id == streams.last?.id ? .outputChanged : .inputChanged
                try observe(stream, kAudioStreamPropertyVirtualFormat, writer, failure) {
                    try AudioStreamLayout(stream.virtualFormat) == AudioStreamLayout(input)
                }
            }
        }
        if let output, let outputStream, let tap, let tapped {
            try observe(system, kAudioHardwarePropertyDefaultOutputDevice, writer, .outputChanged) { [system] in
                try system.defaultOutputDevice?.id == output.id
            }
            try observe(tap, kAudioTapPropertyFormat, writer, .outputChanged) {
                try AudioStreamLayout(tap.format) == AudioStreamLayout(tapped)
            }
            try observeDevice(output, stream: outputStream, writer: writer, failure: .outputChanged)
        }
        try observeMicrophone(micStream, writer: writer, followInput: followInput)
        return writer
    }

    /// An aggregate places hardware input streams before its taps. Never infer a missing source from silence.
    static func inputFormat(
        inputs: [AudioStreamBasicDescription], output: AudioStreamBasicDescription?,
        tapped: AudioStreamBasicDescription?, microphone: AudioStreamBasicDescription?,
    ) throws -> AudioStreamBasicDescription {
        let count = (tapped == nil ? 0 : 1) + (microphone == nil ? 0 : 1)
        guard let input = inputs.last, inputs.count == count else { throw AudioRecordingError.unsupportedFormat }
        if let tapped {
            guard let output, tapped.mSampleRate == output.mSampleRate,
                  input.mSampleRate == tapped.mSampleRate, tapped.mChannelsPerFrame == output.mChannelsPerFrame,
                  input.mChannelsPerFrame == tapped.mChannelsPerFrame
            else { throw AudioRecordingError.unsupportedFormat }
        }
        if let microphone {
            guard inputs[0].mChannelsPerFrame == microphone.mChannelsPerFrame,
                  inputs[0].mSampleRate == input.mSampleRate,
                  tapped != nil || input.mSampleRate == microphone.mSampleRate
            else { throw AudioRecordingError.unsupportedFormat }
        }
        return input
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

private extension AudioRecorder {
    func observeMicrophone(
        _ stream: AudioHardwareStream?, writer: AudioCaptureWriter, followInput: Bool,
    ) throws {
        guard let microphone, let stream else { return }
        if followInput {
            try observe(system, kAudioHardwarePropertyDefaultInputDevice, writer, .inputChanged) { [system] in
                try system.defaultInputDevice?.id == microphone.id
            }
        }
        try observeDevice(microphone, stream: stream, writer: writer, failure: .inputChanged)
    }

    func observeDevice(
        _ device: AudioHardwareDevice, stream: AudioHardwareStream, writer: AudioCaptureWriter,
        failure: AudioRecordingError,
    ) throws {
        let layout = try AudioStreamLayout(stream.virtualFormat)
        let rate = try device.nominalSampleRate
        try observe(device, kAudioDevicePropertyDeviceIsAlive, writer, failure) { try device.isAlive }
        try observe(device, kAudioDevicePropertyNominalSampleRate, writer, failure) {
            try device.nominalSampleRate == rate
        }
        try observe(stream, kAudioStreamPropertyVirtualFormat, writer, failure) {
            try AudioStreamLayout(stream.virtualFormat) == layout
        }
    }

    func observe(
        _ object: AudioHardwareObject, _ selector: AudioObjectPropertySelector,
        _ writer: AudioCaptureWriter, _ failure: AudioRecordingError,
        unchanged: @escaping @Sendable () throws -> Bool,
    ) throws {
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            if (try? unchanged()) != true {
                writer.fail(failure)
            }
        }
        var address = PropertyAddress(selector)
        try Self.check(AudioObjectAddPropertyListenerBlock(object.id, &address, .main, listener))
        removeObservers.append {
            AudioObjectRemovePropertyListenerBlock(object.id, &address, .main, listener)
        }
        guard try unchanged() else { throw failure }
    }
}
