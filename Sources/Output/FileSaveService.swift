import AppKit
import Darwin

enum FileSaveService {
    enum CollisionPolicy {
        case uniqueName, replace, fail
    }

    static func save(image: NSImage, to directory: URL, filename: String) throws -> URL {
        let pngData = try PNGDataEncoder.encode(image: image)
        return try save(pngData: pngData, to: directory, filename: filename)
    }

    static func save(pngData: Data, to directory: URL, filename: String) throws -> URL {
        try save(pngData: pngData, to: SaveDirectory(url: directory), filename: filename).url
    }

    static func save(pngData: Data, to directory: SaveDirectory, filename: String) throws -> SavedScreenshot {
        try publish(to: directory, filename: filename) { try $0.write(contentsOf: pngData) }
    }

    static func save(pngData: Data, toFile fileURL: URL, replaceExisting: Bool) throws -> URL {
        try publish(
            to: SaveDirectory(url: fileURL.deletingLastPathComponent()),
            filename: fileURL.lastPathComponent,
            collision: replaceExisting ? .replace : .fail,
        ) { try $0.write(contentsOf: pngData) }.url
    }

    static func publish(
        to directory: SaveDirectory,
        filename: String,
        collision: CollisionPolicy = .uniqueName,
        write: (FileHandle) throws -> Void,
    ) throws -> SavedScreenshot {
        guard !filename.utf8.contains(0x2F), !filename.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let parent = try directory.openForWriting()
        let original = collision == .replace ? try fileToReplace(filename, in: parent) : nil
        return try withPrivateStagingDirectory(in: parent) { staging in
            let file = try makeStagingFile(in: staging)
            defer { unlinkat(staging, "image", 0) }
            try write(file)
            if collision != .uniqueName {
                try verify(parent, at: directory.url.path)
                if let original {
                    try verify(original, at: filename, in: parent)
                }
            }
            let flags = original == nil ? UInt32(RENAME_EXCL) : 0
            let name = try uniqueName(for: filename) { candidate in
                if renameatx_np(staging, "image", parent.fileDescriptor, candidate, flags) == 0 {
                    return true
                }
                guard collision == .uniqueName, errno == EEXIST else { throw POSIXError.current }
                return false
            }
            let url = directory.url.appendingPathComponent(name)
            return try SavedScreenshot(url: url, directory: parent, file: file)
        }
    }

    private static func fileToReplace(_ name: String, in parent: FileHandle) throws -> FileHandle? {
        // Pin the chosen file so a replacement cannot reuse its inode during a long export.
        let descriptor = openat(parent.fileDescriptor, name, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT {
                return nil
            }
            throw POSIXError.current
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func verify(_ handle: FileHandle, at path: String, in parent: FileHandle? = nil) throws {
        var original = stat()
        var current = stat()
        let flags = parent == nil ? 0 : AT_SYMLINK_NOFOLLOW
        guard fstat(handle.fileDescriptor, &original) == 0,
              fstatat(parent?.fileDescriptor ?? AT_FDCWD, path, &current, flags) == 0
        else { throw POSIXError.current }
        guard original.st_dev == current.st_dev, original.st_ino == current.st_ino else {
            throw CocoaError(.fileWriteFileExists)
        }
    }

    private static func uniqueName(for filename: String, publish: (String) throws -> Bool) throws -> String {
        if try publish(filename) {
            return filename
        }

        let nsFilename = filename as NSString
        for index in 2 ... 100 {
            let suffix = index == 100 ? "-\(UUID().uuidString.prefix(8))" : "-\(index)"
            let name = filenameWithSuffix(
                basename: nsFilename.deletingPathExtension,
                pathExtension: nsFilename.pathExtension,
                suffix: suffix,
            )
            if try publish(name) {
                return name
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func filenameWithSuffix(
        basename: String,
        pathExtension: String,
        suffix: String,
    ) -> String {
        let extensionSuffix = pathExtension.isEmpty ? suffix : "\(suffix).\(pathExtension)"
        let availableBytes = max(FilenameFormatter.maximumComponentBytes - extensionSuffix.utf8.count, 1)
        let fittedBasename = FilenameFormatter.truncateToUTF8Boundary(basename, maximumBytes: availableBytes)
        guard !pathExtension.isEmpty else {
            return "\(fittedBasename)\(suffix)"
        }
        return "\(fittedBasename)\(suffix).\(pathExtension)"
    }
}
