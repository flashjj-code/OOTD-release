import Foundation
import Combine

/// 抠图队列：把单品图片交给 `CutoutEngine`，跑完把结果写回 `LocalStore` 并回调。
///
/// 并发约定（V2.3 P2 集成补齐）：
/// - 同一 `(LocalStore, itemId)` 的进行中任务跨实例去重：Catalog 自己的队列与 AI 队列各建一个
///   `CutoutQueue` 时，同库同 id 同图只跑一次（默认 `crossInstanceDedupe = true`，测试可关掉以验证乱序写回）。
/// - 每次投递一个单调 token；只有「当前 token + 单品仍存在 + 图像身份未变」的任务才允许写回，
///   旧任务（已删除/已重建/已被更新的找回任务取代）只清理自己的运行态，不碰库与文件。
/// - 以库内状态为准的幂等写入：已有 `done` 且抠图文件存在时不降级为 `fallback`、也不重复覆盖；
///   `fallback` 可被后来的 `done` 升级；`done` 路径失效时允许重建。
/// - 写回前先判 guard 再落 PNG，避免旧任务覆盖新任务的 `Media/cutouts/<id>.png`。
/// - 抠图结果只在项仍存在且未被替换时写回；删除期间完成的旧任务不会留孤儿 PNG，也不会写回回收站快照。
@MainActor
final class CutoutQueue: ObservableObject {

    /// 单品的抠图状态取值，与 `WardrobeItem.cutoutStatus` 及库里的字段一致。
    enum Status {
        static let pending = "pending"
        static let done = "done"
        static let fallback = "fallback"
    }

    @Published private(set) var activeCount: Int = 0

    /// 每个单品处理完（无论成功与否）都会调一次。
    var onChange: (@MainActor () -> Void)?

    var onItemChanged: (@MainActor (String) -> Void)?

    func invalidateAfterRestore() {
        currentBucket()?.flights.removeAll()
        for job in running.values { job.task.cancel() }
        running.removeAll()
        activeCount = 0
    }

    private let store: LocalStore
    private let media: MediaStore
    private let engine: CutoutEngine
    /// 默认跨实例去重（Catalog 队列 + AI 队列同库同 id 同图只跑一次）；测试可关闭以强制制造双任务交错。
    private let crossInstanceDedupe: Bool
    private var running: [String: RunningTask] = [:]

    // MARK: - 跨实例协调（全部在 @MainActor 上，方法均同步，不会与 finish 写回交错）

    private struct Flight {
        let token: Int
        let signature: ImageSignature
    }

    /// 一次投递对应的图像身份：同 id 被删除后重建（新 `createdAt`）或换图（路径变化）都视为新项，
    /// 旧任务不得把旧图的抠图写回新项；找回/删除保留原 `createdAt` 与三档路径，仍算同一身份。
    private struct ImageSignature: Equatable {
        let original: String
        let preview: String
        let thumb: String
        let createdAt: Date

        var sourceRelativePath: String { preview.isEmpty ? original : preview }
    }

    private struct RunningTask {
        let token: Int
        let task: Task<Void, Never>
    }

    @MainActor
    private final class StoreFlights {
        weak var store: LocalStore?
        var flights: [String: Flight] = [:]
    }

    /// 以 `LocalStore` 实例身份分桶：不同库即使同 id 也互不影响（AppStore 单例库 vs 测试/验收库）。
    private static var storeFlights: [ObjectIdentifier: StoreFlights] = [:]
    private static var nextToken = 0

    init(store: LocalStore,
         media: MediaStore,
         engine: CutoutEngine = CutoutEngineFactory.make(),
         crossInstanceDedupe: Bool = true) {
        self.store = store
        self.media = media
        self.engine = engine
        self.crossInstanceDedupe = crossInstanceDedupe
        self.activeCount = 0
    }

    /// 测试/诊断：清空跨实例协调表与 token 计数（应只在没有在途任务时调用）。
    static func resetSharedStateForTesting() {
        storeFlights.removeAll()
        nextToken = 0
    }

    /// 投递一个单品；同库同 id 同图已在途（含其他队列实例）则复用现有任务。
    /// 库里没有这件单品时静默返回；已有有效 `done` 抠图时直接返回（不重复跑、不降级）。
    func enqueue(itemId: String) {
        guard let item = store.item(id: itemId) else { return }
        if item.cutoutStatus == Status.done, let path = item.cutoutImagePath, media.exists(path) { return }
        let signature = Self.signature(for: item)
        let bucket = bucket(for: store)
        if crossInstanceDedupe, let existing = bucket.flights[itemId], existing.signature == signature {
            return
        }
        let token = CutoutQueue.nextToken + 1
        CutoutQueue.nextToken = token
        bucket.flights[itemId] = Flight(token: token, signature: signature)
        guard !signature.sourceRelativePath.isEmpty, media.exists(signature.sourceRelativePath) else {
            // 没有可抠的图：按 fallback 收口（仍走 token/finish，避免覆盖更新的 done）。
            finish(itemId: itemId, outcome: .fallback, token: token, signature: signature)
            return
        }
        let url = media.url(for: signature.sourceRelativePath)
        let task = Task { [self] in
            let outcome = await engine.cutout(imageURL: url)
            finish(itemId: itemId, outcome: outcome, token: token, signature: signature)
        }
        running[itemId] = RunningTask(token: token, task: task)
        activeCount = running.count
    }

    /// 补跑库里状态仍是 pending 的单品（App 启动时调用）。
    func resumePending() {
        for item in store.pendingCutoutItems() {
            enqueue(itemId: item.id)
        }
    }

    // MARK: - 内部

    /// 结果写回：仅当任务仍是该 `(库, 单品)` 的最新投递、项仍存在、图像身份未变且库内状态允许时才落盘。
    private func finish(itemId: String, outcome: CutoutOutcome, token: Int, signature: ImageSignature) {
        let bucket = currentBucket()
        let isCurrent = bucket?.flights[itemId]?.token == token
        defer {
            if let bucket, bucket.flights[itemId]?.token == token {
                bucket.flights[itemId] = nil
                prune(bucket)
            }
            if let task = running[itemId], task.token == token {
                running[itemId] = nil
                activeCount = running.count
            }
            onChange?()
        }
        guard isCurrent,
              let item = store.item(id: itemId),
              Self.signature(for: item) == signature else { return }
        defer { onItemChanged?(itemId) }
        switch outcome {
        case let .done(pngData, _):
            // 已有有效成功结果：幂等保留，旧/后到的任务都不再重写 PNG 或库字段。
            if item.cutoutStatus == Status.done, let path = item.cutoutImagePath, media.exists(path) { return }
            var savedPath: String?
            do {
                let path = try media.saveCutout(id: itemId, png: pngData)
                savedPath = path
                try store.setCutout(id: itemId, cutoutImagePath: path, status: Status.done)
            } catch {
                // 落库失败时别留孤儿 PNG，界面回退用已有照片。
                if let savedPath { media.removeFiles([savedPath]) }
                markFallback(itemId: itemId)
            }
        case .fallback:
            // 不把有效 done 降级为 fallback；done 路径失效时允许回退修复。
            if item.cutoutStatus == Status.done, let path = item.cutoutImagePath, media.exists(path) { return }
            markFallback(itemId: itemId)
        }
    }

    private func markFallback(itemId: String) {
        try? store.setCutout(id: itemId, cutoutImagePath: nil, status: Status.fallback)
    }

    private static func signature(for item: WardrobeItem) -> ImageSignature {
        ImageSignature(original: item.originalImagePath,
                       preview: item.previewImagePath,
                       thumb: item.thumbImagePath,
                       createdAt: item.createdAt)
    }

    private func currentBucket() -> StoreFlights? {
        let key = ObjectIdentifier(store)
        guard let bucket = CutoutQueue.storeFlights[key], bucket.store === store else { return nil }
        return bucket
    }

    private func bucket(for store: LocalStore) -> StoreFlights {
        if let bucket = currentBucket() { return bucket }
        let bucket = StoreFlights()
        bucket.store = store
        CutoutQueue.storeFlights[ObjectIdentifier(store)] = bucket
        return bucket
    }

    private func prune(_ bucket: StoreFlights) {
        guard bucket.flights.isEmpty else { return }
        let key = ObjectIdentifier(store)
        if CutoutQueue.storeFlights[key] === bucket {
            CutoutQueue.storeFlights.removeValue(forKey: key)
        }
    }
}
