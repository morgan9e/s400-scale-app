import Foundation

public enum ScaleChannel: String, CaseIterable, Sendable {
    case upnp = "0010"
    case avdtp = "0019"
    case vend1a = "001A"
    case cmtp = "001B"
}

public protocol ScaleTransport: Sendable {
    func write(_ data: Data, to channel: ScaleChannel) async throws
    func receive(on channel: ScaleChannel, timeout: Duration) async throws -> Data
}

struct ReceiveTimeout: Error {}

final class Mailbox: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Data, Error>
        let timer: Task<Void, Never>
    }

    private let lock = NSLock()
    private var buffered: [Data] = []
    private var waiter: Waiter?
    private var failure: Error?

    func push(_ data: Data) {
        let ready: Waiter? = lock.withLock {
            guard let current = waiter else {
                buffered.append(data)
                return nil
            }
            waiter = nil
            return current
        }
        ready?.timer.cancel()
        ready?.continuation.resume(returning: data)
    }

    func fail(_ error: Error) {
        let waiting: Waiter? = lock.withLock {
            failure = error
            defer { waiter = nil }
            return waiter
        }
        waiting?.timer.cancel()
        waiting?.continuation.resume(throwing: error)
    }

    func next(timeout: Duration) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.expire(id)
            }
            let ready: Result<Data, Error>? = lock.withLock {
                if !buffered.isEmpty { return .success(buffered.removeFirst()) }
                if let failure { return .failure(failure) }
                waiter = Waiter(id: id, continuation: continuation, timer: timer)
                return nil
            }
            if let ready {
                timer.cancel()
                continuation.resume(with: ready)
            }
        }
    }

    private func expire(_ id: UUID) {
        let expired: Waiter? = lock.withLock {
            guard waiter?.id == id else { return nil }
            defer { waiter = nil }
            return waiter
        }
        expired?.continuation.resume(throwing: ReceiveTimeout())
    }
}
