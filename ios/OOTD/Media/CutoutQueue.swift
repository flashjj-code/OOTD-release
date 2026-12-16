import Foundation
import Combine

/// 抠图队列：把单品图片交给 `CutoutEngine`，跑完把结果写回 `LocalStore` 并回调。
///
/// - 同一个单品 id 只跑一次（在途去重）。
/// - `activeCount` 是仍在途的任务数，界面可据此显示进度。
/// - 启动时调用 `resumePending()` 补跑上次没做完的单品。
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

    private let store: LocalStore
    private let media: MediaStore
    private let engine: CutoutEngine
    private var running: [String: Task<Void, Never>] = [:]

    init(store: LocalStore, media: MediaStore, engine: CutoutEngine = CutoutEngineFactory.make()) {
        self.store = store
        self.media = media
        self.engine = engine
        self.activeCount = 0
    }

    /// 投递一个单品；已在途则忽略。库里没有这件单品时静默返回。
    func enqueue(itemId: String) {
        guard running[itemId] == nil else { return }
        guard let item = store.item(id: itemId) else { return }
        let relative = item.previewImagePath.isEmpty ? item.originalImagePath : item.previewImagePath
        guard !relative.isEmpty, media.exists(relative) else {
            markFallback(itemId: itemId)
            onChange?()
            return
        }
        let url = media.url(for: relative)
        running[itemId] = Task { [weak self] in
            guard let queue = self else { return }
            let outcome = await queue.engine.cutout(imageURL: url)
            queue.finish(itemId: itemId, outcome: outcome)
        }
        activeCount = running.count
    }

    /// 补跑库里状态仍是 pending 的单品（App 启动时调用）。
    func resumePending() {
        for item in store.pendingCutoutItems() {
            enqueue(itemId: item.id)
        }
    }

    // MARK: - 内部

    private func finish(itemId: String, outcome: CutoutOutcome) {
        switch outcome {
        case let .done(pngData, _):
            var savedPath: String?
            do {
                let path = try media.saveCutout(id: itemId, png: pngData)
                savedPath = path
                try store.setCutout(id: itemId, cutoutImagePath: path, status: Status.done)
            } catch {
                // 落库失败时别留孤儿 PNG：删掉刚写的文件，界面回退用已有照片。
                if let savedPath { media.removeFiles([savedPath]) }
                markFallback(itemId: itemId)
            }
        case .fallback:
            markFallback(itemId: itemId)
        }
        running[itemId] = nil
        activeCount = running.count
        onChange?()
    }

    private func markFallback(itemId: String) {
        try? store.setCutout(id: itemId, cutoutImagePath: nil, status: Status.fallback)
    }
}
