import Foundation

/// Fires once when the cursor has stayed at the takeover edge for `dwell`,
/// then re-arms only after the cursor leaves the edge.
public struct EdgeTakeoverDetector {

    public let dwell: TimeInterval
    private var fired = false
    private var insideSince: Date?

    public init(dwell: TimeInterval = 0.25) {
        self.dwell = dwell
    }

    public mutating func update(isAtEdge: Bool, now: Date = Date()) -> Bool {
        guard isAtEdge else {
            fired = false
            insideSince = nil
            return false
        }
        guard !fired else { return false }
        if insideSince == nil {
            insideSince = now
        }
        if let start = insideSince, now.timeIntervalSince(start) >= dwell {
            insideSince = nil
            fired = true
            return true
        }
        return false
    }
}

public enum InputMath {
    public static func scaledDelta(_ value: Double, sensitivity: Double) -> Double {
        value * sensitivity
    }
}