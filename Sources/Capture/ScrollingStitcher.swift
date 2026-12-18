import CoreGraphics

enum ScrollingFrameIgnoreReason: Equatable, Sendable {
    case noMovement
    case reverseMovement
    case horizontalDrift
    case registrationFailed
    case incompatibleFrame
    case discontinuousMovement
}

enum ScrollingStitcherStatus: Equatable, Sendable {
    case accepted
    case ignored(ScrollingFrameIgnoreReason)
    case limitReached
}

actor ScrollingStitcher {
    // Finalized strips followed by the uncommitted tail of the most recent frame.
    // Moving the seam inside the overlap leaves room to replace fixed bottom bars.
    private var segments: [CGImage] = []
    private var previousAcceptedImage: CGImage?
    private var committedRows = 0
    private var height = 0
    private var retainedStripBytes = 0
    private var destinationBytesPerRow = 0
    private var didReachLimit = false
    private var offsetCalculator: any ScrollingOffsetCalculating
    private let maxPixelCount: Int
    private let maxWorkingSetBytes: Int

    init(
        offsetCalculator: any ScrollingOffsetCalculating = PixelScrollingOffsetCalculator(),
        maxPixelCount: Int = 120_000_000,
        maxWorkingSetBytes: Int = 480_000_000,
    ) {
        self.offsetCalculator = offsetCalculator
        self.maxPixelCount = max(1, maxPixelCount)
        self.maxWorkingSetBytes = max(1, maxWorkingSetBytes)
    }

    func reset() {
        releaseCapturedFrames()
        didReachLimit = false
        offsetCalculator.reset()
    }

    @discardableResult
    func start(with image: CGImage) -> ScrollingStitcherStatus {
        reset()
        guard let rowBytes = bitmapBytesPerRow(for: image, width: image.width),
              safeProduct(image.width, image.height) <= maxPixelCount,
              safeSum(estimatedByteCount(for: image), safeProduct(rowBytes, image.height)) <= maxWorkingSetBytes
        else {
            didReachLimit = true
            return .limitReached
        }
        previousAcceptedImage = image
        destinationBytesPerRow = rowBytes
        height = image.height
        return .accepted
    }

    @discardableResult
    func add(_ image: CGImage) -> ScrollingStitcherStatus {
        guard !didReachLimit else { return .limitReached }
        guard let previous = previousAcceptedImage else { return start(with: image) }
        guard image.width == previous.width, image.height == previous.height,
              image.bitsPerPixel == previous.bitsPerPixel, image.bitmapInfo == previous.bitmapInfo,
              image.colorSpace == previous.colorSpace
        else {
            return .ignored(.incompatibleFrame)
        }

        let held = safeSum(retainedStripBytes, estimatedByteCount(for: previous))
        let frameBytes = previous === image ? held : safeSum(held, estimatedByteCount(for: image))
        let scratch = offsetCalculator.projectedAdditionalBytesForOffset(from: image, to: previous)
        // Registration scratch is released before allocating strips or composing the output.
        guard safeSum(frameBytes, scratch) <= maxWorkingSetBytes else {
            return reachLimit(width: image.width, height: height)
        }

        guard let offset = offsetCalculator.offset(from: image, to: previous) else {
            return .ignored(.registrationFailed)
        }
        return apply(offset, previous: previous, image: image, frameBytes: frameBytes)
    }

    private func apply(
        _ offset: ScrollingOffset,
        previous: CGImage,
        image: CGImage,
        frameBytes: Int,
    ) -> ScrollingStitcherStatus {
        guard case let .translation(horizontal, vertical, seam) = offset else {
            return .ignored(.discontinuousMovement)
        }
        guard horizontal.isFinite, let pixels = Int(exactly: vertical.rounded()) else {
            return .ignored(.registrationFailed)
        }
        guard horizontal.rounded() == 0 else { return .ignored(.horizontalDrift) }
        guard pixels != 0 else { return .ignored(.noMovement) }
        guard pixels > 0 else { return .ignored(.reverseMovement) }

        let cut = seam ?? previous.height
        guard pixels < image.height, cut >= pixels, cut >= committedRows, cut <= previous.height else {
            return .ignored(.discontinuousMovement)
        }

        let nextHeight = safeSum(height, pixels)
        let stripHeight = cut - committedRows
        let stripBytes = safeProduct(destinationBytesPerRow, stripHeight)
        let nextBytes = safeSum(retainedStripBytes, safeSum(stripBytes, estimatedByteCount(for: image)))
        guard safeProduct(nextHeight, image.width) <= maxPixelCount,
              safeSum(frameBytes, safeSum(stripBytes, offsetCalculator.cachedBytes)) <= maxWorkingSetBytes,
              safeSum(nextBytes, safeProduct(destinationBytesPerRow, nextHeight)) <= maxWorkingSetBytes
        else {
            return reachLimit(width: image.width, height: nextHeight)
        }

        if stripHeight > 0 {
            guard let strip = copyStrip(from: previous, top: committedRows, height: stripHeight) else {
                return .ignored(.registrationFailed)
            }
            segments.append(strip)
            retainedStripBytes = safeSum(retainedStripBytes, estimatedByteCount(for: strip))
        }
        previousAcceptedImage = image
        committedRows = cut - pixels
        height = nextHeight
        return .accepted
    }

    func finish() -> CGImage? {
        offsetCalculator.reset()
        defer { releaseCapturedFrames() }
        guard let last = previousAcceptedImage else { return nil }
        guard let first = segments.first else { return last }
        guard let context = makeContext(reference: first, width: last.width, height: height) else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        // The committed strips cover the top of the last frame, including any fixed header.
        context.draw(last, in: CGRect(x: 0, y: 0, width: last.width, height: last.height))
        var destinationY = height
        for image in segments {
            destinationY -= image.height
            context.draw(image, in: CGRect(x: 0, y: destinationY, width: image.width, height: image.height))
        }
        return context.makeImage()
    }

    func reachedPixelLimitForTesting() -> Bool {
        didReachLimit
    }

    func retainedByteCountForTesting() -> Int {
        safeSum(retainedStripBytes, previousAcceptedImage.map(estimatedByteCount) ?? 0)
    }

    func retainedSegmentHeightsForTesting() -> [Int] {
        segments.map(\.height) + (previousAcceptedImage.map { [$0.height - committedRows] } ?? [])
    }

    private func releaseCapturedFrames() {
        segments.removeAll(keepingCapacity: false)
        previousAcceptedImage = nil
        committedRows = 0
        height = 0
        retainedStripBytes = 0
        destinationBytesPerRow = 0
    }

    private func copyStrip(from image: CGImage, top: Int, height: Int) -> CGImage? {
        let cropRect = CGRect(x: 0, y: top, width: image.width, height: height)
        guard let croppedImage = image.cropping(to: cropRect),
              let context = makeContext(reference: image, width: image.width, height: height)
        else {
            return nil
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(croppedImage, in: CGRect(x: 0, y: 0, width: image.width, height: height))
        return context.makeImage()
    }

    private func estimatedByteCount(for image: CGImage) -> Int {
        safeProduct(image.bytesPerRow, image.height)
    }

    private func reachLimit(width: Int, height: Int) -> ScrollingStitcherStatus {
        didReachLimit = true
        let dimensions = "\(width)x\(height)"
        AppLog.capture.warning(
            "Scrolling capture size limit reached at \(dimensions, privacy: .public)",
        )
        return .limitReached
    }

    private func safeProduct(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.multipliedReportingOverflow(by: rhs)
        return result.overflow ? .max : result.partialValue
    }

    private func safeSum(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.addingReportingOverflow(rhs)
        return result.overflow ? .max : result.partialValue
    }

    private func makeContext(reference image: CGImage, width: Int, height: Int) -> CGContext? {
        guard let bytesPerRow = bitmapBytesPerRow(for: image, width: width) else {
            return nil
        }
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: image.bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: image.bitmapInfo.rawValue,
        )
    }
}

private func bitmapBytesPerRow(for image: CGImage, width: Int) -> Int? {
    guard width > 0, image.bitsPerPixel > 0 else { return nil }
    let bitCount = width.multipliedReportingOverflow(by: image.bitsPerPixel)
    guard !bitCount.overflow else { return nil }

    let wholeBytes = bitCount.partialValue / 8
    let partialByte = bitCount.partialValue % 8 == 0 ? 0 : 1
    let byteCount = wholeBytes.addingReportingOverflow(partialByte)
    return byteCount.overflow ? nil : byteCount.partialValue
}
