import Testing
import Foundation
import AppKit
@testable import MacWindowShare
@testable import Shared

@Suite @MainActor struct FocusSwitchingTests {

    // MARK: - Host Control State

    @Test func hostDefaultsToHasControl() {
        let vm = HostViewModel()
        #expect(vm.hasControl == true)
    }

    @Test func hostHasControlIsTrueWhenNotSharing() {
        let vm = HostViewModel()
        #expect(vm.hasControl == true)
        #expect(vm.isSharing == false)
    }

    // MARK: - Client Control State

    @Test func clientDefaultsToNoControl() {
        let vm = ClientViewModel()
        #expect(vm.hasControl == false)
    }

    @Test func clientHasControlIsFalseWhenNotConnected() {
        let vm = ClientViewModel()
        #expect(vm.hasControl == false)
        #expect(vm.isConnected == false)
    }

    // MARK: - Protocol Control Messages

    @Test func takeControlMessageEncodesToCorrectByte() {
        var data = Data()
        data.append(MessageType.takeControl.rawValue)
        #expect(data.count == 1)
        #expect(data[0] == 0x05)
    }

    @Test func releaseControlMessageEncodesToCorrectByte() {
        var data = Data()
        data.append(MessageType.releaseControl.rawValue)
        #expect(data.count == 1)
        #expect(data[0] == 0x06)
    }

    // MARK: - Host TakeBackControl

    @Test func hostTakeBackControlDoesNothingWhenNotSharing() {
        let vm = HostViewModel()
        #expect(vm.hasControl == true)
        vm.takeBackControl()
        // Should remain unchanged since not sharing
        #expect(vm.hasControl == true)
    }

    @Test func hostTakeBackControlDoesNothingWhenAlreadyInControl() {
        let vm = HostViewModel()
        // Even if sharing, if host already has control, it's a no-op
        #expect(vm.hasControl == true)
        vm.takeBackControl()
        #expect(vm.hasControl == true)
    }

    // MARK: - Client TakeControl

    @Test func clientTakeControlDoesNothingWhenNotConnected() {
        let vm = ClientViewModel()
        let dummyView = _DummyNSView(frame: .zero)
        vm.takeControl(view: dummyView)
        // Should remain unchanged since not connected
        #expect(vm.hasControl == false)
    }
}

// MARK: - Test Helpers

/// Minimal NSView subclass for testing without a real window.
private class _DummyNSView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
