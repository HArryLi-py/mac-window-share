import Testing
import Foundation
@testable import Shared

@Suite @MainActor struct SettingsStoreTests {

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: UUID().uuidString)!
    }

    @Test func defaultsAreSane() {
        let store = SettingsStore(defaults: freshDefaults())
        #expect(store.fps == 30)
        #expect(store.bitrateMbps == 10)
        #expect(store.sensitivity == 1.0)
        #expect(store.peerSide == .right)
        #expect(store.resolutionScale == 1.0)
        #expect(store.autoQuality)
        #expect(store.autoReconnect)
        #expect(store.showRemoteCursor)
        #expect(store.edgeTakeover)
        #expect(store.autoPeerSide)
    }

    @Test func valuesPersistAndClamp() {
        let defaults = freshDefaults()
        let first = SettingsStore(defaults: defaults)
        first.sensitivity = 99
        first.bitrateMbps = 1
        first.fps = 120

        let second = SettingsStore(defaults: defaults)
        #expect(second.sensitivity == 2.0)
        #expect(second.bitrateMbps == 4)
        #expect(second.fps == 60)
    }

    @Test func peerSidePersists() {
        let defaults = freshDefaults()
        let first = SettingsStore(defaults: defaults)
        first.peerSide = .left

        let second = SettingsStore(defaults: defaults)
        #expect(second.peerSide == .left)
    }
}