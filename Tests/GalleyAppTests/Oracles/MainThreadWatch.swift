import Foundation

/// Asks the main thread for a sign of life every 10 ms, from a thread of its own.
final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAnswer = ContinuousClock.now
    private var longestBlock = Duration.zero
    private var longestPause = Duration.zero
    private var isRunning = true

    init() {
        Thread.detachNewThread { [self] in
            var last = ContinuousClock.now
            while lock.withLock({ isRunning }) {
                usleep(10_000)
                let now = ContinuousClock.now
                lock.withLock {
                    longestPause = max(longestPause, now - last - .milliseconds(10))
                    longestBlock = max(longestBlock, now - lastAnswer)
                }
                last = now
                DispatchQueue.main.async { [self] in
                    lock.withLock {
                        longestBlock = max(longestBlock, ContinuousClock.now - lastAnswer)
                        lastAnswer = .now
                    }
                }
            }
        }
    }

    /// `pause` is how long the machine let this thread wait too, which says nothing about Galley.
    func stop() -> (block: Duration, pause: Duration) {
        lock.withLock {
            isRunning = false
            return (max(longestBlock, ContinuousClock.now - lastAnswer), longestPause)
        }
    }
}
