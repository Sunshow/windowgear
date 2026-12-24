import Foundation

/// One selection or gesture. Writes to the same window share a serial AX queue.
/// Superseded interactions also drop their queued UI work.
final class WindowInteraction: @unchecked Sendable {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var cancelled = false
    private var trackingEnded = false
    private var focusAllowed = true
    private var pendingFrame: (@Sendable () -> Void)?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    var isCurrent: Bool { lock.withLock { !cancelled } }
    var isTracking: Bool { lock.withLock { !cancelled && !trackingEnded } }

    func endTracking() {
        lock.withLock { trackingEnded = true }
    }

    func whileTracking(_ work: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common, .eventTracking]) { [weak self] in
            guard self?.isTracking == true else { return }
            MainActor.assumeIsolated { work() }
        }
    }

    /// A click in another app ends any right to retry focus, even if a placement
    /// is still in flight. Its geometry can still be recorded.
    var mayRaise: Bool { lock.withLock { !cancelled && focusAllowed } }

    func relinquishFocus() {
        lock.withLock { focusAllowed = false }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            pendingFrame = nil
        }
    }

    func perform(after delay: TimeInterval = 0, _ work: @escaping @Sendable () -> Void) {
        let run: @Sendable () -> Void = { [weak self] in
            guard self?.isCurrent == true else { return }
            work()
        }
        if delay > 0 {
            queue.asyncAfter(deadline: .now() + delay, execute: run)
        } else {
            queue.async(execute: run)
        }
    }

    /// Order the read after preceding writes without holding up the next drag
    /// or selection if the target application is slow to answer.
    func inspect(after delay: TimeInterval = 0, _ work: @escaping @Sendable () -> Void) {
        perform(after: delay) { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard self?.isCurrent == true else { return }
                work()
            }
        }
    }

    func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard self?.isCurrent == true else { return }
            work()
        }
    }

    /// There is at most one write in progress and one pending. Taking a single
    /// frame per queue entry keeps mouse-up verification ordered after the last write.
    func scheduleFrame(_ apply: @escaping @Sendable () -> Void) {
        let enqueue = lock.withLock {
            guard !cancelled else { return false }
            let empty = pendingFrame == nil
            pendingFrame = apply
            return empty
        }
        guard enqueue else { return }
        perform { [weak self] in
            guard let self else { return }
            let frame = self.lock.withLock {
                defer { self.pendingFrame = nil }
                return self.pendingFrame
            }
            frame?()
        }
    }
}
