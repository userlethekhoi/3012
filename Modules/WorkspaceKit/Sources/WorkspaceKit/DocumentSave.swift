/// Callers validate tab identity and vault access before entering this synchronous operation.
public enum DocumentSave {
    public static func perform(
        flush: () -> Void,
        format: () -> Void,
        persist: () -> Bool
    ) -> Bool {
        flush()
        format()
        guard persist() else { return false }
        flush()
        return true
    }
}
