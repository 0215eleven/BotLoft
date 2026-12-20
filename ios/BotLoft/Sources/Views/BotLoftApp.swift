import SwiftUI

@main
struct BotLoftApp: App {
    @State private var store: BotLoftStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let testTheme = env["BOTLOFT_TEST_THEME"],
           let mode = ArkAppearanceMode(rawValue: testTheme) {
            ThemeStore.shared.mode = mode
        }
        if env["BOTLOFT_TEST_DEMO"] == "1" {
            let demoStore = BotLoftStore()
            demoStore.loadSimulatorDemoFixture(activeHarkProjectId: env["BOTLOFT_TEST_HARK_PROJECT"])
            _store = State(initialValue: demoStore)
            return
        }
        #endif
        _store = State(initialValue: BotLoftStore())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if store.isWorkspaceLoaded {
                    RootTabView(store: store)
                } else {
                    // Shown for the moment it takes to read the cache off the main thread.
                    ArkBackdrop()
                        .ignoresSafeArea()
                }
            }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        store.flushCacheToDisk()
                    }
                }
        }
    }
}
