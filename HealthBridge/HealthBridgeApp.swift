import SwiftUI

@main
@MainActor
struct HealthBridgeApp: App {
    @AppStorage("healthbridge.appearance") private var appearance = "dark"
    @StateObject private var model = ExportViewModel()
    init() { ExportService.clearTemporaryExports() }
    var body: some Scene {
        WindowGroup {
            MainView(model: model, appearance: $appearance)
                .preferredColorScheme(appearance == "system" ? nil : (appearance == "light" ? .light : .dark))
        }
        .backgroundTask(.appRefresh(AutomaticSync.taskIdentifier)) {
            await model.autoSync.runIfDue()
        }
    }
}
