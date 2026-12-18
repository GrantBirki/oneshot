import Darwin
import Foundation

/// Hold the directory lock from before Core Audio creates the file until cleanup finishes.
final class AudioRecordingFile: Sendable {
    private static let prefix = (Bundle.main.bundleIdentifier ?? "OneShot") + ".audio-"
    private static let name = "recording.caf"
    private let directory: FileHandle
    let url: URL

    init(in root: URL = FileManager.default.temporaryDirectory) throws {
        let folder = root.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        guard mkdir(folder.path, 0o700) == 0 else { throw POSIXError.current }
        guard let handle = Self.lock(folder) else {
            rmdir(folder.path)
            throw CocoaError(.fileWriteNoPermission)
        }
        directory = handle
        url = folder.appendingPathComponent(Self.name)
    }

    static func sessionFolders(in root: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && UUID(uuidString: String($0.dropFirst(prefix.count))) != nil }
            .map { root.appendingPathComponent($0, isDirectory: true) }
    }

    init?(recovering folder: URL) {
        guard let handle = Self.lock(folder) else { return nil }
        var info = stat()
        guard fstatat(handle.fileDescriptor, Self.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1
        else { return nil }
        directory = handle
        url = folder.appendingPathComponent(Self.name)
    }

    private static func lock(_ folder: URL) -> FileHandle? {
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0
        else { return nil }
        return handle
    }

    func remove() throws {
        if unlinkat(directory.fileDescriptor, Self.name, 0) != 0, errno != ENOENT {
            throw POSIXError.current
        }
        // The recording is gone. Leave any unrelated files in the folder alone.
        rmdir(url.deletingLastPathComponent().path)
    }

    deinit {
        try? remove()
    }
}
