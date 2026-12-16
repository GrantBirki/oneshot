import AVFoundation
import CoreAudio

enum AudioSource: String, CaseIterable, Sendable {
    case system
    case microphone
    case both

    var includesMicrophone: Bool {
        self != .system
    }

    var includesSystem: Bool {
        self != .microphone
    }

    var title: String {
        switch self {
        case .system: "System Audio"
        case .microphone: "Microphone"
        case .both: "System + Mic"
        }
    }

    var symbol: String {
        switch self {
        case .system: "speaker.wave.2"
        case .microphone: "mic"
        case .both: "waveform.and.mic"
        }
    }

    @MainActor
    static func microphoneDevice(uid: String?) throws -> AudioHardwareDevice {
        let system = AudioHardwareSystem.shared
        let device = if let uid {
            try system.device(forUID: uid)
        } else {
            try system.defaultInputDevice
        }
        guard let device, try device.isAlive else { throw AudioRecordingError.noInput }
        return device
    }

    @MainActor
    static func microphones() -> [(uid: String, name: String)] {
        let devices = (try? AudioHardwareSystem.shared.devices) ?? []
        return devices.compactMap { device in
            guard (try? device.isHidden) == false, (try? device.isAlive) == true,
                  let streams = try? device.streams, streams.contains(where: { (try? $0.direction) == .input }),
                  let uid = try? device.uid, let name = try? device.name
            else { return nil }
            return (uid, name)
        }
    }

    static func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}
