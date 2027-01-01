import Foundation
import CoreGraphics
import Shared
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "RemoteInputInjector")

/// Marks events posted by this app so either event tap can pass them through
/// instead of swallowing the controller's own input.
public enum InjectionTag {
    public static let value: Int64 = 0x4D575332 // 'MWS2'
}

/// Injects the peer's input into this Mac while it is being controlled.
public final class RemoteInputInjector {

    private let lock = NSLock()
    private var cursor: CGPoint = .zero
    private let eventSource: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = InjectionTag.value
        return source
    }()

    public init() {}

    public func setCursor(_ point: CGPoint) {
        lock.lock()
        cursor = point
        lock.unlock()
    }

    /// Pure movement math, shared with tests (does not touch the real cursor).
    public static func moved(_ point: CGPoint, by dx: CGFloat, dy: CGFloat, in screen: CGRect) -> CGPoint {
        clamped(CGPoint(x: point.x + dx, y: point.y + dy), in: screen)
    }

    public static func clamped(_ point: CGPoint, in screen: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, screen.minX), screen.maxX),
                y: min(max(point.y, screen.minY), screen.maxY))
    }

    public func nextCursorPosition(by dx: CGFloat, dy: CGFloat, screen: CGRect) -> CGPoint {
        lock.lock()
        let moved = Self.moved(cursor, by: dx, dy: dy, in: screen)
        cursor = moved
        lock.unlock()
        return moved
    }

    @discardableResult
    public func warpCursor(by dx: CGFloat, dy: CGFloat, screen: CGRect) -> CGPoint {
        let position = nextCursorPosition(by: dx, dy: dy, screen: screen)
        CGWarpMouseCursorPosition(position)
        return position
    }

    public func warpCursor(by dx: Double, dy: Double, screens: [CGRect]) -> CGPoint {
        let position = lock.withLock {
            cursor = CursorBoundary.move(cursor, dx: dx, dy: dy, screens: screens)
            return cursor
        }
        CGWarpMouseCursorPosition(position)
        return position
    }

    public func postMouseMove(_ point: CGPoint) {
        CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved,
                mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    public func postMouseButton(_ button: MouseButton, pressed: Bool, at point: CGPoint) {
        let type: CGEventType
        switch (button, pressed) {
        case (.left, true): type = .leftMouseDown
        case (.left, false): type = .leftMouseUp
        case (.right, true): type = .rightMouseDown
        case (.right, false): type = .rightMouseUp
        case (.middle, true): type = .otherMouseDown
        case (.middle, false): type = .otherMouseUp
        }

        let cgButton: CGMouseButton
        switch button {
        case .left: cgButton = .left
        case .right: cgButton = .right
        case .middle: cgButton = .center
        }

        let event = CGEvent(mouseEventSource: eventSource, mouseType: type,
                            mouseCursorPosition: point, mouseButton: cgButton)
        event?.post(tap: .cghidEventTap)
    }

    public func postMouseDrag(_ button: MouseButton, at point: CGPoint) {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .left:
            type = .leftMouseDragged
            cgButton = .left
        case .right:
            type = .rightMouseDragged
            cgButton = .right
        case .middle:
            type = .otherMouseDragged
            cgButton = .center
        }

        let event = CGEvent(mouseEventSource: eventSource, mouseType: type,
                            mouseCursorPosition: point, mouseButton: cgButton)
        event?.post(tap: .cghidEventTap)
    }

    public func postKey(keyCode: UInt16, pressed: Bool, flags: KeyModifiers) {
        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: pressed) else {
            logger.warning("Could not create key event for \(keyCode)")
            return
        }

        var cgFlags = CGEventFlags()
        if flags.contains(.shift) { cgFlags.insert(.maskShift) }
        if flags.contains(.control) { cgFlags.insert(.maskControl) }
        if flags.contains(.option) { cgFlags.insert(.maskAlternate) }
        if flags.contains(.command) { cgFlags.insert(.maskCommand) }
        event.flags = cgFlags

        event.post(tap: .cghidEventTap)
    }

    public func postScroll(dx: Double, dy: Double, phase: UInt8) {
        guard dx.isFinite, dy.isFinite else { return }
        func pixels(_ value: Double) -> Int32 {
            Int32(min(max(value, Double(Int32.min)), Double(Int32.max)))
        }
        guard let event = CGEvent(scrollWheelEvent2Source: eventSource,
                                  units: .pixel,
                                  wheelCount: 2,
                                  wheel1: pixels(dy),
                                  wheel2: pixels(dx),
                                  wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
        event.post(tap: .cghidEventTap)
    }
}