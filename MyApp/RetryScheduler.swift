import Foundation

final class ReconnectBackoff {
    private var nextCeilingMs: Int64 = 1_000
    private let random: (Int64, Int64) -> Int64

    init(random: @escaping (Int64, Int64) -> Int64 = { from, until in Int64.random(in: from..<until) }) {
        self.random = random
    }

    func nextDelayMs() -> Int64 {
        let ceiling = nextCeilingMs
        nextCeilingMs = min(ceiling * 2, 30_000)
        return random(ceiling / 2, ceiling + 1)
    }

    func reset() {
        nextCeilingMs = 1_000
    }
}

final class RetryScheduler {
    private var task: Task<Void, Never>?
    private var token = 0
    private var closed = false

    private var isActive: Bool {
        guard let task else { return false }
        return !task.isCancelled
    }

    func schedule(_ delayMs: Int64, _ action: @escaping () -> Void) {
        if closed || isActive { return }
        token += 1
        let current = token
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            guard let self, !self.closed, self.token == current else { return }
            self.task = nil
            action()
        }
    }

    func cancel() {
        token += 1
        task?.cancel()
        task = nil
    }

    func close() {
        closed = true
        cancel()
    }
}
