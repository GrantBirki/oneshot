import Darwin
import Foundation

struct SaveDirectory: Sendable {
    let url: URL
    private let identifier: String?

    init(url: URL, identifier: String? = nil) {
        self.url = url
        self.identifier = identifier
    }

    var verifiedURL: URL? {
        guard let identifier else { return url }
        return (try? Self.identifier(for: url)) == identifier ? url : nil
    }

    static func identifier(for url: URL) throws -> String {
        try identifier(of: openDirectory(url))
    }

    func openForWriting() throws -> FileHandle {
        if identifier == nil {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let directory = try Self.openDirectory(url)
        if let identifier, try Self.identifier(of: directory) != identifier {
            throw CocoaError(.fileNoSuchFile)
        }
        return directory
    }

    private static func openDirectory(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError.current }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func identifier(of directory: FileHandle) throws -> String {
        var info = stat()
        guard fstat(directory.fileDescriptor, &info) == 0 else { throw POSIXError.current }
        let birth = info.st_birthtimespec
        return "\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)"
    }
}

extension POSIXError {
    static var current: POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
