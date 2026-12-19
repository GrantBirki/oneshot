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
        // One RGB bitmap (or two half-height strips), row hashes and their lookup tables.
        let pixels = current.width.multipliedReportingOverflow(by: 4)
        let row = pixels.partialValue.addingReportingOverflow(352)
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

        let frames = FramePair(old: previous, new: current, columns: 0 ..< current.width)
        let result = match(before, after, frames: frames)
        if case let .translation(_, vertical, _) = result, vertical > 0 {
            cache = (ObjectIdentifier(current), after)
        }
        return result
    }

    private func match(_ before: Rows, _ after: Rows, frames: FramePair) -> ScrollingOffset {
        var interior = frames
        interior.columns = 0 ..< frames.old.width - scrollbarWidth(frames.old.width)
        let stationary = ScrollingOffset(horizontal: 0, vertical: 0)
        // A vertically animated icon can cast many overlapping four-row votes.
        // Check for a localized change *before* giving it a chance to vote.
        let interiorChanges = changedRows(before.interior, after.interior)
        let region = interiorChanges == nil ? frames : interior
        if let changed = interiorChanges ?? changedRows(before.full, after.full),
           let width = region.localChangeWidth(rows: changed, offset: 0, height: frames.old.height)
        {
            if width <= 4, changed.count <= 64 {
                return stationary // Blinking caret, even on an otherwise empty page.
            }
            // Without landmarks elsewhere a sparse page may actually have moved.
            let background = before.interior.indices.lazy.filter { !changed.contains($0) }
            return Set(background.map { before.interior[$0] }).count >= 8 ? stationary : .unmatched
        }
        let full = translation(before.full, after.full, frames: frames)
        if full != .unmatched {
            return full
        }
        if interiorChanges == nil, Set(before.interior).count >= 8 {
            return stationary
        }
        let body = translation(before.interior, after.interior, frames: interior)
        if body != .unmatched {
            return body
        }

        // A patterned sidebar makes every translated full-row hash different.
        // Trim only columns proven identical at their original positions, then
        // require the usual unique anchors and overlap across *all* remaining columns.
        guard let rows = interiorChanges,
              let moving = interior.changedColumns(rows: rows, offset: 0),
              moving != interior.columns,
              let old = rowHashes(frames.old, columns: moving),
              let new = rowHashes(frames.new, columns: moving)
        else { return .unmatched }
        interior.columns = moving
        return translation(old.full, new.full, frames: interior)
    }

    private func changedRows(_ before: [Int], _ after: [Int]) -> ClosedRange<Int>? {
        guard let first = before.indices.first(where: { before[$0] != after[$0] }),
              let last = before.indices.last(where: { before[$0] != after[$0] })
        else { return nil }
        return first ... last
    }

    private func translation(_ before: [Int], _ after: [Int], frames: FramePair) -> ScrollingOffset {
        // Stationary edges may be sticky toolbars. Look for translations inside them.
        guard let moving = changedRows(before, after) else { return .unmatched }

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

        return verify(before, after: after, moving: moving, offset: best.key, frames: frames)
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

    private func verify(
        _ before: [Int], after: [Int], moving: ClosedRange<Int>, offset: Int, frames: FramePair,
    ) -> ScrollingOffset {
        let start = moving.lowerBound + max(0, offset)
        let end = moving.upperBound + min(0, offset) + 1
        let count = end - start
        guard count >= max(8, moving.count / 10) else { return .unmatched }

        // Require agreement across the overlap and cut inside matching rows, well
        // away from fixed bars, the edges of the viewport, and transient changes.
        let middle = (before.count + offset) / 2
        var seam: Int?
        var mismatches = 0
        var firstMismatch = end
        var lastMismatch = start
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
                firstMismatch = min(firstMismatch, row)
                lastMismatch = row
            }
        }
        guard let seam else { return .unmatched }
        if mismatches > count / 20,
           frames.localChangeWidth(rows: firstMismatch ... lastMismatch, offset: offset, height: count) == nil
        {
            return .unmatched
        }
        return .translation(horizontal: 0, vertical: CGFloat(offset), seam: seam)
    }

    private struct FramePair {
        let old: CGImage
        let new: CGImage
        var columns: Range<Int>

        /// Allow a hover or caret confined to a small rectangle. A spread-out
        /// change (even a one-pixel scroll) still needs a verified offset.
        func localChangeWidth(rows: ClosedRange<Int>, offset: Int, height: Int) -> Int? {
            guard rows.count <= height / 4,
                  let changed = changedColumns(rows: rows, offset: offset)
            else { return nil }
            let caret = changed.count <= 4 && rows.count <= 64
            let local = changed.count <= columns.count / 3
                && changed.count * rows.count <= columns.count * height / 32
            return caret || local ? changed.count : nil
        }

        func changedColumns(rows: ClosedRange<Int>, offset: Int) -> Range<Int>? {
            var left = columns.upperBound
            var right = columns.lowerBound
            let step = max(1, old.height / 2)
            for first in stride(from: rows.lowerBound, through: rows.upperBound, by: step) {
                let end = min(first + step, rows.upperBound + 1)
                guard let before = bitmap(old, rows: first ..< end),
                      let after = bitmap(new, rows: first - offset ..< end - offset),
                      let lhs = before.data?.assumingMemoryBound(to: UInt32.self),
                      let rhs = after.data?.assumingMemoryBound(to: UInt32.self)
                else { return nil }
                withExtendedLifetime((before, after)) {
                    for row in 0 ..< end - first {
                        let oldRow = lhs + row * old.width
                        let newRow = rhs + row * old.width
                        for column in columns.lowerBound ..< left where oldRow[column] != newRow[column] {
                            left = column
                            break
                        }
                        for column in (right ..< columns.upperBound).reversed() where oldRow[column] != newRow[column] {
                            right = column + 1
                            break
                        }
                    }
                }
                if left == columns.lowerBound, right == columns.upperBound {
                    break
                }
            }
            return left < right ? left ..< right : nil
        }
    }

    private func scrollbarWidth(_ width: Int) -> Int {
        min(width / 32, 32)
    }

    private static func bitmap(_ image: CGImage, rows: Range<Int>, columns: Range<Int>? = nil) -> CGContext? {
        let width = columns?.count ?? image.width
        guard let context = CGContext(
            data: nil, width: width, height: rows.count, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
        ) else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(
            x: -(columns?.lowerBound ?? 0), y: rows.upperBound - image.height,
            width: image.width, height: image.height,
        ))
        return context
    }

    private func rowHashes(_ image: CGImage, columns: Range<Int>? = nil) -> Rows? {
        let width = columns?.count ?? image.width
        let height = image.height
        guard let context = Self.bitmap(image, rows: 0 ..< height, columns: columns),
              let pixels = context.data
        else { return nil }
        let inset = scrollbarWidth(width) * 4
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
