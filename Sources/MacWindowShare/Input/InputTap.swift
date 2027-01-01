import Foundation
import CoreGraphics
import AppKit
import Shared
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "InputTap")

/// Global input tap used in two modes:
/// - `.capture`: the controller swallows its local input and reports deltas,
///   buttons, keys and scroll so they can be forwarded to the peer.
/// - `.lock`: the controlled machine swallows its local input while the peer
///   drives it; `⌃⌥Esc` always escapes.
public final class InputTap {

    public enum Mode {
        case capture
        case lock
    }

    public var onMouseDelta: ((Double, Double) -> Void)?
    public var onButton: ((MouseButton, Bool) -> Void)?
    public var onKey: ((UInt16, Bool, KeyModifiers) -> Void)?
    public var onScroll: ((Double, Double, UInt8) -> Void)?
    public var onEscape: (() -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var mode: Mode = .capture

    public init() {}

    deinit {
        stop()
    }

    @discardableResult
    public func start(mode: Mode) -> Bool {
        stop()

        guard PermissionChecker.checkAccessibility() else {
            logger.warning("Accessibility permission missing — input tap not started")
            return false
        }
        self.mode = mode

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.eventMask(),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let tapObject = Unmanaged<InputTap>.fromOpaque(refcon).takeUnretainedValue()
                return tapObject.handle(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            logger.warning("Could not create the event tap")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let currentRunLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.runLoopSource = source
        self.runLoop = currentRunLoop
        return true
    }

    public func stop() {
        if let source = runLoopSource, let runLoop = runLoop {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        runLoopSource = nil
        runLoop = nil
        tap = nil
    }

    // MARK: - Pure helpers

    /// Events posted by our own injector must never be swallowed by either tap —
/// otherwise the controlled Mac eats the controller's clicks and keys.
public static func isInjectedEvent(userData: Int64) -> Bool {
        userData == InjectionTag.value
    }

    public static func isEscapeHotkey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        keyCode == 53
            && flags.contains(.maskControl)
            && flags.contains(.maskAlternate)
    }

    /// For a `flagsChanged` event: the new pressed state of that modifier key,
/// or nil when the key is not a modifier.
public static func modifierPressed(for keyCode: UInt16, flags: CGEventFlags) -> Bool? {
        switch keyCode {
        case 56, 60: return flags.contains(.maskShift)
        case 59, 62: return flags.contains(.maskControl)
        case 58, 61: return flags.contains(.maskAlternate)
        case 55, 54: return flags.contains(.maskCommand)
        case 57: return flags.contains(.maskAlphaShift)
        default: return nil
        }
    }

    public static func keyModifiers(from flags: CGEventFlags) -> KeyModifiers {
        var modifiers = KeyModifiers()
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        return modifiers
    }

    // MARK: - Event handling

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passThrough = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    // The tap cannot be revived — release control as a fail-safe.
                    onEscape?()
                }
            }
            return passThrough
        }

        if Self.isInjectedEvent(userData: event.getIntegerValueField(.eventSourceUserData)) {
            return passThrough
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if (type == .keyDown || type == .keyUp),
           Self.isEscapeHotkey(keyCode: keyCode, flags: event.flags) {
            if type == .keyDown { onEscape?() }
            return nil
        }

        switch mode {
        case .lock:
            return nil

        case .capture:
            switch type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                onMouseDelta?(event.getDoubleValueField(.mouseEventDeltaX),
                              event.getDoubleValueField(.mouseEventDeltaY))
                return nil

            case .leftMouseDown:
                onButton?(.left, true); return nil
            case .leftMouseUp:
                onButton?(.left, false); return nil
            case .rightMouseDown:
                onButton?(.right, true); return nil
            case .rightMouseUp:
                onButton?(.right, false); return nil
            case .otherMouseDown:
                onButton?(.middle, true); return nil
            case .otherMouseUp:
                onButton?(.middle, false); return nil

            case .scrollWheel:
                let phase = UInt8(clamping: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase)))
                onScroll?(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
                          event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),
                          phase)
                return nil

            case .keyDown:
                onKey?(keyCode, true, Self.keyModifiers(from: event.flags))
                return nil
            case .keyUp:
                onKey?(keyCode, false, Self.keyModifiers(from: event.flags))
                return nil

            case .flagsChanged:
                if let pressed = Self.modifierPressed(for: keyCode, flags: event.flags) {
                    onKey?(keyCode, pressed, Self.keyModifiers(from: event.flags))
                }
                return nil

            default:
                return passThrough
            }
        }
    }

    private static func eventMask() -> CGEventMask {
        let types: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .scrollWheel, .keyDown, .keyUp, .flagsChanged
        ]
        return types.reduce(CGEventMask(0)) { mask, type in
            mask | (CGEventMask(1) << CGEventMask(type.rawValue))
        }
    }
}