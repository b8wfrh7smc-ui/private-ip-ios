import Dispatch
import Foundation

/// Waits for the first answer. Gives `fallback` after the timeout or when the task is cancelled.
/// For system calls that may never answer.
public func firstAnswer<T: Sendable>(timeout: Double, fallback: T, _ body: (@escaping @Sendable (T) -> Void) -> Void) async -> T {
    let first = First<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            first.wait(continuation)
            body { first.answer($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { first.answer(fallback) }
        }
    } onCancel: {
        first.answer(fallback)
    }
}

private final class First<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T, Never>?
    private var early: T?
    private var isDone = false

    func wait(_ continuation: CheckedContinuation<T, Never>) {
        lock.lock()
        let value = early
        if value == nil { waiting = continuation }
        lock.unlock()
        if let value { continuation.resume(returning: value) }
    }

    func answer(_ value: T) {
        lock.lock()
        guard !isDone else { lock.unlock(); return }
        isDone = true
        let continuation = waiting
        waiting = nil
        if continuation == nil { early = value }
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
