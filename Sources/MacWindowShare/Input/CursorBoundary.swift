import AppKit
import ColorSync
import CoreGraphics
import Shared

/// Edge detection for the screen boundary shared with the peer.
///
/// The cursor enters the peer at the configured edge and leaves through the
/// same edge, so this is used for both directions.
public struct CursorBoundary {

    static let displayPreferenceKey = "linkedDisplayUUID"

    /// NSScreen supplies the active desktop order, Quartz supplies the
    /// top-left origin and downward-positive Y used by CGEvent.location.
    @MainActor
    public static func screenFrames() -> [CGRect] {
        let frames = NSScreen.screens.compactMap { screen -> CGRect? in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let id = screen.deviceDescription[key] as? CGDirectDisplayID else { return nil }
            let frame = CGDisplayBounds(id)
            return frame.isEmpty ? nil : frame
        }
        return frames.isEmpty ? [CGDisplayBounds(CGMainDisplayID())] : frames
    }

    @MainActor
    public static func linkedScreen(edge: PeerSide) -> CGRect {
        let frames = screenFrames()
        var preferred: CGRect?
        if let value = UserDefaults.standard.string(forKey: displayPreferenceKey),
           !value.isEmpty, let uuid = CFUUIDCreateFromString(nil, value as CFString) {
            let id = CGDisplayGetDisplayIDFromUUID(uuid)
            if id != kCGNullDirectDisplay, CGDisplayIsActive(id) != 0 {
                preferred = CGDisplayBounds(id)
            }
        }
        return linkedFrame(edge: edge, screens: frames, preferred: preferred)
            ?? CGDisplayBounds(CGMainDisplayID())
    }

    /// Keep the first screen (normally the primary) when outer edges align.
    static func linkedFrame(edge: PeerSide, screens: [CGRect], preferred: CGRect?) -> CGRect? {
        if let preferred, screens.contains(preferred) { return preferred }
        switch edge {
        case .left:
            return screens.min { $0.minX < $1.minX }
        case .right:
            return screens.min { $0.maxX > $1.maxX }
        }
    }

    /// Project onto each display separately so gaps in the desktop are excluded.
    public static func move(_ point: CGPoint, dx: Double, dy: Double, screens: [CGRect]) -> CGPoint {
        let target = CGPoint(x: point.x + dx, y: point.y + dy)
        guard target.x.isFinite, target.y.isFinite else { return point }

        var nearest = point
        var bestDistance = CGFloat.infinity
        for screen in screens where !screen.isEmpty {
            let candidate = RemoteInputInjector.clamped(target, in: screen)
            if candidate == target { return target }
            let distance = hypot(candidate.x - target.x, candidate.y - target.y)
            if distance < bestDistance {
                nearest = candidate
                bestDistance = distance
            }
        }
        return nearest
    }

    public static func isAtExitEdge(_ point: CGPoint,
                                    screen: CGRect,
                                    edge: PeerSide,
                                    threshold: CGFloat = 2) -> Bool {
        let inVerticalRange = point.y >= screen.minY - threshold
            && point.y <= screen.maxY + threshold
        guard inVerticalRange else { return false }

        switch edge {
        case .left:
            return point.x <= screen.minX + threshold && point.x >= screen.minX - threshold
        case .right:
            return point.x >= screen.maxX - threshold && point.x <= screen.maxX + threshold
        }
    }
}
