import Foundation

enum AudioPanelAction: Hashable {
    case record, pause, resume, stop, play, pausePlayback, save, discard, close, retry, saveAs
    case source(AudioSource, microphoneUID: String?)
    case scrub(Int64)
    case seek(Int64)
    case cancelScrub
    case trim(Range<Int64>)
}

struct AudioPanelState {
    enum Phase: Equatable {
        case ready, starting, recording, paused, review, playing, scrubbing(resumePlayback: Bool), busy
        case interrupted, readFailed, cleanupFailed
    }

    var phase: Phase = .ready
    var source: AudioSource = .system
    var microphoneUID: String?
    var peaks: [Float] = []
    var elapsed: TimeInterval = 0
    var sampleRate: Double = 0
    var totalFrames: Int64 = 0
    var selection: Range<Int64> = 0 ..< 0
    var gapWindows: [Range<Int64>] = []
    var playhead: Int64 = 0
    var message: String?
    var saveFailed = false
    var playbackFailed = false

    var displayedMessage: String? {
        if playbackFailed {
            return "Couldn't play this clip. Check your sound output and try again."
        }
        if let message {
            return message
        }
        guard !selectedGapFrames.isEmpty else { return nil }
        return "Some audio may be missing in this selection."
    }

    /// The midpoint is the join between the two audible windows.
    var selectedGapFrames: some Collection<Int64> {
        let windows = isReviewing && !playbackFailed && message == nil ? gapWindows : []
        return windows.lazy.filter { [selection] in
            selection.lowerBound <= $0.lowerBound && $0.upperBound <= selection.upperBound
        }.map { $0.lowerBound + ($0.upperBound - $0.lowerBound) / 2 }
    }

    var isBusy: Bool {
        phase == .starting || phase == .busy
    }

    var isReviewing: Bool {
        switch phase {
        case .review, .playing, .scrubbing: true
        default: false
        }
    }

    /// Keep the playback control stable while the pointer is down.
    var playbackAction: AudioPanelAction {
        phase == .playing || phase == .scrubbing(resumePlayback: true) ? .pausePlayback : .play
    }

    var spaceAction: AudioPanelAction? {
        switch phase {
        case .recording: .pause
        case .paused: .resume
        case .playing, .review: playbackAction
        default: nil
        }
    }

    var timeLabel: String {
        guard isReviewing, sampleRate > 0 else { return Self.time(elapsed) }
        let position = Double(max(playhead - selection.lowerBound, 0)) / sampleRate
        let duration = Double(selection.count) / sampleRate
        if duration < 0.01 {
            return selection.count == 1 ? "1 frame" : "\(selection.count) frames"
        }
        if duration < 10 {
            return String(format: "%.2f / %.2f", position, duration)
        }
        return Self.time(position) + " / " + Self.time(duration)
    }

    private static func time(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
