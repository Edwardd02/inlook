import Foundation

/// Adjacent-pair tokens for runs of Chinese/Japanese/Korean characters, feeding `fts_bi` so that
/// two-character queries such as “报销” hit an index (trigram needs three characters; research.md R10).
enum CJKBigrams {
    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0xF900...0xFAFF,
             0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }

    static func containsCJK(_ s: String) -> Bool { s.unicodeScalars.contains(where: isCJK) }

    /// Space-separated, de-duplicated bigrams; empty when there are none.
    static func tokens(_ text: String) -> String {
        var seen = Set<String>()
        var out: [String] = []
        var run: [Unicode.Scalar] = []
        func flush() {
            if run.count >= 2 {
                for i in 0..<(run.count - 1) {
                    var pair = ""
                    pair.unicodeScalars.append(run[i])
                    pair.unicodeScalars.append(run[i + 1])
                    if seen.insert(pair).inserted { out.append(pair) }
                }
            }
            run.removeAll(keepingCapacity: true)
        }
        for s in text.unicodeScalars {
            if isCJK(s) { run.append(s) } else { flush() }
        }
        flush()
        return out.joined(separator: " ")
    }
}
