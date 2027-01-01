import Foundation
import os

// MARK: - Role

/// The role this app instance is currently acting as.
public enum Role: Equatable, Sendable {
    case host
    case client
    case both
}

// MARK: - RoleManager

/// Manages the current role of the unified app.
/// Both Host and Client modes can be active simultaneously via `.both`.
public class RoleManager: ObservableObject {
    @Published public var currentRole: Role = .host

    public init() {}

    /// Switch the app to a new role.
    public func switchRole(to role: Role) {
        Logger.shared.log("RoleManager: switching role from \(String(describing: self.currentRole)) to \(String(describing: role))")
        currentRole = role
    }
}
