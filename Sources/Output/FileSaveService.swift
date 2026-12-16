import AppKit
import Darwin

enum FileSaveService {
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

    static func publish(
        to directory: SaveDirectory,
        filename: String,
        replaceExisting: Bool = false,
        write: (FileHandle) throws -> Void,
    ) throws -> SavedScreenshot {
        let parent = try directory.openForWriting()
        return try withPrivateStagingDirectory(in: parent) { staging in
            let file = try makeStagingFile(in: staging)
            defer { unlinkat(staging, "image", 0) }
            try write(file)
            let flags = replaceExisting ? 0 : UInt32(RENAME_EXCL)
            let name = try uniqueName(for: filename) { candidate in
                if renameatx_np(staging, "image", parent.fileDescriptor, candidate, flags) == 0 {
                    return true
                }
                guard !replaceExisting, errno == EEXIST else { throw POSIXError.current }
                return false
            }
            let url = directory.url.appendingPathComponent(name)
            return try SavedScreenshot(url: url, directory: parent, file: file)
        }
    }

    static func save(pngData: Data, toFile fileURL: URL) throws -> URL {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try pngData.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private static func uniqueName(for filename: String, publish: (String) throws -> Bool) throws -> String {
        guard !filename.utf8.contains(0x2F), !filename.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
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
