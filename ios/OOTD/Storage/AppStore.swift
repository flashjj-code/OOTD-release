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

    private var cached: LocalStore?
    /// 持久库打不开、退回内存兜底时为 true（此时写进内存库的数据退出即丢，AI 写动作应返回 `storage_failed`，界面应提示）。
    private(set) var usingFallbackMemory = false

    /// 给 AI 写动作判断：当前是否落在可持久保存的库上（测试/验收注入的库视为可用）。
    var isPersistentStore: Bool {
        if injected != nil { return true }
        return cached != nil && !usingFallbackMemory
    }

    /// 首次访问时初始化并缓存；返回值非 nil 即成功，nil 表示持久库与内存兜底都失败（调用方返回 `storage_failed`）。
    func resolved() -> LocalStore? {
        if let injected {
            usingFallbackMemory = false
            return injected
        }
        if let cached { return cached }
        if let outcome = AppStore.makeDefault() {
            cached = outcome.store
            usingFallbackMemory = !outcome.persistent
            return outcome.store
        }
        return nil
    }

    /// 测试用：清掉缓存与注入。
    func resetForTesting() {
        injected = nil
        cached = nil
        usingFallbackMemory = false
    }

    /// 默认初始化：`MediaStore` → 持久库（V2 结构 + 迁移计划）→ 失败退内存库。
    /// 返回 `persistent` 标记：`true` = 落在磁盘库上，`false` = 持久库打不开、退回内存兜底（数据退出即丢）。
    static func makeDefault() -> (store: LocalStore, persistent: Bool)? {
        let media: MediaStore
        do {
            media = try MediaStore()
        } catch {
            media = MediaStore(root: URL.temporaryDirectory.appendingPathComponent(MediaStore.folderName))
        }
        try? media.prepare()
        if let store = try? LocalStore.persistent(media: media) { return (store, true) }
        if let store = try? LocalStore.inMemory(media: media) { return (store, false) }
        return (LocalStore.fallback(media: media), false)
    }
}
