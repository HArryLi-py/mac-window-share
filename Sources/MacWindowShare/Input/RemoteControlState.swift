import Foundation

public enum ControlRole: Equatable, Sendable {
    case idle
    case controlling
    case controlled
}

/// Ensures only one direction of remote control is active at a time.
public struct RemoteControlState: Equatable, Sendable {
    public private(set) var role: ControlRole = .idle

    public init() {}

    public var isIdle: Bool { role == .idle }

    public mutating func beginControlling() -> Bool {
        guard role == .idle else { return false }
        role = .controlling
        return true
    }

    public mutating func beginControlled() -> Bool {
        guard role == .idle else { return false }
        role = .controlled
        return true
    }

    public mutating func end() {
        role = .idle
    }
}