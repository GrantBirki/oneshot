import AppKit
import UniformTypeIdentifiers

@MainActor
extension AudioClip {
    func makeDragItem(
        _ selection: Range<Int64>,
        filename: String,
        frame: NSRect,
        completion: @escaping @MainActor (Error?) -> Void,
    ) -> NSDraggingItem {
        let payload = AudioDragPayload(clip: self, selection: selection, filename: filename, completion: completion)
        let provider = NSFilePromiseProvider(fileType: UTType.wav.identifier, delegate: payload)
        // The delegate is weak. Keep its snapshot of the selection and recording alive until delivery.
        provider.userInfo = payload
        let item = NSDraggingItem(pasteboardWriter: provider)
        item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(for: .wav))
        return item
    }
}

private final class AudioDragPayload: NSObject, NSFilePromiseProviderDelegate {
    private let clip: AudioClip
    private let selection: Range<Int64>
    private let filename: String
    private let completion: @MainActor (Error?) -> Void
    private let queue = OperationQueue()

    init(
        clip: AudioClip,
        selection: Range<Int64>,
        filename: String,
        completion: @escaping @MainActor (Error?) -> Void,
    ) {
        self.clip = clip
        self.selection = selection
        self.filename = filename
        self.completion = completion
        queue.maxConcurrentOperationCount = 1
    }

    func filePromiseProvider(_: NSFilePromiseProvider, fileNameForType _: String) -> String {
        filename
    }

    func filePromiseProvider(
        _: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void,
    ) {
        let error: Error?
        do {
            try clip.write(selection, to: url)
            error = nil
        } catch let failure {
            error = failure
        }
        completionHandler(error)
        Task { @MainActor [completion] in completion(error) }
    }

    nonisolated func operationQueue(for _: NSFilePromiseProvider) -> OperationQueue {
        queue
    }
}
