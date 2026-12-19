import AppKit
@testable import OneShot
import XCTest

final class FileSaveServiceTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "oneshot-filesave-\(UUID().uuidString)",
            isDirectory: true,
        )
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        super.tearDown()
    }

    func testSavePNGDataCreatesDirectoryAndWritesFile() throws {
        let directory = tempDirectory.appendingPathComponent("nested/dir", isDirectory: true)
        let pngData = makePNGData(width: 2, height: 2)

        let url = try FileSaveService.save(pngData: pngData, to: directory, filename: "screenshot.png")

        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: url), pngData)
    }

    func testSavePNGDataDoesNotOverwriteExistingFile() throws {
        let existingURL = tempDirectory.appendingPathComponent("screenshot.png")
        let existingData = Data("existing".utf8)
        try existingData.write(to: existingURL)
        let pngData = makePNGData(width: 2, height: 2)

        let url = try FileSaveService.save(pngData: pngData, to: tempDirectory, filename: "screenshot.png")

        XCTAssertEqual(url.lastPathComponent, "screenshot-2.png")
        XCTAssertEqual(try Data(contentsOf: existingURL), existingData)
        XCTAssertEqual(try Data(contentsOf: url), pngData)
    }

    func testSaveDoesNotReplaceDanglingSymlink() throws {
        let link = tempDirectory.appendingPathComponent("screenshot.png")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "missing.png")

        let saved = try FileSaveService.save(pngData: Data(), to: tempDirectory, filename: "screenshot.png")

        XCTAssertEqual(saved.lastPathComponent, "screenshot-2.png")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "missing.png")
    }

    func testPNGSaveAsReplacesConfirmedFileWithPrivateCopy() throws {
        let destination = tempDirectory.appendingPathComponent("existing.png")
        try Data("existing".utf8).write(to: destination)
        let pngData = makePNGData(width: 2, height: 2)

        let saved = try FileSaveService.save(pngData: pngData, toFile: destination, replaceExisting: true)

        XCTAssertEqual(saved, destination)
        XCTAssertEqual(try Data(contentsOf: destination), pngData)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    func testSaveAsDoesNotOverwriteAFileCreatedDuringExport() throws {
        let destination = tempDirectory.appendingPathComponent("clip.wav")
        let other = Data("other".utf8)
        assertSaveAsConflict(at: destination) {
            try other.write(to: destination)
        }
        XCTAssertEqual(try Data(contentsOf: destination), other)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path), ["clip.wav"])
    }

    func testSaveAsDoesNotOverwriteAReplacementDuringExport() throws {
        let destination = tempDirectory.appendingPathComponent("clip.wav")
        try Data("original".utf8).write(to: destination)
        let replacement = Data("replacement".utf8)
        assertSaveAsConflict(at: destination) {
            try replacement.write(to: destination, options: .atomic)
        }
        XCTAssertEqual(try Data(contentsOf: destination), replacement)
    }

    func testSaveAsPreservesSameLengthEditMadeDuringExport() throws {
        let destination = tempDirectory.appendingPathComponent("clip.wav")
        try Data("before".utf8).write(to: destination)
        let edited = Data("edited".utf8)
        assertSaveAsConflict(at: destination) {
            let handle = try FileHandle(forWritingTo: destination)
            try handle.write(contentsOf: edited)
            try handle.close()
        }
        XCTAssertEqual(try Data(contentsOf: destination), edited)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path), ["clip.wav"])
    }

    func testSaveAsPreservesOriginalWhenParentMovesDuringExport() throws {
        let directory = tempDirectory.appendingPathComponent("folder")
        let moved = tempDirectory.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let destination = directory.appendingPathComponent("clip.wav")
        let original = Data("original".utf8)
        try original.write(to: destination)
        assertSaveAsConflict(at: destination) {
            try FileManager.default.moveItem(at: directory, to: moved)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("clip.wav")), original)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    private func assertSaveAsConflict(at destination: URL, duringExport: () throws -> Void) {
        var staged = false
        XCTAssertThrowsError(try FileSaveService.publish(
            to: SaveDirectory(url: destination.deletingLastPathComponent()),
            filename: destination.lastPathComponent,
            collision: .replace,
        ) { file in
            try file.write(contentsOf: Data("export".utf8))
            try duringExport()
            staged = true
        })
        XCTAssertTrue(staged)
    }

    func testUniqueURLSkipsExistingNumberedSuffixes() throws {
        try Data().write(to: tempDirectory.appendingPathComponent("screenshot.png"))
        try Data().write(to: tempDirectory.appendingPathComponent("screenshot-2.png"))

        let url = try FileSaveService.save(pngData: Data(), to: tempDirectory, filename: "screenshot.png")

        XCTAssertEqual(url.lastPathComponent, "screenshot-3.png")
    }

    func testUniqueURLHandlesFilenamesWithoutExtension() throws {
        try Data().write(to: tempDirectory.appendingPathComponent("screenshot"))

        let url = try FileSaveService.save(pngData: Data(), to: tempDirectory, filename: "screenshot")

        XCTAssertEqual(url.lastPathComponent, "screenshot-2")
    }

    func testCollisionSuffixKeepsMultibyteFilenameWithinComponentLimit() throws {
        let filename = "\(String(repeating: "😀", count: 62)).png"
        try Data().write(to: tempDirectory.appendingPathComponent(filename))

        let url = try FileSaveService.save(pngData: Data(), to: tempDirectory, filename: filename)

        XCTAssertLessThanOrEqual(url.lastPathComponent.utf8.count, FilenameFormatter.maximumComponentBytes)
        XCTAssertTrue(url.lastPathComponent.hasSuffix("-2.png"))
        XCTAssertNotNil(url.lastPathComponent.data(using: .utf8))
    }

    func testSaveImageWritesPNGFile() throws {
        let directory = tempDirectory.appendingPathComponent("images", isDirectory: true)
        let image = makeImage(width: 3, height: 3)

        let url = try FileSaveService.save(image: image, to: directory, filename: "image.png")

        let saved = try Data(contentsOf: url)
        XCTAssertEqual(Array(saved.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
    }

    func testSaveThrowsWhenDirectoryIsFile() throws {
        let fileURL = tempDirectory.appendingPathComponent("not-a-directory")
        try Data("data".utf8).write(to: fileURL)
        let pngData = makePNGData(width: 1, height: 1)

        XCTAssertThrowsError(try FileSaveService.save(pngData: pngData, to: fileURL, filename: "test.png"))
    }

    private func makePNGData(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0,
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    private func makeImage(width: Int, height: Int) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0,
        )!
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }
}
