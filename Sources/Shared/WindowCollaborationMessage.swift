import Foundation

/// Coordinates are measured from the top-left of the decoded video image.
public struct WindowPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isValid: Bool {
        (0...1).contains(x) && (0...1).contains(y)
    }
}

public enum WindowInteraction: Codable, Equatable, Sendable {
    case hover(WindowPoint)
    case button(WindowPoint, down: Bool, clicks: Int)
    case drag(WindowPoint)
    case scroll(WindowPoint, horizontal: Int32, vertical: Int32)
    case key(UInt16, down: Bool, shift: Bool)
    case cancel
}

public enum WindowCollaborationMessage: Codable, Equatable, Sendable {
    case permission(UUID?)
    case input(UUID, WindowInteraction)

    public func encode() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decode(from payload: Data) -> Self? {
        guard payload.count <= 1024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: payload)
    }
}
