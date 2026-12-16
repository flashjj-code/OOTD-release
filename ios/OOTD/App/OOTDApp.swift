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
            _book = StateObject(wrappedValue: AcceptanceFixture.catalog(scenario))
            return
        }
        #endif
        let media: MediaStore
        do {
            media = try MediaStore()
        } catch {
            media = MediaStore(root: URL.temporaryDirectory.appendingPathComponent(MediaStore.folderName))
        }
        try? media.prepare()
        let store: LocalStore
        if let persistent = try? LocalStore.persistent(media: media) {
            store = persistent
        } else if let memory = try? LocalStore.inMemory(media: media) {
            store = memory
        } else {
            store = LocalStore.fallback(media: media)
        }
        _book = StateObject(wrappedValue: Catalog(store: store, media: media))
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
