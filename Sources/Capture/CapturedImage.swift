import AppKit

struct CapturedImage {
    let previewImage: NSImage
    let pngData: Data

    @MainActor
    init(cgImage: CGImage, displaySize: NSSize, scale: CGFloat = 1, preparePreview: Bool = true) async throws {
        pngData = try await PNGDataEncoder.encodeAsync(cgImage: cgImage, scale: scale)
        guard preparePreview else {
            // Only a failed save needs an image when previews are disabled.
            previewImage = NSImage(cgImage: cgImage, size: displaySize)
            return
        }
        let image = await Self.thumbnail(cgImage)
        let limit = PreviewPanel.maximumSize
        let fit = min(1, limit.width / displaySize.width, limit.height / displaySize.height)
        let size = NSSize(width: displaySize.width * fit, height: displaySize.height * fit)
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = size
        previewImage = NSImage(size: size)
        previewImage.addRepresentation(bitmap)
    }

    @concurrent
    private static func thumbnail(_ image: CGImage) async -> CGImage {
        // Preserve the original PNG for every output. Only the preview and drag icon use this raster.
        let limit = PreviewPanel.maximumSize
        let factor = min(limit.width * 2 / CGFloat(image.width), limit.height * 2 / CGFloat(image.height))
        guard factor < 1, let space = image.colorSpace else { return image }
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
