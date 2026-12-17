import SwiftUI

extension Color {
    static let paper = Color(red: 250/255, green: 249/255, blue: 246/255)
    static let canvas = Color(red: 243/255, green: 241/255, blue: 236/255)
    static let ink = Color(red: 28/255, green: 27/255, blue: 25/255)
    static let captionInk = Color(red: 110/255, green: 106/255, blue: 99/255)
}

@main
struct OOTDApp: App {
    @StateObject private var book: Catalog
    @State private var settings = false

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if let scenario = AcceptanceFixture.scenario {
            let catalog = AcceptanceFixture.catalog(scenario)
            // 验收用 Catalog 的库同时注入 AppStore：App Intents / 场景测试与前台 Catalog 共用同一个 LocalStore。
            AppStore.shared.injected = catalog.store
            _book = StateObject(wrappedValue: catalog)
            return
        }
        #endif
        // 存储从全进程单例 AppStore 取：Intent 与 App 必须共用同一个 LocalStore/ModelContainer。
        let fallbackMedia = MediaStore(root: URL.temporaryDirectory.appendingPathComponent(MediaStore.folderName))
        let store = AppStore.shared.resolved() ?? LocalStore.fallback(media: fallbackMedia)
        _book = StateObject(wrappedValue: Catalog(store: store, media: store.media))
    }

    var body: some Scene {
        WindowGroup {
            Album(book: book, settings: $settings)
                .sheet(isPresented: $settings) {
                    #if DEBUG && targetEnvironment(simulator)
                    if AcceptanceFixture.scenario == nil { SettingsView().environmentObject(book) }
                    #else
                    SettingsView().environmentObject(book)
                    #endif
                }
                .environmentObject(book)
                .tint(.ink)
                .foregroundStyle(Color.ink)
                .preferredColorScheme(.light)
        }
    }
}
