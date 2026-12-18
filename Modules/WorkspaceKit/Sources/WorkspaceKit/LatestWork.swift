/// Run expensive work off the main actor. Only the most recent request may publish.
@MainActor
public final class LatestWork<Value: Sendable> {
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    public init() {}

    public func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
    }

    @discardableResult
    public func start(
        operation: @escaping @Sendable () -> Value,
        publish: @escaping @MainActor (Value) -> Void
    ) -> Task<Void, Never> {
        cancel()
        let ticket = generation
        let next = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility, operation: operation)
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, generation == ticket, !Task.isCancelled else { return }
            task = nil
            publish(result)
        }
        task = next
        return next
    }
}
