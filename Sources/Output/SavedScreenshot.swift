import Darwin
import Foundation

/// Hold both handles while the preview is open so a reused path or inode cannot stand in for the screenshot.
struct SavedScreenshot: Sendable {
    let url: URL
    private let directory: FileHandle
    private let file: FileHandle

    init(url: URL, directory: FileHandle, file: FileHandle) throws {
        self.url = url
        self.directory = directory
        self.file = file
        do {
            guard try isCurrent() else { throw CocoaError(.fileNoSuchFile) }
        } catch {
            // Publication used the pinned directory, but its path may have changed during the write.
            try discard()
            throw error
        }
    }

    func isCurrent() throws -> Bool {
        try matches(directory: AT_FDCWD, name: url.path)
    }

    func discard() throws {
        let parent = directory.fileDescriptor
        let name = url.lastPathComponent
        guard try matches(directory: parent, name: name) else { return }

        try withPrivateStagingDirectory(in: directory) { staging in
            // Rename over a regular placeholder so a racing directory cannot be moved, even if empty.
            let placeholder = try makeStagingFile(in: staging)
            try placeholder.close()
            guard renameat(parent, name, staging, "image") == 0 else {
                let error = POSIXError.current
                unlinkat(staging, "image", 0)
                throw error
            }

            // The public name could have changed between the check and the rename. Only unlink in private.
            do {
                guard try matches(directory: staging, name: "image") else { throw CocoaError(.fileWriteUnknown) }
                guard unlinkat(staging, "image", 0) == 0 else { throw POSIXError.current }
            } catch {
                guard renameatx_np(staging, "image", parent, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
                throw error
            }
        }
    }

    private func matches(directory: Int32, name: String) throws -> Bool {
        var original = stat()
        var current = stat()
        guard fstat(file.fileDescriptor, &original) == 0 else { throw POSIXError.current }
        guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT {
                return false
            }
            throw POSIXError.current
        }
        return original.st_dev == current.st_dev && original.st_ino == current.st_ino
    }
}

func makeStagingFile(in directory: Int32) throws -> FileHandle {
    let descriptor = openat(directory, "image", O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw POSIXError.current }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

func withPrivateStagingDirectory<T>(in directory: FileHandle, _ operation: (Int32) throws -> T) throws -> T {
    let parent = directory.fileDescriptor
    let name = ".oneshot-\(UUID().uuidString)"
    guard mkdirat(parent, name, 0o700) == 0 else { throw POSIXError.current }
    defer { unlinkat(parent, name, AT_REMOVEDIR) }

    let staging = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard staging >= 0 else { throw POSIXError.current }
    defer { close(staging) }
    var info = stat()
    guard fstat(staging, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
        throw CocoaError(.fileWriteNoPermission)
    }
    return try operation(staging)
}
