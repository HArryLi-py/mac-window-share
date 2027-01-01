import Testing
import ApplicationServices
import CoreGraphics
@testable import MacWindowShare

@Suite struct PermissionStatusTests {

    @Test func accessibilityStatusMatchesSystem() {
        let status = PermissionStatus.current()
        if AXIsProcessTrusted() {
            #expect(status.accessibility == .granted)
        } else {
            #expect(status.accessibility == .denied)
        }
    }

    @Test func screenRecordingStatusMatchesSystem() {
        let status = PermissionStatus.current()
        if CGPreflightScreenCaptureAccess() {
            #expect(status.screen == .granted)
        } else {
            #expect(status.screen == .denied)
        }
    }
}
