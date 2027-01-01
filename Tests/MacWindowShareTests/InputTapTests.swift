import Testing
import CoreGraphics
@testable import MacWindowShare
@testable import Shared

@Suite struct InputTapTests {

    @Test func escapeHotkeyMatchesControlOptionEscape() {
        #expect(InputTap.isEscapeHotkey(keyCode: 53, flags: [.maskControl, .maskAlternate]))
        #expect(!InputTap.isEscapeHotkey(keyCode: 53, flags: [.maskControl]))
        #expect(!InputTap.isEscapeHotkey(keyCode: 0, flags: [.maskControl, .maskAlternate]))
    }

    @Test func modifierFlagsMapToKeyModifiers() {
        let modifiers = InputTap.keyModifiers(from: [.maskShift, .maskCommand])
        #expect(modifiers.contains(.shift))
        #expect(modifiers.contains(.command))
        #expect(!modifiers.contains(.control))
        #expect(!modifiers.contains(.option))
    }

    @Test func startFailsWithoutAccessibility() {
        // Without the accessibility permission the tap must refuse rather than
        // silently pretending to capture input.
        if !PermissionChecker.checkAccessibility() {
            #expect(!InputTap().start(mode: .capture))
        }
    }
}
@Suite struct ModifierFlagTests {
    @Test func modifierKeyStateComesFromFlags() {
        #expect(InputTap.modifierPressed(for: 55, flags: [.maskCommand]) == true)
        #expect(InputTap.modifierPressed(for: 55, flags: []) == false)
        #expect(InputTap.modifierPressed(for: 56, flags: [.maskShift]) == true)
        #expect(InputTap.modifierPressed(for: 0, flags: [.maskShift]) == nil)
    }
}
