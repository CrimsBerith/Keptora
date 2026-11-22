import Foundation

/// Bounded decode/IO admission. Cancelled queued work checks cancellation before
/// entering the operation and always gives its slot back.
public actor MediaWorkGate {
    public static let thumbnails = MediaWorkGate(limit: 4)
    private let limit: Int
    private var active = 0
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var waitOrder: [UUID] = []
    private var cancelledIDs: Set<UUID> = []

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
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if cancelledIDs.remove(id) != nil || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiting[id] = continuation
                waitOrder.append(id)
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelWait(id: id)
            }
        }
    }

    private func cancelWait(id: UUID) {
        if let cont = waiting.removeValue(forKey: id) {
            waitOrder.removeAll { $0 == id }
            cont.resume(throwing: CancellationError())
        } else {
            cancelledIDs.insert(id)
        }
    }

    private func release() {
        active = max(0, active - 1)
        let allowed = currentLimit
        while active < allowed && !waitOrder.isEmpty {
            let id = waitOrder.removeFirst()
            if let cont = waiting.removeValue(forKey: id) {
                active += 1
                cont.resume()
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
