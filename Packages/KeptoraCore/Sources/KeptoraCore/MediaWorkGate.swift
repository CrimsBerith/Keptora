import Foundation

/// Bounded decode/IO admission. Cancelled queued work checks cancellation before
/// entering the operation and always gives its slot back.
public actor MediaWorkGate {
    public static let thumbnails = MediaWorkGate(limit: 4)
    private final class WaitSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var isCancelled = false
        private var continuation: CheckedContinuation<Void, Error>?

        func install(_ cont: CheckedContinuation<Void, Error>) -> Bool {
            lock.lock()
            let cancelled = isCancelled
            if !cancelled { continuation = cont }
            lock.unlock()
            if cancelled {
                cont.resume(throwing: CancellationError())
                return false
            }
            return true
        }

        func resume() -> Bool {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            guard let cont else { return false }
            cont.resume()
            return true
        }

        func cancel() {
            lock.lock()
            isCancelled = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(throwing: CancellationError())
        }
    }

    private let limit: Int
    private var active = 0
    private var waitQueue: [WaitSlot] = []

    public init(limit: Int) { self.limit = max(1, limit) }

    public var currentLimit: Int {
        #if os(macOS) || os(iOS)
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled || info.thermalState == .critical {
            return 1
        } else if info.thermalState == .serious {
            return max(1, limit / 2)
        }
        #endif
        return limit
    }

    private func acquire() async throws {
        if active < currentLimit { active += 1; return }
        let slot = WaitSlot()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    slot.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if slot.install(continuation) {
                    waitQueue.append(slot)
                }
            }
        } onCancel: {
            slot.cancel()
        }
    }

    private func release() {
        active = max(0, active - 1)
        let allowed = currentLimit
        while active < allowed && !waitQueue.isEmpty {
            let slot = waitQueue.removeFirst()
            if slot.resume() {
                active += 1
            }
        }
    }

    public func withPermit<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        try await acquire()
        do {
            try Task.checkCancellation()
            let value = try await operation()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }
}
