import Foundation
@testable import Shared

/// Isolated settings for tests: edge takeover is off so a cursor that happens
/// to rest on the screen edge cannot start a control session mid-test.
@MainActor
func makeTestSettings(edgeTakeover: Bool = false,
                      autoReconnect: Bool = true) -> SettingsStore {
    let store = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    store.edgeTakeover = edgeTakeover
    store.autoReconnect = autoReconnect
    return store
}