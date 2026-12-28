import Foundation

enum Alignment {
    /// The token being spoken in each frame, from how much each frame looks at each token. Speech never goes back, so
    /// this is the most likely path that only moves forward, by a few tokens at a time.
    static func path(_ weights: [Float], frames: Int, tokens: Int, step: Int = 6) -> [Int] {
        guard frames > 0, tokens > 0 else { return [] }
        let score = weights.map { log($0 + 1e-6) }
        var best = [Float](repeating: -.infinity, count: frames * tokens)
        var from = [Int](repeating: 0, count: frames * tokens)
        for j in 0..<min(step, tokens) { best[j] = score[j] }
        for t in 1..<max(frames, 1) {
            for j in 0..<tokens {
                let row = (t - 1) * tokens
                let before = (max(0, j - step + 1)...j).max { best[row + $0] < best[row + $1] }!
                from[t * tokens + j] = before
                best[t * tokens + j] = best[row + before] + score[t * tokens + j]
            }
        }
        var path = [Int](repeating: 0, count: frames)
        path[frames - 1] = (0..<tokens).max { best[(frames - 1) * tokens + $0] < best[(frames - 1) * tokens + $1] }!
        for t in stride(from: frames - 1, to: 0, by: -1) { path[t - 1] = from[t * tokens + path[t]] }
        return path
    }

    /// For each word of `spoken`, the letters of `shown` it stands for. Numbers and the like are shown in one way and
    /// spoken in another: "3" is "שלוש". For those, `letters` is nil and only the word is known.
    struct Place: Equatable {
        var word: Range<Int>        // in characters of `shown`
        var letters: [Int]?         // the place in `shown` of each letter of the spoken word
    }

    static func places(of spoken: [String], in shown: String) -> [Place] {
        struct Word { var range: Range<Int>, letters: [(Int, Character)] }
        let characters = Array(shown)
        let words = characters.indices.split { characters[$0].isWhitespace }.map { range in
            Word(range: range.first!..<(range.last! + 1),
                 letters: range.filter { characters[$0].isSpoken }.map { ($0, characters[$0]) })
        }.filter { !$0.letters.isEmpty }
        guard !words.isEmpty else { return spoken.map { _ in Place(word: 0..<characters.count, letters: nil) } }
        let cores = spoken.map { $0.filter(\.isSpoken) }
        let shownCores = words.map { String($0.letters.map(\.1)) }

        // The longest list of words that both have, in order.
        var common = [[Int]](repeating: [Int](repeating: 0, count: words.count + 1), count: cores.count + 1)
        for i in cores.indices.reversed() {
            for j in words.indices.reversed() {
                common[i][j] = cores[i] == shownCores[j] ? common[i + 1][j + 1] + 1 : max(common[i + 1][j], common[i][j + 1])
            }
        }
        var out: [Place] = [], (i, j) = (0, 0)
        while i < cores.count {
            if j < words.count, cores[i] == shownCores[j] {
                out.append(Place(word: words[j].range, letters: words[j].letters.map(\.0)))
                (i, j) = (i + 1, j + 1)
                continue
            }
            // What lies between two common words differs.
            var (endI, endJ) = (i, j)
            while endI < cores.count, endJ < words.count, cores[endI] != shownCores[endJ] {
                if common[endI + 1][endJ] >= common[endI][endJ + 1] { endI += 1 } else { endJ += 1 }
            }
            if endJ == words.count { endI = cores.count }
            if endI == cores.count { endJ = words.count }
            let letters = words[j..<endJ].flatMap(\.letters)
            if endI > i, cores[i..<endI].joined() == String(letters.map(\.1)) {   // only the spaces differ
                var at = 0
                for core in cores[i..<endI] {
                    let mine = letters[at..<(at + core.count)].map(\.0)
                    at += core.count
                    let word = words.first { $0.range.contains(mine.first ?? 0) } ?? words[j]
                    out.append(Place(word: word.range, letters: mine))
                }
            } else {
                for k in i..<endI {
                    let word = j < endJ ? j + (k - i) * (endJ - j) / (endI - i) : min(max(j - 1, 0), words.count - 1)
                    out.append(Place(word: words[word].range, letters: nil))
                }
            }
            (i, j) = (endI, endJ)
        }
        return out
    }
}

extension Character {
    var isSpoken: Bool { isLetter || isNumber }
}
