import Foundation
import AppKit
import Shared

private let logger = Logger.shared

// MARK: - InputCapture

/// Monitors local mouse and keyboard events, encodes them as `InputEvent`,
/// and sends them to the host via `ClientNetworkService`.
///
/// Mouse coordinates are normalized to 0.0–1.0 relative to the tracked view's bounds.
/// The monitor is properly removed on `stop()` or `deinit` to avoid leaks.
public final class InputCapture: @unchecked Sendable {

    // MARK: - Private State

    private let lock = NSLock()
    private var monitor: Any?
    private weak var trackedView: NSView?
    private weak var networkService: ClientNetworkService?

    // MARK: - Public Properties

    /// Whether the capture is currently active.
    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return monitor != nil
    }

    // MARK: - Init / Deinit

    public init() {}

    deinit {
        removeMonitor()
    }

    // MARK: - Public API

    /// Start capturing input events.
    /// - Parameters:
    ///   - view: The NSView whose bounds are used to normalize mouse coordinates.
    ///   - networkService: The network service used to send encoded input events.
    public func start(view: NSView, networkService: ClientNetworkService) {
        stop()

        // `mouseMoved` events are only delivered to a window that opts in. Without
        // this, the remote cursor never moves and edge-crossing never triggers.
        view.window?.acceptsMouseMovedEvents = true

        lock.lock()
        self.trackedView = view
        self.networkService = networkService
        lock.unlock()

        let eventMask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseUp,
            // While a button is held, AppKit sends *Dragged events instead of
            // mouseMoved — without these, dragging freezes the remote cursor.
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .keyDown,
            .keyUp
        ]

        let newMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            self?.handleEvent(event)
            return event // pass through, do not consume
        }

        lock.lock()
        self.monitor = newMonitor
        lock.unlock()

        logger.info("InputCapture started")
    }

    /// Stop capturing input events and remove the monitor.
    public func stop() {
        removeMonitor()
        logger.info("InputCapture stopped")
    }

    // MARK: - Event Handling

    private func handleEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved:
            handleMouseMove(event)
        case .leftMouseDown:
            handleMouseButton(event, button: .left, pressed: true)
        case .leftMouseUp:
            handleMouseButton(event, button: .left, pressed: false)
        case .rightMouseDown:
            handleMouseButton(event, button: .right, pressed: true)
        case .rightMouseUp:
            handleMouseButton(event, button: .right, pressed: false)
        case .otherMouseDown:
            handleMouseButton(event, button: .middle, pressed: true)
        case .otherMouseUp:
            handleMouseButton(event, button: .middle, pressed: false)
        case .leftMouseDragged:
            handleMouseDrag(event, button: .left)
        case .rightMouseDragged:
            handleMouseDrag(event, button: .right)
        case .otherMouseDragged:
            handleMouseDrag(event, button: .middle)
        case .keyDown:
            handleKey(event, pressed: true)
        case .keyUp:
            handleKey(event, pressed: false)
        default:
            break
        }
    }

    private func handleMouseMove(_ event: NSEvent) {
        guard let (nx, ny) = normalizedMousePosition(from: event) else { return }
        let inputEvent = InputEvent.mouse(x: nx, y: ny, button: .left, pressed: false)
        sendInputEvent(inputEvent)
    }

    private func handleMouseButton(_ event: NSEvent, button: MouseButton, pressed: Bool) {
        guard let (nx, ny) = normalizedMousePosition(from: event) else { return }
        let inputEvent = InputEvent.mouse(x: nx, y: ny, button: button, pressed: pressed)
        sendInputEvent(inputEvent)
    }

    private func handleMouseDrag(_ event: NSEvent, button: MouseButton) {
        guard let (nx, ny) = normalizedMousePosition(from: event) else { return }
        sendInputEvent(.mouseDrag(x: nx, y: ny, button: button))
    }

    private func handleKey(_ event: NSEvent, pressed: Bool) {
        let keyCode = event.keyCode
        let modifiers = convertModifiers(event.modifierFlags)
        let inputEvent = InputEvent.key(keyCode: keyCode, pressed: pressed, modifiers: modifiers)
        sendInputEvent(inputEvent)
    }

    // MARK: - Coordinate Normalization

    /// Returns the mouse position normalized to 0.0–1.0 relative to the tracked view's bounds.
    /// Returns nil if the view is no longer available or the point is outside the view.
    private func normalizedMousePosition(from event: NSEvent) -> (Double, Double)? {
        lock.lock()
        let view = trackedView
        lock.unlock()

        guard let view = view, view.window != nil else { return nil }

        // Convert window-space location to view-space
        let windowPoint = event.locationInWindow
        let viewPoint = view.convert(windowPoint, from: nil)

        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let nx = (viewPoint.x - bounds.origin.x) / bounds.width
        let ny = (viewPoint.y - bounds.origin.y) / bounds.height

        // Flip Y axis: AppKit origin is bottom-left, we want top-left = (0,0)
        let flippedY = 1.0 - ny

        // Clamp to 0.0...1.0
        let clampedX = min(max(Double(nx), 0.0), 1.0)
        let clampedY = min(max(Double(flippedY), 0.0), 1.0)

        return (clampedX, clampedY)
    }

    // MARK: - Modifier Conversion

    private func convertModifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var modifiers = KeyModifiers()
        if flags.contains(.shift) {
            modifiers.insert(.shift)
        }
        if flags.contains(.control) {
            modifiers.insert(.control)
        }
        if flags.contains(.option) {
            modifiers.insert(.option)
        }
        if flags.contains(.command) {
            modifiers.insert(.command)
        }
        return modifiers
    }

    // MARK: - Sending

    private func sendInputEvent(_ event: InputEvent) {
        lock.lock()
        let service = networkService
        lock.unlock()

        guard let service = service else { return }

        var data = Data()
        data.append(MessageType.input.rawValue)
        data.append(event.encode())
        service.send(data: data)
    }

    // MARK: - Cleanup

    private func removeMonitor() {
        lock.lock()
        let currentMonitor = monitor
        monitor = nil
        trackedView = nil
        networkService = nil
        lock.unlock()

        if let m = currentMonitor {
            NSEvent.removeMonitor(m)
        }
    }
}
