import Darwin
import Foundation

/// Keep the inode alive and remember its content metadata before another writer can change it.
struct PinnedFile: Sendable {
    private let handle: FileHandle
    private let original: stat

    init(_ handle: FileHandle) throws {
        self.handle = handle
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw POSIXError.current }
        original = info
    }

    func matches(directory: Int32, name: String) throws -> Bool {
        defer { withExtendedLifetime(handle) {} }
        var current = stat()
        guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT {
                return false
            }
            throw POSIXError.current
        }
        // Renames can change ctime, including when moving a screenshot into staging for deletion.
        return original.st_dev == current.st_dev && original.st_ino == current.st_ino
            && original.st_size == current.st_size
            && original.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec
            && original.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec
    }
}

/// Hold both handles while the preview is open so a reused path or inode cannot stand in for the screenshot.
struct SavedScreenshot: Sendable {
    let url: URL
    private let directory: FileHandle
    private let file: PinnedFile

    init(url: URL, directory: FileHandle, file: PinnedFile) throws {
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
        try file.matches(directory: AT_FDCWD, name: url.path)
    }

    func discard() throws {
        let parent = directory.fileDescriptor
        let name = url.lastPathComponent
        guard try file.matches(directory: parent, name: name) else { return }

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
                guard try file.matches(directory: staging, name: "image") else { throw CocoaError(.fileWriteUnknown) }
                guard unlinkat(staging, "image", 0) == 0 else { throw POSIXError.current }
            } catch {
                guard renameatx_np(staging, "image", parent, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
                throw error
            }
        }
    }
}

func makeStagingFile(in directory: Int32) throws -> FileHandle {
    let descriptor = openat(directory, "image", O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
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
