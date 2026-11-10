import SwiftUI

@main
struct MacBarApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = POSStore(repository: RepositoryFactory.make())

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .task { await store.start() }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    Task { await store.refreshAfterActivation() }
                }
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 760)
        #endif
    }
}
