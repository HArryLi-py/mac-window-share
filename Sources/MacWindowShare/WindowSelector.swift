import ScreenCaptureKit
import AppKit
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "WindowSelector")

/// Information about a connected display.
public struct DisplayInfo: Identifiable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let frame: CGRect
    public let isMain: Bool

    /// A user-friendly label for the display (e.g. "Display 1 (Main) — 2560×1440").
    public var label: String {
        let mainTag = isMain ? " (Main)" : ""
        let size = "\(Int(frame.width))×\(Int(frame.height))"
        return "\(name)\(mainTag) — \(size)"
    }
}

public struct ShareableWindow: Identifiable {
    public let id = UUID()
    public let windowID: CGWindowID
    public let title: String
    public let ownerName: String
    public let frame: CGRect
    /// The display ID that this window primarily resides on, or nil if undetermined.
    public let displayID: CGDirectDisplayID?
    internal let scWindow: SCWindow
}

public enum WindowSelector {
    /// Enumerate all connected displays using NSScreen.screens.
    public static func listDisplays() -> [DisplayInfo] {
        let screens = NSScreen.screens
        return screens.enumerated().map { index, screen in
            let deviceDescription = screen.deviceDescription
            let displayID = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
            let isMain = screen === NSScreen.main
            let name = screen.localizedName.isEmpty ? "Display \(index + 1)" : screen.localizedName
            return DisplayInfo(
                id: displayID,
                name: name,
                frame: screen.frame,
                isMain: isMain
            )
        }
    }

    /// Determine which display a window primarily resides on by finding the display
    /// with the largest intersection area with the window frame.
    public static func displayID(for windowFrame: CGRect, displays: [DisplayInfo]) -> CGDirectDisplayID? {
        var bestID: CGDirectDisplayID?
        var bestArea: CGFloat = 0

        for display in displays {
            let intersection = windowFrame.intersection(display.frame)
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestID = display.id
            }
        }

        // Fall back to the main display if no intersection found
        return bestID ?? displays.first(where: { $0.isMain })?.id ?? displays.first?.id
    }

    /// Whether a window is a real, shareable app window.
    ///
    /// `SCShareableContent` also returns menu-bar extras, panels, tiny helper
    /// windows and our own windows. Sharing those is never useful (and sharing
    /// our own video view would mirror the stream forever).
    public static func isShareable(_ window: SCWindow) -> Bool {
        guard let app = window.owningApplication else { return false }
        guard app.processID != ProcessInfo.processInfo.processIdentifier else { return false }
        guard window.windowLayer == 0, window.isOnScreen else { return false }
        return window.frame.width >= 120 && window.frame.height >= 80
    }

    public static func listWindows() async -> [ShareableWindow] {
        let displays = listDisplays()

        do {
            let content = try await SCShareableContent.current
            return content.windows.filter { isShareable($0) }.map { window in
                let winDisplayID = displayID(for: window.frame, displays: displays)
                return ShareableWindow(
                    windowID: window.windowID,
                    title: window.title ?? "Untitled",
                    ownerName: window.owningApplication?.applicationName ?? "Unknown",
                    frame: window.frame,
                    displayID: winDisplayID,
                    scWindow: window
                )
            }
        } catch {
            logger.error("Failed to enumerate windows: \(error.localizedDescription, privacy: .public)")
            logger.error("Screen Recording permission may be required. Check System Settings > Privacy & Security > Screen Recording.")
            return []
        }
    }
}
