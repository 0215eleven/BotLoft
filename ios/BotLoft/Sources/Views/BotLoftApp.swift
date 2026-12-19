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
            RootTabView(store: store)
                .onOpenURL { url in
                    if PairingPayload.supportsScheme(url.scheme) {
                        Task {
                            await store.pair(withUri: url.absoluteString)
                        }
                    }
                }
                #if DEBUG
                .task {
                    if let testUri = ProcessInfo.processInfo.environment["BOTLOFT_TEST_PAIR_URI"],
                       !testUri.isEmpty {
                        await store.pair(withUri: testUri)
                    }
                }
                #endif
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active, store.pairedDesktop != nil, !store.connectionState.isBridgeConnected {
                        Task {
                            await store.reconnectDesktop()
                        }
                    } else if newPhase == .background {
                        store.flushCacheToDisk()
                    }
                }
        }
    }
}
