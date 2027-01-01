import Testing
import CoreGraphics
@testable import MacWindowShare
@testable import Shared

@Suite
struct InputInjectorTests {

    // MARK: - Guard tests

    @Test
    func injectFailsWithoutTargetWindow() {
        let injector = InputInjector()
        // No target window set — inject must return false
        let result = injector.inject(event: .mouse(x: 0.5, y: 0.5, button: .left, pressed: true))
        #expect(!result, "inject should return false when no target window is set")
    }

    @Test
    func injectorRequiresAccessibility() {
        let injector = InputInjector()
        injector.setTarget(windowID: 1) // arbitrary window ID
        let result = injector.inject(event: .mouse(x: 0.5, y: 0.5, button: .left, pressed: true))
        if !PermissionChecker.checkAccessibility() {
            #expect(!result, "inject should return false without accessibility permission")
        }
    }

    // MARK: - Coordinate scaling

    @Test
    func scaleToWindowCenter() {
        let injector = InputInjector()
        let frame = CGRect(x: 100, y: 200, width: 800, height: 600)
        let point = injector.scaleToWindow(normalizedX: 0.5, normalizedY: 0.5, frame: frame)
        #expect(point.x == 500, "Center X should be 100 + 0.5*800 = 500")
        #expect(point.y == 500, "Center Y should be 200 + 0.5*600 = 500")
    }

    @Test
    func scaleToWindowOrigin() {
        let injector = InputInjector()
        let frame = CGRect(x: 100, y: 200, width: 800, height: 600)
        let point = injector.scaleToWindow(normalizedX: 0.0, normalizedY: 0.0, frame: frame)
        #expect(point.x == 100, "Origin X should match window origin")
        #expect(point.y == 200, "Origin Y should match window origin")
    }

    @Test
    func scaleToWindowBottomRight() {
        let injector = InputInjector()
        let frame = CGRect(x: 100, y: 200, width: 800, height: 600)
        let point = injector.scaleToWindow(normalizedX: 1.0, normalizedY: 1.0, frame: frame)
        #expect(point.x == 900, "Bottom-right X should be 100 + 800 = 900")
        #expect(point.y == 800, "Bottom-right Y should be 200 + 600 = 800")
    }

    // MARK: - Mouse button / event type mapping

    @Test
    func mouseEventTypeMapping() {
        let injector = InputInjector()

        #expect(injector.cgEventType(for: .left, pressed: true) == .leftMouseDown)
        #expect(injector.cgEventType(for: .left, pressed: false) == .leftMouseUp)
        #expect(injector.cgEventType(for: .right, pressed: true) == .rightMouseDown)
        #expect(injector.cgEventType(for: .right, pressed: false) == .rightMouseUp)
        #expect(injector.cgEventType(for: .middle, pressed: true) == .otherMouseDown)
        #expect(injector.cgEventType(for: .middle, pressed: false) == .otherMouseUp)
    }

    @Test
    func mouseDragEventTypeMapping() {
        let injector = InputInjector()

        #expect(injector.cgDragEventType(for: .left) == .leftMouseDragged)
        #expect(injector.cgDragEventType(for: .right) == .rightMouseDragged)
        #expect(injector.cgDragEventType(for: .middle) == .otherMouseDragged)
    }

    @Test
    func mouseButtonMapping() {
        let injector = InputInjector()

        #expect(injector.cgMouseButton(for: .left) == .left)
        #expect(injector.cgMouseButton(for: .right) == .right)
        #expect(injector.cgMouseButton(for: .middle) == .center)
    }

    // MARK: - Key modifier mapping

    @Test
    func keyModifierMapping() {
        let injector = InputInjector()

        let empty = injector.cgEventFlags(for: [])
        #expect(empty.isEmpty)

        let shiftOnly = injector.cgEventFlags(for: .shift)
        #expect(shiftOnly.contains(.maskShift))
        #expect(!shiftOnly.contains(.maskControl))

        let allModifiers: KeyModifiers = [.shift, .control, .option, .command]
        let allFlags = injector.cgEventFlags(for: allModifiers)
        #expect(allFlags.contains(.maskShift))
        #expect(allFlags.contains(.maskControl))
        #expect(allFlags.contains(.maskAlternate))
        #expect(allFlags.contains(.maskCommand))
    }

    // MARK: - CGEvent creation

    @Test
    func createsMouseEventSuccessfully() {
        let injector = InputInjector()
        let point = CGPoint(x: 400, y: 300)
        let cgEvent = injector.createMouseEvent(type: .leftMouseDown, point: point, button: .left)
        #expect(cgEvent != nil, "CGEvent mouse creation should succeed")
        if let event = cgEvent {
            #expect(event.type == .leftMouseDown)
            #expect(event.location == point)
        }
    }

    @Test
    func createsKeyEventSuccessfully() {
        let injector = InputInjector()
        // keyCode 0 = 'a' key
        let cgEvent = injector.createKeyEvent(keyCode: 0, keyDown: true)
        #expect(cgEvent != nil, "CGEvent key creation should succeed")
        if let event = cgEvent {
            #expect(event.type == .keyDown)
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == 0)
        }
    }

    @Test
    func keyEventWithModifiers() {
        let injector = InputInjector()
        let cgEvent = injector.createKeyEvent(keyCode: 0, keyDown: true)
        #expect(cgEvent != nil)
        if let event = cgEvent {
            let flags = injector.cgEventFlags(for: [.command, .shift])
            event.flags = flags
            #expect(event.flags.contains(.maskCommand))
            #expect(event.flags.contains(.maskShift))
        }
    }
}
