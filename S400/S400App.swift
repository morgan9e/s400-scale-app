import SwiftUI

@main
struct S400App: App {
    @State private var model = AppModel()
    @State private var wasInBackground = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                TodayView()
                    .tabItem { Label("Today", systemImage: "gauge.with.needle") }
                HistoryView()
                    .tabItem { Label("History", systemImage: "list.bullet") }
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .environment(model)
            .task { await model.syncOnOpen() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasInBackground = true
            case .active where wasInBackground:
                wasInBackground = false
                Task { await model.syncOnOpen() }
            default:
                break
            }
        }
    }
}
