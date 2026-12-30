import Foundation
import SwiftData

enum AIAccess {
    static func requireRead(_ settings: LocalSettings) throws {
        guard settings.aiReadEnabled else {
            throw AIFailure("read_disabled", AppLanguage.text("AI 查看已关闭。请在 OOTD「设置 → AI 助手」里打开「允许 AI 查看」。"))
        }
    }

    static func requireWrite(_ settings: LocalSettings) throws {
        guard settings.aiWriteEnabled else {
            throw AIFailure("write_disabled", AppLanguage.text("AI 改动已关闭。请在 OOTD「设置 → AI 助手」里打开「允许 AI 改动」。"))
        }
    }

    @MainActor static func checked(_ store: LocalStore, write: Bool) throws -> LocalSettings {
        // settings() 为界面保留默认值。权限必须以这一次成功读取的记录为准。
        let rows = try store.context.fetch(FetchDescriptor<AppSettingEntity>())
        var settings = store.settings()
        settings.aiReadEnabled = (rows.first { $0.key == LocalSettings.aiReadEnabledKey }?.value ?? "true") == "true"
        settings.aiWriteEnabled = rows.first { $0.key == LocalSettings.aiWriteEnabledKey }?.value == "true"
        if write { try requireWrite(settings) } else { try requireRead(settings) }
        return settings
    }
}

@MainActor
enum AIServiceProvider {
    static var app = AppStore.shared

    static func resolve() -> LocalStore? {
        guard let store = app.resolved(), app.isPersistentStore else { return nil }
        return store
    }
    static var vision: (LocalSettings) -> VisionService? = { VisionFactory.make(settings: $0) }
    static var callBudget: Duration = .seconds(12)
    static var totalBudget: Duration = .seconds(25)
    private static var activeQueue: (LocalStore, CutoutQueue)?

    static func enqueue(_ id: String, store: LocalStore) {
        if activeQueue?.0 !== store {
            let queue = CutoutQueue(store: store, media: store.media)
            queue.onItemChanged = { id in
                NotificationCenter.default.post(name: .ootdStoreChanged, object: id)
            }
            activeQueue = (store, queue)
        }
        activeQueue?.1.enqueue(itemId: id)
    }

    static func service(write: Bool) throws -> AIService {
        guard let store = resolve() else { throw AIFailure.storage }
        return AIService(store: store, settings: try AIAccess.checked(store, write: write))
    }

    static func run(_ action: String, write: Bool = false,
                    _ body: @MainActor (AIService) async throws -> (AIObject, String)) async throws -> AIContract {
        do {
            let (data, message) = try await body(service(write: write))
            if write { NotificationCenter.default.post(name: .ootdStoreChanged, object: nil) }
            return try AIContract(action, message, data: data)
        } catch {
            let failure = AIFailure.map(error)
            return try AIContract(action, failure.message, data: failure.groups.map { ["availableColorGroups": $0] },
                                  error: failure.code)
        }
    }
}
