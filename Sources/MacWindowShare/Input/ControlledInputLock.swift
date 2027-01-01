import Foundation
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "ControlledInputLock")

/// Locks this Mac's local mouse/keyboard while the peer drives it.
///
/// The lock is deliberately fragile in the safe direction: any failure to keep
/// the tap alive releases it, and `⌃⌥Esc` always escapes.
public final class ControlledInputLock {

    public var onForcedRelease: (() -> Void)?

    public var isEngaged: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isEngaged
    }

    private let lock = NSLock()
    private var _isEngaged = false
    private let tap = InputTap()

    public init() {}

    @discardableResult
    public func engage(reason: String) -> Bool {
        lock.lock()
        if _isEngaged {
            lock.unlock()
            return true
        }
        lock.unlock()

        tap.onEscape = { [weak self] in
            guard let self else { return }
            self.release()
            self.onForcedRelease?()
        }

        guard tap.start(mode: .lock) else {
            logger.warning("Could not engage controlled input lock (\(reason, privacy: .public))")
            return false
        }

        lock.lock()
        _isEngaged = true
        lock.unlock()
        logger.info("Controlled input locked (\(reason, privacy: .public))")
        return true
    }

    public func release() {
        lock.lock()
        let wasEngaged = _isEngaged
        _isEngaged = false
        lock.unlock()

        tap.stop()
        if wasEngaged {
            logger.info("Controlled input lock released")
        }
    }

    /// The lock may only survive while the control session is healthy.
    public static func shouldRemainLocked(controlActive: Bool,
                                          connectionAlive: Bool,
                                          heartbeatFresh: Bool) -> Bool {
        controlActive && connectionAlive && heartbeatFresh
    }

    /// A peer that stops sending heartbeats (crash, power loss) must not keep
    /// this Mac's input locked until TCP times out.
    public static func isHeartbeatFresh(lastHeartbeat: Date,
                                        now: Date = Date(),
                                        timeout: TimeInterval = 5) -> Bool {
        now.timeIntervalSince(lastHeartbeat) < timeout
    }
}