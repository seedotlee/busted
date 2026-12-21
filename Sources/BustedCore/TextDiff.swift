import Foundation

public struct DiffStats: Codable, Equatable {
    public let added: Int
    public let removed: Int
    public init(added: Int, removed: Int) { self.added = added; self.removed = removed }
}

public struct TextDiff {
    public struct Row: Identifiable {
        public enum Kind { case context, addition, deletion }
        public let id: Int
        public let kind: Kind
        public let text: String
        public let terminated: Bool
        public let oldLine: Int?
        public let newLine: Int?
    }

    public let rows: [Row]
    public let stats: DiffStats
    public let coarse: Bool
    private let path: String
    private let hasOld: Bool
    private let hasNew: Bool

    private struct Line: Equatable {
        let text: String
        let terminated: Bool
    }

    private static func lines(_ text: String?) -> [Line] {
        guard let text, !text.isEmpty else { return [] }
        let pieces = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        return pieces.enumerated().compactMap { index, bytes in
            let terminated = index < pieces.count - 1
            if !terminated && bytes.isEmpty { return nil }
            return Line(text: String(decoding: bytes, as: UTF8.self), terminated: terminated)
        }
    }

    public static func make(old: String?, new: String?, path: String) -> TextDiff {
        let a = lines(old), b = lines(new)
        var prefix = 0, suffix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        while suffix < min(a.count, b.count) - prefix, a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
        let n = a.count - prefix - suffix, m = b.count - prefix - suffix
        var rows: [Row] = [], x = 0, y = 0, added = 0, removed = 0
        rows.reserveCapacity(max(a.count, b.count))
        func append(_ kind: Row.Kind) {
            let left = kind == .addition ? nil : x + 1
            let right = kind == .deletion ? nil : y + 1
            let value = kind == .addition ? b[y] : a[x]
            rows.append(Row(id: rows.count, kind: kind, text: value.text, terminated: value.terminated, oldLine: left, newLine: right))
            if left != nil { x += 1 } else { added += 1 }
            if right != nil { y += 1 } else { removed += 1 }
        }
        for _ in 0..<prefix { append(.context) }
        let budget = 2_000_000
        let coarse = n > 0 && m > 0 && (n + 1) > budget / (m + 1)
        if !coarse && n > 0 && m > 0 {
            let stride = m + 1
            var dp = [Int32](repeating: 0, count: (n + 1) * stride)
            for i in (0..<n).reversed() {
                for j in (0..<m).reversed() {
                    let index = i * stride + j
                    if a[prefix + i] == b[prefix + j] { dp[index] = dp[index + stride + 1] + 1 }
                    else { dp[index] = max(dp[index + stride], dp[index + 1]) }
                }
            }
            while x < prefix + n, y < prefix + m {
                let index = (x - prefix) * stride + y - prefix
                if a[x] == b[y] { append(.context) }
                else if dp[index + stride] >= dp[index + 1] { append(.deletion) }
                else { append(.addition) }
            }
        }
        while x < prefix + n { append(.deletion) }
        while y < prefix + m { append(.addition) }
        for _ in 0..<suffix { append(.context) }
        return TextDiff(rows: rows, stats: DiffStats(added: added, removed: removed), coarse: coarse, path: path, hasOld: old != nil, hasNew: new != nil)
    }

    public func hunks(context: Int = 3) -> [Range<Int>] {
        let context = max(0, min(context, rows.count))
        var ranges: [Range<Int>] = []
        for row in rows where row.kind != .context {
            let range = max(0, row.id - context)..<min(rows.count, row.id + context + 1)
            if let last = ranges.last, last.upperBound >= range.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
            } else { ranges.append(range) }
        }
        return ranges
    }

    public var unified: String {
        func label(_ prefix: String) -> String {
            let name = prefix + "/" + path
            if name.contains("\t") || name.contains("\n") || name.contains("\\") || name.contains("\"") {
                let quoted = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    .replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\n", with: "\\n")
                return "\"\(quoted)\""
            }
            return name
        }
        var output = "--- \(hasOld ? label("a") : "/dev/null")\n+++ \(hasNew ? label("b") : "/dev/null")\n"
        var oldBefore = 0, newBefore = 0, scanned = 0
        for range in hunks() {
            while scanned < range.lowerBound {
                if rows[scanned].oldLine != nil { oldBefore += 1 }
                if rows[scanned].newLine != nil { newBefore += 1 }
                scanned += 1
            }
            let oldCount = rows[range].count { $0.oldLine != nil }
            let newCount = rows[range].count { $0.newLine != nil }
            output += "@@ -\(oldBefore + (oldCount == 0 ? 0 : 1)),\(oldCount) +\(newBefore + (newCount == 0 ? 0 : 1)),\(newCount) @@\n"
            for row in rows[range] {
                let prefix = row.kind == .context ? " " : row.kind == .addition ? "+" : "-"
                output += prefix + row.text + "\n"
                if !row.terminated { output += "\\ No newline at end of file\n" }
            }
        }
        return output
    }
}
