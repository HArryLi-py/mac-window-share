import Foundation
import AppKit
import CoreGraphics
import Shared

private let logger = Logger.shared

// MARK: - ClientPointerCrossing

/// Monitors the mouse position on the Client and detects when the cursor crosses
/// the left edge of the video view, triggering a seamless transition back to the Host.
///
/// Uses `NSEvent.addLocalMonitorForEvents` to track mouse movement within the Client app.
public final class ClientPointerCrossing: @unchecked Sendable {

    // MARK: - Constants

    /// Distance from the edge (in pixels) that triggers a crossing event.
    private let edgeThreshold: CGFloat = 5.0

    // MARK: - Private State

    private let lock = NSLock()
    private var monitor: Any?
    private weak var trackedView: NSView?
    private var isCursorHidden = false

    /// Whether crossing detection is currently active.
    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return monitor != nil
    }

    /// Called when the mouse crosses the left edge of the video view.
    /// Parameter: normalized Y position (0.0–1.0, top-left origin).
    public var onCrossing: ((Double) -> Void)?

    // MARK: - Init / Deinit

    public init() {}

    deinit {
        removeMonitor()
    }

    // MARK: - Public API

    /// Start monitoring for edge crossing.
    /// - Parameters:
    ///   - view: The NSView (video view) whose left edge triggers crossing back to the Host.
    public func start(view: NSView) {
        stop()

        // `mouseMoved` events are only delivered to a window that opts in.
        view.window?.acceptsMouseMovedEvents = true

        lock.lock()
        self.trackedView = view
        lock.unlock()

        let eventMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

        let newMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            self?.handleMouseMove(event)
            return event // pass through, do not consume
        }

        lock.lock()
        self.monitor = newMonitor
        lock.unlock()

        logger.info("ClientPointerCrossing started")
    }

    /// Stop monitoring for edge crossing.
    public func stop() {
        removeMonitor()
        logger.info("ClientPointerCrossing stopped")
    }

    // MARK: - Event Handling

    private func handleMouseMove(_ event: NSEvent) {
        lock.lock()
        let view = trackedView
        lock.unlock()

        guard let view = view, view.window != nil else { return }

        // Convert window-space location to view-space
        let windowPoint = event.locationInWindow
        let viewPoint = view.convert(windowPoint, from: nil)

        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        // Check if mouse is near the left edge of the view
        let nearLeftEdge = viewPoint.x <= bounds.minX + edgeThreshold &&
                          viewPoint.x >= bounds.minX - edgeThreshold

        // Check if mouse is within the view's vertical bounds
        let inVerticalRange = viewPoint.y >= bounds.minY && viewPoint.y <= bounds.maxY

        guard nearLeftEdge && inVerticalRange else { return }

        // Calculate normalized Y position (0.0–1.0, top-left origin)
        let ny = (viewPoint.y - bounds.minY) / bounds.height
        let flippedY = 1.0 - Double(ny)
        let clampedY = min(max(flippedY, 0.0), 1.0)

        logger.info("Mouse crossed left edge at normalized Y: \(clampedY)")

        // Hide the cursor on the Client (only if not already hidden)
        if !isCursorHidden {
            CGDisplayHideCursor(CGMainDisplayID())
            isCursorHidden = true
        }

        // Move the cursor away from the left edge so the detector doesn't re-fire.
        if let window = view.window {
            let awayPoint = view.convert(CGPoint(x: view.bounds.midX, y: viewPoint.y), to: nil)
            CGWarpMouseCursorPosition(window.convertPoint(toScreen: awayPoint))
        }

        // Trigger the crossing callback
        onCrossing?(clampedY)
    }

    // MARK: - Cleanup

    private func removeMonitor() {
        lock.lock()
        let currentMonitor = monitor
        monitor = nil
        trackedView = nil
        let wasHidden = isCursorHidden
        isCursorHidden = false
        lock.unlock()

        if let m = currentMonitor {
            NSEvent.removeMonitor(m)
        }
        if wasHidden {
            CGDisplayShowCursor(CGMainDisplayID())
        }
    }
}
