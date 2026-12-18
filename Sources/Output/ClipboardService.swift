import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipboardError: LocalizedError, Sendable {
    case changed
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .changed: "The clipboard changed while OneShot was preparing the screenshot."
        case .writeFailed: "The screenshot could not be copied to the clipboard."
        }
    }
}

enum ClipboardService {
    @MainActor
    static func copy(
        pngData: Data, to pasteboard: NSPasteboard = .general, expectedChangeCount: Int? = nil,
        makeTIFF: @MainActor (Data) async -> Data? = makeTIFFData,
    ) async throws {
        let changeCount = expectedChangeCount ?? pasteboard.changeCount
        guard pasteboard.changeCount == changeCount else { throw ClipboardError.changed }
        let tiffData = await makeTIFF(pngData)
        var types: [NSPasteboard.PasteboardType] = [.png]
        if tiffData != nil {
            types.append(.tiff)
        }
        try Task.checkCancellation()
        guard pasteboard.changeCount == changeCount else { throw ClipboardError.changed }
        pasteboard.declareTypes(types, owner: nil)
        guard pasteboard.setData(pngData, forType: .png) else {
            throw ClipboardError.writeFailed
        }
        if let tiffData, !pasteboard.setData(tiffData, forType: .tiff) {
            throw ClipboardError.writeFailed
        }
    }

    private static func makeTIFFData(from pngData: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard
                let source = CGImageSourceCreateWithData(pngData as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                return nil
            }

            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data,
                UTType.tiff.identifier as CFString,
                1,
                nil,
            ) else {
                return nil
            }
            let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            var properties: [CFString: Any] = [:]
            properties[kCGImagePropertyDPIWidth] = sourceProperties?[kCGImagePropertyDPIWidth]
            properties[kCGImagePropertyDPIHeight] = sourceProperties?[kCGImagePropertyDPIHeight]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }.value
    }
}
