import CoreGraphics

struct CaptureLayoutInput: Equatable {
    let pointRect: CGRect
    let nativeScale: CGFloat
    let pixelSize: CGSize
}

struct CapturedPiece {
    let image: CGImage
    let pointRect: CGRect
    let nativeScale: CGFloat
}

struct CaptureLayoutPlacement: Equatable {
    let pointRect: CGRect
    let pixelRect: CGRect
}

struct CaptureLayout: Equatable {
    let pointBounds: CGRect
    let outputScale: CGFloat
    let pixelSize: CGSize
    let placements: [CaptureLayoutPlacement]

    static func make(inputs: [CaptureLayoutInput]) -> CaptureLayout? {
        guard let first = inputs.first,
              inputs.allSatisfy({ input in
                  !input.pointRect.isNull
                      && !input.pointRect.isEmpty
                      && input.nativeScale.isFinite
                      && input.nativeScale > 0
                      && input.pixelSize.width > 0
                      && input.pixelSize.height > 0
              })
        else {
            return nil
        }

        let bounds = inputs.dropFirst().reduce(first.pointRect) { bounds, input in
            bounds.union(input.pointRect)
        }
        let outputScale = inputs.reduce(first.nativeScale) { scale, input in
            max(scale, input.nativeScale)
        }
        let pointBounds = ScreenCaptureCoordinateConverter.pixelAligned(bounds, scale: outputScale)
        guard !exceedsCaptureLimit(rect: pointBounds, scale: outputScale) else { return nil }
        let pixelSize = CGSize(width: pointBounds.width * outputScale, height: pointBounds.height * outputScale)

        var placements: [CaptureLayoutPlacement] = []
        for input in inputs {
            let native = ScreenCaptureCoordinateConverter.pixelAligned(input.pointRect, scale: input.nativeScale)
            guard (native.width * input.nativeScale).rounded() == input.pixelSize.width,
                  (native.height * input.nativeScale).rounded() == input.pixelSize.height
            else { return nil }

            // Draw every native pixel at the same scale. A 1x display may extend half a
            // point beyond a 2x selection edge. The canvas clips that excess.
            let pixelRect = CGRect(
                x: ((native.minX - pointBounds.minX) * outputScale).rounded(),
                y: ((native.minY - pointBounds.minY) * outputScale).rounded(),
                width: (native.width * outputScale).rounded(),
                height: (native.height * outputScale).rounded(),
            )
            placements.append(CaptureLayoutPlacement(pointRect: input.pointRect, pixelRect: pixelRect))
        }

        return CaptureLayout(
            pointBounds: pointBounds,
            outputScale: outputScale,
            pixelSize: pixelSize,
            placements: placements,
        )
    }

    static func exceedsCaptureLimit(rect: CGRect, scale: CGFloat) -> Bool {
        // A 100 MP canvas alone costs 400 MB before the source images and PNG encoder.
        let pixels = (rect.width * scale).rounded(.up) * (rect.height * scale).rounded(.up)
        return !pixels.isFinite || pixels > 100_000_000
    }
}

enum CaptureCompositor {
    static func composite(_ pieces: [CapturedPiece]) -> CGImage? {
        guard let first = pieces.first,
              let layout = CaptureLayout.make(inputs: pieces.map { piece in
                  CaptureLayoutInput(
                      pointRect: piece.pointRect,
                      nativeScale: piece.nativeScale,
                      pixelSize: CGSize(width: piece.image.width, height: piece.image.height),
                  )
              })
        else {
            return nil
        }

        let width = max(1, Int(layout.pixelSize.width))
        let height = max(1, Int(layout.pixelSize.height))
        let colorSpace = first.image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: first.image.bitsPerComponent,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: first.image.bitmapInfo.rawValue,
        ) else {
            return nil
        }
        context.interpolationQuality = .none

        for (piece, placement) in zip(pieces, layout.placements) where !placement.pixelRect.isEmpty {
            context.draw(piece.image, in: placement.pixelRect)
        }

        return context.makeImage()
    }
}

enum ScrollingCapturePreflightResult: Equatable, Sendable {
    case ready
    case invalidSelection
    case multipleDisplays
}

enum ScrollingCapturePreflight {
    static func evaluate(rect: CGRect, screenFrames: [CGRect]) -> ScrollingCapturePreflightResult {
        guard rect.width.isFinite,
              rect.height.isFinite,
              !rect.isNull,
              !rect.isEmpty
        else {
            return .invalidSelection
        }

        let intersectingDisplayCount = screenFrames.reduce(into: 0) { count, frame in
            let intersection = rect.intersection(frame)
            if !intersection.isNull, intersection.width > 0, intersection.height > 0 {
                count += 1
            }
        }

        switch intersectingDisplayCount {
        case 1:
            return screenFrames.contains { $0.contains(rect) } ? .ready : .invalidSelection
        case 2...:
            return .multipleDisplays
        default:
            return .invalidSelection
        }
    }
}
