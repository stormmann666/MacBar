import SwiftUI

@main
struct MacBarApp: App {
    @StateObject private var store = POSStore(repository: RepositoryFactory.make())

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .task { await store.start() }
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 760)
        #endif
    }
}
