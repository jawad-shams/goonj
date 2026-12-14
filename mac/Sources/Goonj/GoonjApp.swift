import SwiftUI

@main
struct GoonjApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: model.streaming ? "speaker.wave.2.fill" : "speaker.wave.2")
        }
        .menuBarExtraStyle(.window)
    }
}
