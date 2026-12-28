import Foundation

final class ScanCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() -> Int { lock.withLock { value += 1; return value } }
}

/// Bridges cooperative cancellation into synchronous filesystem and Dispatch workers.
final class ScanCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isCancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
}

enum ScanWork {
    @TaskLocal static var cancellation: ScanCancellation?
    static var isCancelled: Bool { Task.isCancelled || cancellation?.isCancelled == true }

    static func value<Value: Sendable>(of task: Task<Value, Never>, token: ScanCancellation) async -> Value {
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            token.cancel()
            task.cancel()
        }
    }

    /// Each worker owns one slot; output order is independent of completion order.
    static func map<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], workers: Int = 4,
        _ transform: @escaping @Sendable (Input) -> Output
    ) -> [Output] {
        guard !inputs.isEmpty, !isCancelled else { return [] }
        let state = MapState<Output>(count: inputs.count)
        let token = cancellation
        DispatchQueue.concurrentPerform(iterations: min(max(1, workers), inputs.count)) { _ in
            $cancellation.withValue(token) {
                while !isCancelled, let index = state.next() {
                    state.store(transform(inputs[index]), at: index)
                }
            }
        }
        return state.values.compactMap { $0 }
    }

    static func asyncMap<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], workers: Int = 4,
        _ transform: @escaping @Sendable (Input) async -> Output
    ) async -> [Output] {
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            var results: [Int: Output] = [:]
            func enqueue() {
                guard next < inputs.count, !isCancelled else { return }
                let index = next, input = inputs[index]
                next += 1
                group.addTask { (index, await transform(input)) }
            }
            for _ in 0..<min(max(1, workers), inputs.count) { enqueue() }
            while let (index, value) = await group.next() {
                if isCancelled { group.cancelAll(); continue }
                results[index] = value
                enqueue()
            }
            return results.keys.sorted().compactMap { results[$0] }
        }
    }
}

private final class MapState<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var index = 0
    var values: [Value?]
    init(count: Int) { values = Array(repeating: nil, count: count) }
    func next() -> Int? {
        lock.withLock {
            guard index < values.count else { return nil }
            defer { index += 1 }
            return index
        }
    }
    func store(_ value: Value, at index: Int) { lock.withLock { values[index] = value } }
}
