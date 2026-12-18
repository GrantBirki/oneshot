import CoreGraphics

enum ScreenCaptureCoordinateConverter {
    static func pixelAligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard !rect.isEmpty else { return rect }
        let left = (rect.minX * scale).rounded(.down)
        let bottom = (rect.minY * scale).rounded(.down)
        let right = (rect.maxX * scale).rounded(.up)
        let top = (rect.maxY * scale).rounded(.up)
        return CGRect(x: left / scale, y: bottom / scale, width: (right - left) / scale, height: (top - bottom) / scale)
    }

    static func adjustedRect(for rect: CGRect, screenFrame: CGRect) -> CGRect {
        let screenHeight = screenFrame.height + screenFrame.minY
        return CGRect(
            x: rect.origin.x - screenFrame.minX,
            y: screenHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height,
        )
    }
}

struct DisplayCaptureRegion {
    let sourceRect: CGRect
    let width: Int
    let height: Int
    private let pixelCrop: CGRect

    init(rect: CGRect, screenFrame: CGRect, scale: CGFloat) {
        let aligned = ScreenCaptureCoordinateConverter.pixelAligned(rect, scale: scale)
        let source = ScreenCaptureCoordinateConverter.adjustedRect(for: aligned, screenFrame: screenFrame)
        // ScreenCaptureKit can resample half-point source rectangles on Retina displays.
        // Request whole points, then trim the extra pixels in top-left image coordinates.
        sourceRect = source.integral
        width = Int((sourceRect.width * scale).rounded())
        height = Int((sourceRect.height * scale).rounded())
        pixelCrop = CGRect(
            x: ((source.minX - sourceRect.minX) * scale).rounded(),
            y: ((source.minY - sourceRect.minY) * scale).rounded(),
            width: (source.width * scale).rounded(),
            height: (source.height * scale).rounded(),
        )
    }

    func croppedImage(_ image: CGImage) -> CGImage? {
        guard image.width == width, image.height == height else { return nil }
        if pixelCrop == CGRect(x: 0, y: 0, width: width, height: height) {
            return image
        }

        // CGImage.cropping alone retains the envelope and pixels outside the selection.
        guard let crop = image.cropping(to: pixelCrop),
              let space = image.colorSpace,
              let bitmap = CGContext(
                  data: nil,
                  width: crop.width,
                  height: crop.height,
                  bitsPerComponent: image.bitsPerComponent,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: image.bitmapInfo.rawValue,
              )
        else { return nil }
        bitmap.setBlendMode(.copy)
        bitmap.interpolationQuality = .none
        bitmap.draw(crop, in: CGRect(origin: .zero, size: pixelCrop.size))
        return bitmap.makeImage()
    }
}
