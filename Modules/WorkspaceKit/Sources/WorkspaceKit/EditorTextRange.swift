import Foundation

/// Validate UIKit ranges in UTF-16 units without forming an unchecked upper bound.
public enum EditorTextRange {
    public static func contains(_ range: NSRange, in length: Int) -> Bool {
        range.location != NSNotFound && range.location >= 0 && range.location <= length
            && range.length >= 0 && range.length <= length - range.location
    }

    public static func offset(_ base: Int, by delta: Int, limit: Int) -> Int {
        guard limit > 0 else { return 0 }
        let (result, overflow) = base.addingReportingOverflow(delta)
        if overflow { return delta > 0 ? limit : 0 }
        return min(max(0, result), limit)
    }
}
