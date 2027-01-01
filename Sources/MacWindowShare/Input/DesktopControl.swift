import AppKit
import Shared

/// Only this boundary changes the local Mac's input routing and cursor.
@MainActor
protocol DesktopControl: AnyObject {
    var tap: InputTap { get }
    var position: CGPoint { get }
    func startCapture(at center: CGPoint) -> Bool
    func stopCapture(returningTo point: CGPoint)
    func engage(at point: CGPoint, peerName: String, onEscape: @escaping () -> Void) -> Bool
    func release()
    func move(dx: Double, dy: Double, dragging: MouseButton?) -> CGPoint
    func button(_ button: MouseButton, pressed: Bool)
    func key(_ code: UInt16, pressed: Bool, modifiers: KeyModifiers)
    func scroll(dx: Double, dy: Double, phase: UInt8)
}

@MainActor
final class MacDesktopControl: DesktopControl {
    let tap = InputTap()
    private let inputLock = ControlledInputLock()
    private let injector = RemoteInputInjector()
    private var hiddenWindows: [NSWindow] = []
    private var banner: NSPanel?
    private var cursorHidden = false

    var position: CGPoint {
        let screen = CGDisplayBounds(CGMainDisplayID())
        return CGEvent(source: nil)?.location ?? CGPoint(x: screen.midX, y: screen.midY)
    }

    func startCapture(at center: CGPoint) -> Bool {
        guard tap.start(mode: .capture) else { return false }
        CGWarpMouseCursorPosition(center)
        cursorHidden = CGDisplayHideCursor(CGMainDisplayID()) == .success
        return true
    }

    func stopCapture(returningTo point: CGPoint) {
        tap.stop()
        CGWarpMouseCursorPosition(point)
        if cursorHidden {
            CGDisplayShowCursor(CGMainDisplayID())
            cursorHidden = false
        }
    }

    func engage(at point: CGPoint, peerName: String, onEscape: @escaping () -> Void) -> Bool {
        inputLock.onForcedRelease = onEscape
        guard inputLock.engage(reason: "remote control") else { return false }
        injector.setCursor(point)
        CGWarpMouseCursorPosition(point)
        hiddenWindows = NSApplication.shared.windows.filter { $0.isVisible && !$0.isMiniaturized }
        for window in hiddenWindows { window.orderOut(nil) }
        let panel = ControlBannerPanel(peerName: peerName)
        panel.orderFrontRegardless()
        banner = panel
        return true
    }

    func release() {
        inputLock.release()
        banner?.orderOut(nil)
        banner = nil
        for window in hiddenWindows { window.orderFront(nil) }
        hiddenWindows.removeAll()
    }

    func move(dx: Double, dy: Double, dragging: MouseButton?) -> CGPoint {
        let point = injector.warpCursor(by: dx, dy: dy, screens: CursorBoundary.screenFrames())
        if let dragging {
            injector.postMouseDrag(dragging, at: point)
        } else {
            injector.postMouseMove(point)
        }
        return point
    }

    func button(_ button: MouseButton, pressed: Bool) {
        injector.postMouseButton(button, pressed: pressed, at: position)
    }

    func key(_ code: UInt16, pressed: Bool, modifiers: KeyModifiers) {
        injector.postKey(keyCode: code, pressed: pressed, flags: modifiers)
    }

    func scroll(dx: Double, dy: Double, phase: UInt8) {
        injector.postScroll(dx: dx, dy: dy, phase: phase)
    }
}
