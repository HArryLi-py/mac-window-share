import CoreGraphics
import Foundation
import Shared
import os.log

private let logger = os.Logger(subsystem: "com.macwindowshare", category: "InputInjector")

/// Receives normalized InputEvents from a remote client and posts them
/// as CGEvents to the host's target window.
///
/// Mouse coordinates are normalized to 0.0–1.0 relative to the target
/// window's frame. This class scales them to absolute screen coordinates
/// before creating the CGEvent.
public final class InputInjector {

    // MARK: - Public API

    private let lock = NSLock()
    private var _targetWindowID: CGWindowID?

    public init() {}

    /// Set the window that will receive injected input events.
    public func setTarget(windowID: CGWindowID) {
        lock.lock()
        _targetWindowID = windowID
        lock.unlock()
        logger.info("Input injection target set to window ID: \(windowID)")
    }

    /// Decode and inject an input event into the target window.
    /// - Returns: `true` if the event was posted successfully.
    @discardableResult
    public func inject(event: InputEvent) -> Bool {
        guard PermissionChecker.checkAccessibility() else {
            logger.warning("Accessibility permission not granted — cannot inject input")
            return false
        }
        lock.lock()
        let windowID = _targetWindowID
        lock.unlock()
        guard let windowID = windowID else {
            logger.warning("No target window set — call setTarget(windowID:) first")
            return false
        }

        switch event {
        case .mouse(let nx, let ny, let button, let pressed):
            return injectMouse(normalizedX: nx, normalizedY: ny,
                               button: button, pressed: pressed,
                               windowID: windowID)
        case .mouseDrag(let nx, let ny, let button):
            return injectMouseDrag(normalizedX: nx, normalizedY: ny,
                                   button: button, windowID: windowID)
        case .key(let keyCode, let pressed, let modifiers):
            return injectKey(keyCode: keyCode, pressed: pressed, modifiers: modifiers)
        }
    }

    // MARK: - Internal helpers (visible to tests)

    /// Scale normalized (0–1) coordinates to the window's absolute screen frame.
    func scaleToWindow(normalizedX: Double, normalizedY: Double, frame: CGRect) -> CGPoint {
        let clampedX = min(max(normalizedX, 0.0), 1.0)
        let clampedY = min(max(normalizedY, 0.0), 1.0)
        let x = frame.origin.x + CGFloat(clampedX) * frame.width
        let y = frame.origin.y + CGFloat(clampedY) * frame.height
        return CGPoint(x: x, y: y)
    }

    /// Map a button to the CGEventType used for drag moves.
    func cgDragEventType(for button: MouseButton) -> CGEventType {
        switch button {
        case .left:   return .leftMouseDragged
        case .right:  return .rightMouseDragged
        case .middle: return .otherMouseDragged
        }
    }

    /// Map a MouseButton + pressed state to the corresponding CGEventType.
    func cgEventType(for button: MouseButton, pressed: Bool) -> CGEventType {
        switch (button, pressed) {
        case (.left, true):   return .leftMouseDown
        case (.left, false):  return .leftMouseUp
        case (.right, true):  return .rightMouseDown
        case (.right, false): return .rightMouseUp
        case (.middle, true): return .otherMouseDown
        case (.middle, false): return .otherMouseUp
        }
    }

    /// Map a protocol MouseButton to CGMouseButton.
    func cgMouseButton(for button: MouseButton) -> CGMouseButton {
        switch button {
        case .left:   return .left
        case .right:  return .right
        case .middle: return .center
        }
    }

    /// Convert protocol KeyModifiers to CGEventFlags.
    func cgEventFlags(for modifiers: KeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift)   { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option)  { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    /// Create a CGEvent for a mouse action (does not post it).
    func createMouseEvent(type: CGEventType, point: CGPoint, button: CGMouseButton) -> CGEvent? {
        return CGEvent(mouseEventSource: nil,
                       mouseType: type,
                       mouseCursorPosition: point,
                       mouseButton: button)
    }

    /// Create a CGEvent for a keyboard action (does not post it).
    func createKeyEvent(keyCode: UInt16, keyDown: Bool) -> CGEvent? {
        return CGEvent(keyboardEventSource: nil,
                       virtualKey: keyCode,
                       keyDown: keyDown)
    }

    // MARK: - Private

    private func injectMouse(normalizedX: Double, normalizedY: Double,
                            button: MouseButton, pressed: Bool,
                            windowID: CGWindowID) -> Bool {
        guard let frame = Self.fetchWindowFrame(for: windowID) else {
            logger.error("Failed to fetch frame for window \(windowID)")
            return false
        }

        let point = scaleToWindow(normalizedX: normalizedX, normalizedY: normalizedY, frame: frame)
        let eventType = cgEventType(for: button, pressed: pressed)
        let mouseButton = cgMouseButton(for: button)

        guard let cgEvent = createMouseEvent(type: eventType, point: point, button: mouseButton) else {
            logger.error("Failed to create CGEvent for mouse")
            return false
        }
        cgEvent.post(tap: .cghidEventTap)
        logger.debug("Injected \(String(describing: eventType)) at (\(point.x), \(point.y)) button=\(String(describing: mouseButton))")
        return true
    }

    private func injectMouseDrag(normalizedX: Double, normalizedY: Double,
                                 button: MouseButton, windowID: CGWindowID) -> Bool {
        guard let frame = Self.fetchWindowFrame(for: windowID) else {
            logger.error("Failed to fetch frame for window \(windowID)")
            return false
        }

        let point = scaleToWindow(normalizedX: normalizedX, normalizedY: normalizedY, frame: frame)
        guard let cgEvent = createMouseEvent(type: cgDragEventType(for: button),
                                             point: point,
                                             button: cgMouseButton(for: button)) else {
            logger.error("Failed to create CGEvent for mouse drag")
            return false
        }
        cgEvent.post(tap: .cghidEventTap)
        return true
    }

    private func injectKey(keyCode: UInt16, pressed: Bool, modifiers: KeyModifiers) -> Bool {
        guard let cgEvent = createKeyEvent(keyCode: keyCode, keyDown: pressed) else {
            logger.error("Failed to create CGEvent for key")
            return false
        }
        let flags = cgEventFlags(for: modifiers)
        if !flags.isEmpty {
            cgEvent.flags = flags
        }
        cgEvent.post(tap: .cghidEventTap)
        logger.debug("Injected key keyCode=\(keyCode) down=\(pressed) flags=\(flags.rawValue)")
        return true
    }

    /// Look up the current screen-space frame for a given window ID.
    static func fetchWindowFrame(for windowID: CGWindowID) -> CGRect? {
        guard let infoList = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID)
                as? [[String: Any]] else {
            return nil
        }
        guard let info = infoList.first,
              let boundsDict = info[kCGWindowBounds as String] as? [String: Any] else {
            return nil
        }
        let x      = boundsDict["X"]      as? CGFloat ?? 0
        let y      = boundsDict["Y"]      as? CGFloat ?? 0
        let width  = boundsDict["Width"]  as? CGFloat ?? 0
        let height = boundsDict["Height"] as? CGFloat ?? 0
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
