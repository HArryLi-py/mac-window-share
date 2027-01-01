import Foundation
import AppKit
import CoreGraphics
import Shared

private let logger = Logger.shared

// MARK: - HostPointerCrossing

/// Monitors the mouse position on the Host and detects when the cursor crosses
/// the right edge of the shared window, triggering a seamless transition to the Client.
///
/// Uses polling via `NSEvent.mouseLocation` to avoid requiring accessibility permissions
/// for cursor tracking. The timer fires at ~60Hz for responsive edge detection.
public final class HostPointerCrossing: @unchecked Sendable {

    // MARK: - Constants

    /// Distance from the edge (in pixels) that triggers a crossing event.
    private let edgeThreshold: CGFloat = 5.0

    /// Timer interval for polling mouse position (~60Hz).
    private let pollInterval: TimeInterval = 1.0 / 60.0

    // MARK: - Private State

    private let lock = NSLock()
    private var timer: Timer?
    private var isCursorHidden = false

    /// The frame of the shared window in screen coordinates.
    private var windowFrame: CGRect?

    /// Whether crossing detection is currently active.
    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timer != nil
    }

    /// Called when the mouse crosses the right edge of the shared window.
    /// Parameter: normalized Y position (0.0–1.0, top-left origin).
    public var onCrossing: ((Double) -> Void)?

    // MARK: - Init / Deinit

    public init() {}

    deinit {
        stop()
    }

    // MARK: - Public API

    /// Start monitoring for edge crossing.
    /// - Parameters:
    ///   - windowFrame: The frame of the shared window in screen coordinates.
    public func start(windowFrame: CGRect) {
        stop()

        lock.lock()
        self.windowFrame = windowFrame
        lock.unlock()

        let newTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            self?.checkMousePosition()
        }
        // Ensure the timer fires even during scroll tracking
        RunLoop.current.add(newTimer, forMode: .common)

        lock.lock()
        self.timer = newTimer
        lock.unlock()

        logger.info("HostPointerCrossing started for window frame: \(String(describing: windowFrame))")
    }

    /// Stop monitoring for edge crossing.
    public func stop() {
        lock.lock()
        let currentTimer = timer
        timer = nil
        windowFrame = nil
        let wasHidden = isCursorHidden
        isCursorHidden = false
        lock.unlock()

        currentTimer?.invalidate()
        if wasHidden {
            CGDisplayShowCursor(CGMainDisplayID())
        }
        logger.info("HostPointerCrossing stopped")
    }

    /// Update the window frame (e.g., if the window moves or resizes).
    public func updateWindowFrame(_ frame: CGRect) {
        lock.lock()
        windowFrame = frame
        lock.unlock()
        logger.debug("HostPointerCrossing window frame updated: \(String(describing: frame))")
    }

    // MARK: - Coordinate Conversion (visible to tests)

    /// Converts an AppKit mouse location (origin at the bottom-left of the primary
    /// screen) into CG global coordinates (origin at the top-left), which is the
    /// space `CGWindowList` window frames live in.
    static func cgPoint(fromAppKit point: NSPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    /// Y position normalized to 0...1 inside the frame (0 = top edge), matching
    /// the value carried by `.mouseEnter` / `.mouseExit`.
    static func normalizedY(cgY: CGFloat, in frame: CGRect) -> Double {
        guard frame.height > 0 else { return 0 }
        return min(max(Double((cgY - frame.minY) / frame.height), 0), 1)
    }

    /// True when the point is within `threshold` of the frame's right edge and
    /// inside its vertical span (plus tolerance).
    static func isNearRightEdge(_ point: CGPoint, in frame: CGRect, threshold: CGFloat) -> Bool {
        let inVerticalRange = point.y >= frame.minY - threshold && point.y <= frame.maxY + threshold
        let nearEdge = point.x >= frame.maxX - threshold && point.x <= frame.maxX + threshold
        return inVerticalRange && nearEdge
    }

    // MARK: - Private

    /// Check the current mouse position and detect edge crossing.
    private func checkMousePosition() {
        lock.lock()
        let frame = windowFrame
        lock.unlock()

        guard let frame = frame else { return }

        // `NSEvent.mouseLocation` is AppKit (bottom-left origin) while `frame`
        // comes from CGWindowList (top-left origin) — flip Y before comparing.
        let primaryHeight = NSScreen.screens.first?.frame.height
            ?? NSScreen.main?.frame.height ?? 0
        let mouseLocation = Self.cgPoint(fromAppKit: NSEvent.mouseLocation,
                                         primaryScreenHeight: primaryHeight)

        guard Self.isNearRightEdge(mouseLocation, in: frame, threshold: edgeThreshold) else { return }

        let clampedY = Self.normalizedY(cgY: mouseLocation.y, in: frame)

        logger.info("Mouse crossed right edge at normalized Y: \(clampedY)")

        // Hide the cursor on the Host (only if not already hidden)
        if !isCursorHidden {
            CGDisplayHideCursor(CGMainDisplayID())
            isCursorHidden = true
        }

        // Warp cursor to the left edge of the screen to prevent re-triggering
        let mainScreen = NSScreen.main?.frame ?? frame
        let warpPoint = CGPoint(x: mainScreen.minX + 10, y: mouseLocation.y)
        CGWarpMouseCursorPosition(warpPoint)

        // Trigger the crossing callback
        onCrossing?(clampedY)
    }
}
