/// Coordinates a single SwiftUI sheet binding across asynchronous dismissals.
public struct SheetQueue<Route: Equatable> {
    public var active: Route?
    public private(set) var pending: Route?
    public private(set) var isPresented = false
    public private(set) var isDismissing = false
    private var generation: UInt64 = 0

    public init() {}

    public mutating func appeared() { isPresented = true }

    public mutating func disappeared(_ route: Route) {
        if active == nil || active == route { isPresented = false }
    }

    /// Returns a watchdog token only when waiting for an onDismiss callback.
    public mutating func present(_ target: Route, locked: Bool) -> UInt64? {
        guard !locked, active != target || isDismissing else { return nil }
        if active != nil {
            if isPresented {
                pending = target
                return beginDismissal()
            }
            isDismissing = false
            generation &+= 1
        } else if isDismissing {
            pending = target
            return beginDismissal()
        }
        pending = nil
        active = target
        return nil
    }

    public mutating func dismiss() -> UInt64? {
        pending = nil
        guard active != nil else { return nil }
        if isPresented { return beginDismissal() }
        isDismissing = false
        generation &+= 1
        active = nil
        return nil
    }

    private mutating func beginDismissal() -> UInt64 {
        isDismissing = true
        active = nil
        generation &+= 1
        return generation
    }

    public mutating func finish(locked: Bool, watchdog: UInt64? = nil) {
        if let watchdog, watchdog != generation || active != nil || !isDismissing { return }
        generation &+= 1
        isDismissing = false
        if active == nil {
            isPresented = false
            if !locked { active = pending }
        }
        pending = nil
    }

    public mutating func reset() {
        pending = nil
        isDismissing = false
        isPresented = false
        generation &+= 1
        active = nil
    }
}
