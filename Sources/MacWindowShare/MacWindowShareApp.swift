import SwiftUI

@main
struct MacWindowShareApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Mac Window Share") {
            MainWindow()
                .environmentObject(model)
        }

        Settings {
            SettingsView(settings: model.settings)
                .frame(width: 480, height: 560)
        }
    }
}