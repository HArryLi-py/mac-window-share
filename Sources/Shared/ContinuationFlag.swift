import Foundation

/// Thread-safe one-shot flag for guarding continuation resumption.
public final class ContinuationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}

    /// Returns true only on the first call; subsequent calls return false.
    public func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }
}
