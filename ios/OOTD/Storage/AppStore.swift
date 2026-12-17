import Foundation
import SwiftData

extension Notification.Name {
    /// AI 写操作成功后由 `AIService` 在主线程 post；`Catalog` 收到后 `reload()`。
    static let ootdStoreChanged = Notification.Name("ootdStoreChanged")
}

/// 全进程唯一的本地库持有者：`OOTDApp` 与 App Intents 都从这里取同一个 `LocalStore`/`ModelContainer`。
///
/// - Intent 不得自己再 `LocalStore.persistent(...)`：同一库文件上两个容器并发读写会互相看不到写入甚至写冲突。
/// - 冷启动只为跑 Intent 时也能首次访问初始化，不依赖界面 / `OOTDApp` / `Catalog` 是否已创建。
/// - 测试可注入内存库：设置 `injected`（`OOTDApp` 与 `AIServiceProvider` 都走 `resolved()`）。
@MainActor
final class AppStore {
    static let shared = AppStore()

    /// 测试/验收注入：设置后 `resolved()` 直接返回它。
    var injected: LocalStore?

    private let openMedia: @MainActor () throws -> MediaStore
    private let temporaryRoot: URL

    convenience init(media: MediaStore? = nil) {
        self.init(temporaryRoot: URL.temporaryDirectory.appendingPathComponent(MediaStore.folderName)) {
            try media ?? MediaStore()
        }
    }

    init(temporaryRoot: URL, openMedia: @escaping @MainActor () throws -> MediaStore) {
        self.temporaryRoot = temporaryRoot
        self.openMedia = openMedia
    }

    private enum Location { case persistent, temporary, memory }
    private var cached: LocalStore?
    private var location: Location?
    var usingFallbackMemory: Bool { injected == nil && location == .memory }

    /// 临时目录里的 SQLite 也可能被系统清理，不能作为 AI 写入目标。
    var isPersistentStore: Bool { injected != nil || location == .persistent }

    func resolved() -> LocalStore? {
        if let injected { return injected }
        if let cached { return cached }
        let outcome = makeDefault()
        cached = outcome.store
        location = outcome.location
        return outcome.store
    }

    func resetForTesting() {
        injected = nil
        cached = nil
        location = nil
    }

    private func makeDefault() -> (store: LocalStore, location: Location) {
        let media: MediaStore
        let diskLocation: Location
        do {
            media = try openMedia()
            diskLocation = .persistent
        } catch {
            media = MediaStore(root: temporaryRoot)
            diskLocation = .temporary
        }
        if let store = try? LocalStore.persistent(media: media) { return (store, diskLocation) }
        if let store = try? LocalStore.inMemory(media: media) { return (store, .memory) }
        return (LocalStore.fallback(media: media), .memory)
    }
}
