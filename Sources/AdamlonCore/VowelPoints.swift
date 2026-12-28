/// Finds the vowel points (nikud) in a picture of Hebrew text and paints them over.
enum VowelPoints {
    struct Blob {
        var left, top, right, bottom: Int   // inclusive
        var pixels: [Int32]
        var width: Int { right - left + 1 }
        var height: Int { bottom - top + 1 }
    }

    /// `pixels` is grey, with dark text on a light background.
    static func erase(from pixels: inout [UInt8], width: Int, height: Int) {
        let blobs = blobs(pixels, width, height)
        // Points are far smaller than letters, so the tall half of what is not tiny gives the height of a letter.
        let heights = blobs.map(\.height).filter { $0 >= 12 }.sorted()
        guard !heights.isEmpty else { return }
        let letter = heights[heights.count * 6 / 10]
        let letters = blobs.filter { $0.height * 10 >= letter * 6 && $0.height <= letter * 3 }
        /// Where the letters around this one stand.
        func baseline(_ l: Blob) -> Int {
            let near = letters.filter {
                $0.top < l.bottom && $0.bottom > l.top && $0.left < l.right + 5 * letter && $0.right > l.left - 5 * letter
            }.map(\.bottom).sorted()
            return near[near.count / 2]
        }
        for small in blobs where small.height * 100 <= letter * 42 && small.width <= letter {
            let middle = (x: (small.left + small.right) / 2, y: (small.top + small.bottom) / 2)
            // A point is over, under or inside a letter. A period or a comma stands beside one.
            let isPoint = letters.contains { l in
                guard middle.x >= l.left - letter / 10, middle.x <= l.right + letter / 10 else { return false }
                // The dot of a question mark is also under something, but stands on the line.
                let under = small.top > l.bottom - letter / 12 && small.top < l.bottom + letter / 2
                    && middle.y > baseline(l)
                let over = small.bottom < l.top + letter / 12 && small.bottom > l.top - letter / 2
                let inside = middle.y > l.top && middle.y < l.bottom && middle.x > l.left && middle.x < l.right
                    && small.height * 100 <= letter * 25
                return under || over || inside
            }
            guard isPoint else { continue }
            // With a rim, for the soft edge.
            for p in small.pixels {
                let (x, y) = (Int(p) % width, Int(p) / width)
                for ny in max(0, y - 2)...min(height - 1, y + 2) {
                    for nx in max(0, x - 2)...min(width - 1, x + 2) where pixels[ny * width + nx] >= threshold
                        || (nx, ny) == (x, y) { pixels[ny * width + nx] = 255 }
                }
            }
        }
    }

    private static let threshold: UInt8 = 140

    /// The connected dark areas.
    private static func blobs(_ pixels: [UInt8], _ width: Int, _ height: Int) -> [Blob] {
        var seen = [Bool](repeating: false, count: pixels.count)
        var out: [Blob] = [], queue: [Int32] = []
        for start in pixels.indices where pixels[start] < threshold && !seen[start] {
            seen[start] = true
            queue = [Int32(start)]
            var blob = Blob(left: start % width, top: start / width, right: start % width, bottom: start / width, pixels: [])
            var next = 0
            while next < queue.count {
                let p = Int(queue[next]); next += 1
                let (x, y) = (p % width, p / width)
                blob.left = min(blob.left, x); blob.right = max(blob.right, x)
                blob.top = min(blob.top, y); blob.bottom = max(blob.bottom, y)
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let n = ny * width + nx
                        if pixels[n] < threshold, !seen[n] { seen[n] = true; queue.append(Int32(n)) }
                    }
                }
            }
            blob.pixels = queue
            out.append(blob)
        }
        return out
    }
}
