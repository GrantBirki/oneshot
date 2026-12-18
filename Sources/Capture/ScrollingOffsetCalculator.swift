import CoreGraphics

enum ScrollingOffset: Equatable, Sendable {
    case unmatched
    case translation(horizontal: CGFloat, vertical: CGFloat, seam: Int?)

    init(horizontal: CGFloat, vertical: CGFloat) {
        self = .translation(horizontal: horizontal, vertical: vertical, seam: nil)
    }
}

protocol ScrollingOffsetCalculating: Sendable {
    var cachedBytes: Int { get }
    func projectedAdditionalBytesForOffset(from current: CGImage, to previous: CGImage) -> Int
    mutating func offset(from current: CGImage, to previous: CGImage) -> ScrollingOffset?
    mutating func reset()
}

extension ScrollingOffsetCalculating {
    var cachedBytes: Int {
        0
    }

    func projectedAdditionalBytesForOffset(from _: CGImage, to _: CGImage) -> Int {
        0
    }

    mutating func reset() {}
}

struct PixelScrollingOffsetCalculator: ScrollingOffsetCalculating {
    private struct Rows {
        var full: [Int] = []
        var interior: [Int] = []
    }

    private var cache: (source: ObjectIdentifier, rows: Rows)?

    var cachedBytes: Int {
        guard let rows = cache?.rows else { return 0 }
        return (rows.full.capacity + rows.interior.capacity) * MemoryLayout<Int>.stride
    }

    mutating func reset() {
        cache = nil
    }

    func projectedAdditionalBytesForOffset(from current: CGImage, to _: CGImage) -> Int {
        // One native RGB bitmap at a time, plus row hashes and their lookup tables.
        let pixels = current.width.multipliedReportingOverflow(by: 4)
        let row = pixels.partialValue.addingReportingOverflow(320)
        let total = row.partialValue.multipliedReportingOverflow(by: current.height)
        return pixels.overflow || row.overflow || total.overflow ? .max : total.partialValue
    }

    mutating func offset(from current: CGImage, to previous: CGImage) -> ScrollingOffset? {
        guard current.width == previous.width,
              let before = cache?.source == ObjectIdentifier(previous) ? cache?.rows : rowHashes(previous),
              let after = rowHashes(current),
              before.full.count == after.full.count
        else { return nil }
        cache = (ObjectIdentifier(previous), before)
        if before.full == after.full {
            return ScrollingOffset(horizontal: 0, vertical: 0)
        }

        var result = translation(before.full, after.full)
        if result == .unmatched {
            // Retry without the narrow right edge where overlay scrollbars move
            // and fade. Keep the left edge, which may contain unique line numbers.
            if before.interior == after.interior, Set(before.interior).count >= 8 {
                return ScrollingOffset(horizontal: 0, vertical: 0)
            }
            result = translation(before.interior, after.interior)
        }
        if result == .unmatched, isCaretChange(previous, current, before: before.full, after: after.full) {
            return ScrollingOffset(horizontal: 0, vertical: 0)
        }
        if case let .translation(_, vertical, _) = result, vertical > 0 {
            cache = (ObjectIdentifier(current), after)
        }
        return result
    }

    private func translation(_ before: [Int], _ after: [Int]) -> ScrollingOffset {
        // Stationary edges may be sticky toolbars. Look for translations inside them.
        guard let first = before.indices.first(where: { before[$0] != after[$0] }),
              let last = before.indices.last(where: { before[$0] != after[$0] })
        else { return .unmatched }
        let moving = first ... last

        let oldAnchors = uniqueAnchors(in: before[moving])
        let newAnchors = uniqueAnchors(in: after[moving])
        var votes: [Int: Int] = [:]
        for (hash, newRow) in newAnchors where newRow >= 0 {
            if let oldRow = oldAnchors[hash], oldRow >= 0, oldRow != newRow {
                votes[oldRow - newRow, default: 0] += 1
            }
        }
        guard let best = votes.max(by: { $0.value < $1.value }), best.value >= 4,
              !votes.contains(where: { $0.key != best.key && $0.value * 2 >= best.value })
        else { return .unmatched }

        return verify(before, after: after, moving: moving, offset: best.key)
    }

    /// A four-row pattern must occur exactly once in each frame to vote. Solid fills
    /// and repeating glyphs cannot by themselves establish how far the page moved.
    private func uniqueAnchors(in rows: ArraySlice<Int>) -> [Int: Int] {
        var positions: [Int: Int] = [:]
        for row in rows.indices.dropLast(3) {
            var hash = Hasher()
            for index in row ..< row + 4 {
                hash.combine(rows[index])
            }
            let key = hash.finalize()
            positions[key] = positions[key] == nil ? row : -1
        }
        return positions
    }

    private func verify(_ before: [Int], after: [Int], moving: ClosedRange<Int>, offset: Int) -> ScrollingOffset {
        let start = moving.lowerBound + max(0, offset)
        let end = moving.upperBound + min(0, offset) + 1
        let count = end - start
        guard count >= max(8, moving.count / 10) else { return .unmatched }

        // Require agreement across the overlap and cut inside matching rows, well
        // away from fixed bars, the edges of the viewport, and transient changes.
        let middle = (before.count + offset) / 2
        var seam: Int?
        var mismatches = 0
        var run = 0
        for row in start ..< end {
            if before[row] == after[row - offset] {
                run += 1
                let cut = row - 3
                if run >= 8, abs(cut - middle) < (seam.map { abs($0 - middle) } ?? .max) {
                    seam = cut
                }
            } else {
                run = 0
                mismatches += 1
            }
        }
        guard let seam, mismatches <= count / 20 else { return .unmatched }
        return .translation(horizontal: 0, vertical: CGFloat(offset), seam: seam)
    }

    /// A blink can change every row of a line. Only ignore a caret-sized
    /// difference, never assume that a mostly stationary page has not moved.
    private func isCaretChange(_ old: CGImage, _ new: CGImage, before: [Int], after: [Int]) -> Bool {
        guard let first = before.indices.first(where: { before[$0] != after[$0] }),
              let last = before.indices.last(where: { before[$0] != after[$0] }),
              last - first < min(64, old.height / 4)
        else { return false }
        let rows = first ..< last + 1
        guard let previous = bitmap(old, rows: rows), let current = bitmap(new, rows: rows),
              let oldBytes = previous.data, let newBytes = current.data
        else { return false }
        return withExtendedLifetime((previous, current)) {
            var left = old.width
            var right = -1
            for index in 0 ..< rows.count * old.width {
                let lhs = oldBytes.load(fromByteOffset: index * 4, as: UInt32.self)
                let rhs = newBytes.load(fromByteOffset: index * 4, as: UInt32.self)
                if lhs != rhs {
                    let column = index % old.width
                    left = min(left, column)
                    right = max(right, column)
                    if right - left >= 4 {
                        return false
                    }
                }
            }
            return right >= left
        }
    }

    private func bitmap(_ image: CGImage, rows: Range<Int>) -> CGContext? {
        let width = image.width
        guard let context = CGContext(
            data: nil, width: width, height: rows.count, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
        ) else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: rows.upperBound - image.height, width: width, height: image.height))
        return context
    }

    private func rowHashes(_ image: CGImage) -> Rows? {
        let width = image.width
        let height = image.height
        guard let context = bitmap(image, rows: 0 ..< height), let pixels = context.data else { return nil }
        let inset = min(width / 32, 32) * 4
        var rows = Rows()
        rows.interior.reserveCapacity(height)
        rows.full.reserveCapacity(height)
        for row in 0 ..< height {
            let start = pixels.advanced(by: context.bytesPerRow * row)
            let bytes = UnsafeRawBufferPointer(start: start, count: width * 4)
            var hash = Hasher()
            hash.combine(bytes: UnsafeRawBufferPointer(rebasing: bytes.dropLast(inset)))
            rows.interior.append(hash.finalize())
            hash.combine(bytes: UnsafeRawBufferPointer(rebasing: bytes.suffix(inset)))
            rows.full.append(hash.finalize())
        }
        return withExtendedLifetime(context) { rows }
    }
}
