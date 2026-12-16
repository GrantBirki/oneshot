import Foundation

/// The panel and any outstanding file promises share ownership of one private take.
final class AudioRecordingFile: Sendable {
    let url: URL

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneShot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700],
        )
        url = directory.appendingPathComponent("recording.caf")
    }

    deinit {
        unlink(url.path)
        rmdir(url.deletingLastPathComponent().path)
    }
}
