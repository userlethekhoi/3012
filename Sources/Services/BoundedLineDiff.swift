import Foundation

/// A bounded LCS preview. One byte per comparison plus two score rows, rather
/// than an Int matrix. Unchanged edges are removed before allocating anything.
enum BoundedLineDiff {
    static func preview(oldText: String, newText: String) -> ([String], Int, Int) {
        func lines(_ text: String) -> [String] {
            text.isEmpty ? [] : text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        }
        let old = lines(oldText)
        let new = lines(newText)
        var head = 0
        while head < min(old.count, new.count), old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < min(old.count, new.count) - head,
              old[old.count - tail - 1] == new[new.count - tail - 1] { tail += 1 }
        var a = Array(old[head..<(old.count - tail)])
        var b = Array(new[head..<(new.count - tail)])
        let swapped = b.count > a.count
        if swapped { swap(&a, &b) }
        let m = a.count, n = b.count
        func finish(_ result: [String], _ added: Int, _ removed: Int) -> ([String], Int, Int) {
            guard swapped else { return (result, added, removed) }
            return (result.map { ($0.hasPrefix("+") ? "-" : "+") + $0.dropFirst() }, removed, added)
        }
        if m == 0 { return finish(b.prefix(55).map { "+ " + $0 }, n, 0) }
        if n == 0 { return finish(a.prefix(55).map { "- " + $0 }, 0, m) }
        guard m <= 800_000 / n else {
            return finish(a.prefix(15).map { "- " + $0 } + b.prefix(25).map { "+ " + $0 }, n, m)
        }
        var directions = [UInt8](repeating: 0, count: m * n)
        var below = [Int](repeating: 0, count: n + 1)
        var row = below
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                if a[i] == b[j] {
                    row[j] = below[j + 1] + 1
                    directions[i * n + j] = 0
                } else if below[j] >= row[j + 1] {
                    row[j] = below[j]
                    directions[i * n + j] = 1
                } else {
                    row[j] = row[j + 1]
                    directions[i * n + j] = 2
                }
            }
            swap(&row, &below)
        }
        var result: [String] = []
        var added = 0, removed = 0, i = 0, j = 0
        while i < m || j < n {
            if i < m, j < n, directions[i * n + j] == 0 {
                i += 1; j += 1
            } else if i < m, j == n || directions[i * n + j] == 1 {
                if result.count < 55 { result.append("- " + a[i]) }
                removed += 1; i += 1
            } else {
                if result.count < 55 { result.append("+ " + b[j]) }
                added += 1; j += 1
            }
        }
        return finish(result, added, removed)
    }
}
