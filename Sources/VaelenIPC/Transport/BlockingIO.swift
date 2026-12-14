import Foundation

public enum BlockingIO {
    public static func perform<Value: Sendable>(on queue: DispatchQueue, _ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }
}
