import AppKit
import ApplicationServices
import CoreGraphics
import Shared

/// Routes input to the owner of an explicitly shared window. The local input
/// tap and the physical pointer are never involved in this mode.
@MainActor
final class SharedWindowInput {
    private let windowID: CGWindowID
    private let processID: pid_t
    private let application: AXUIElement
    private let source = CGEventSource(stateID: .privateState)
    private var marker: NSPanel?
    private var lastDragPoint: CGPoint?
    private var heldKeys = Set<UInt16>()

    init?(window: ShareableWindow) {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), let owner = window.scWindow.owningApplication else { return nil }
        windowID = window.windowID
        processID = owner.processID
        application = AXUIElementCreateApplication(owner.processID)
        AXUIElementSetMessagingTimeout(application, 0.08)
        source?.userData = InjectionTag.value
    }

    func apply(_ input: WindowInteraction) {
        switch input {
        case .hover(let position):
            guard let target = target(at: position) else {
                marker?.orderOut(nil)
                return
            }
            showMarker(at: target.point)

        case .button(let position, let down, let clicks):
            if !down {
                if let previous = lastDragPoint {
                    let point = target(at: position)?.point ?? previous
                    postMouse(.leftMouseUp, at: point, clicks: clicks)
                    lastDragPoint = nil
                }
                return
            }
            guard lastDragPoint == nil, let target = target(at: position),
                  isFocusedWindow(target.frame) else { return }
            lastDragPoint = target.point
            showMarker(at: target.point)
            postMouse(.leftMouseDown, at: target.point, clicks: clicks)

        case .drag(let position):
            guard lastDragPoint != nil, let target = target(at: position),
                  isFocusedWindow(target.frame) else {
                releaseMouse()
                return
            }
            lastDragPoint = target.point
            showMarker(at: target.point)
            postMouse(.leftMouseDragged, at: target.point)

        case .scroll(let position, let horizontal, let vertical):
            guard let target = target(at: position), isFocusedWindow(target.frame),
                  let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                      wheel1: vertical, wheel2: horizontal, wheel3: 0) else { return }
            showMarker(at: target.point)
            event.location = target.point
            post(event)

        case .key(let code, let down, let shift):
            // The source app must still have the shared window focused.
            if !down {
                if heldKeys.remove(code) != nil { postKey(code, down: false, shift: shift) }
                return
            }
            guard code < 128, let frame = visibleFrame(), isFocusedWindow(frame) else { return }
            heldKeys.insert(code)
            postKey(code, down: true, shift: shift)

        case .cancel:
            reset()
        }
    }

    func reset() {
        releaseMouse()
        for code in heldKeys { postKey(code, down: false, shift: false) }
        heldKeys.removeAll()
        marker?.orderOut(nil)
        marker = nil
    }

    private func post(_ event: CGEvent) {
        guard NSRunningApplication(processIdentifier: processID)?.isTerminated == false else { return }
        for field: CGEventField in [.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            event.setIntegerValueField(field, value: Int64(windowID))
        }
        event.postToPid(processID)
    }

    private func postMouse(_ type: CGEventType, at point: CGPoint, clicks: Int = 1) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(min(max(clicks, 1), 3)))
        post(event)
    }

    private func releaseMouse() {
        guard let point = lastDragPoint else { return }
        postMouse(.leftMouseUp, at: point)
        lastDragPoint = nil
    }

    private func postKey(_ code: UInt16, down: Bool, shift: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down),
              NSRunningApplication(processIdentifier: processID)?.isTerminated == false else { return }
        event.flags = shift ? .maskShift : []
        event.postToPid(processID)
    }

    private func showMarker(at point: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        let panel = marker ?? makeMarker()
        panel.setFrameOrigin(CGPoint(x: point.x, y: primary.frame.maxY - point.y - 22))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makeMarker() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 22, height: 22),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let view = NSImageView(image: NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: "协作指针")
                               ?? NSImage())
        view.contentTintColor = .systemBlue
        panel.contentView = view
        marker = panel
        return panel
    }

    private func visibleFrame() -> CGRect? {
        for entry in visibleWindows() where matches(entry) {
            return bounds(entry)
        }
        return nil
    }

    private func target(at position: WindowPoint) -> (point: CGPoint, frame: CGRect)? {
        guard position.isValid else { return nil }
        let windows = visibleWindows()
        guard let window = windows.first(where: matches), let frame = bounds(window), !frame.isEmpty else { return nil }
        let point = CGPoint(x: frame.minX + position.x * max(frame.width - 1, 0),
                            y: frame.minY + position.y * max(frame.height - 1, 0))
        // Do not forward clicks through an overlapping window or a modal sheet.
        let markerID = marker?.windowNumber
        guard let top = windows.first(where: {
            let number = $0[kCGWindowNumber as String] as? Int
            let alpha = $0[kCGWindowAlpha as String] as? Double ?? 1
            return alpha > 0 && (markerID == nil || number != markerID) && bounds($0)?.contains(point) == true
        }), matches(top) else { return nil }
        return (point, frame)
    }

    private func visibleWindows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    private func matches(_ info: [String: Any]) -> Bool {
        info[kCGWindowNumber as String] as? CGWindowID == windowID &&
            info[kCGWindowOwnerPID as String] as? pid_t == processID
    }

    private func bounds(_ info: [String: Any]) -> CGRect? {
        guard let data = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: data)
    }

    private func isFocusedWindow(_ expected: CGRect) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processID else { return false }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let window = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.08)
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, CFGetTypeID(position) == AXValueGetTypeID(),
              let size, CFGetTypeID(size) == AXValueGetTypeID() else { return false }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return false }
        return abs(expected.minX - origin.x) <= 2 && abs(expected.minY - origin.y) <= 2 &&
            abs(expected.width - dimensions.width) <= 2 && abs(expected.height - dimensions.height) <= 2
    }
}
