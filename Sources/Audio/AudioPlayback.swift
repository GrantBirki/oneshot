import AVFAudio

@MainActor
protocol AudioPlaying: AnyObject {
    var currentFrame: Int64? { get }
    func stop()
}

/// Only playback is connected to an output device. The engine never processes the exported samples.
@MainActor
final class AudioPlayback: AudioPlaying {
    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private var timer: Timer?
    private let startFrame: Int64
    private let endFrame: Int64

    init(
        clip: AudioClip,
        range: Range<Int64>,
        engine: AVAudioEngine = AVAudioEngine(),
        update: @escaping @MainActor (Int64) -> Void,
    ) throws {
        self.engine = engine
        let source = try AVAudioFile(forReading: clip.url)
        startFrame = range.lowerBound
        endFrame = range.upperBound
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: source.processingFormat)
        try engine.start()

        var position = startFrame
        while position < endFrame {
            let count = min(endFrame - position, Int64(AVAudioFrameCount.max))
            position += count
            let isLast = position == endFrame
            player.scheduleSegment(
                source,
                startingFrame: position - count,
                frameCount: AVAudioFrameCount(count),
                at: nil,
                completionCallbackType: .dataPlayedBack,
            ) { @Sendable [weak self] _ in
                guard isLast else { return }
                Task { @MainActor in
                    guard let self, self.timer != nil else { return }
                    update(self.endFrame)
                }
            }
        }

        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.engine.isRunning {
                    update(self.endFrame)
                } else if let frame = self.currentFrame {
                    update(frame)
                }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        player.play()
    }

    var currentFrame: Int64? {
        guard let render = player.lastRenderTime, let time = player.playerTime(forNodeTime: render) else {
            return nil
        }
        return min(startFrame + max(time.sampleTime, 0), endFrame - 1)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player.stop()
        engine.stop()
    }
}
