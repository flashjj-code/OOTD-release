import Foundation

/// 一件素材被判定为「内容不合法」时抛它：不触发整批回滚，只记 `skipped`。
enum CapturePieceSkip: Error, Equatable {
    case invalidGarment
    case cropFailed

    var reason: String {
        switch self {
        case .invalidGarment: return "invalid_garment"
        case .cropFailed: return "crop_failed"
        }
    }
}

/// 回滚没清干净（理论上不该发生）：上层必须报错、保留草稿，而不是当成功清稿。
struct CaptureRollbackFailure: Error, Equatable {
    /// 清不掉的项，例如 `delete_item` / `discard_media`。
    var residuals: [String]
}

/// 一次保存（单件 / 整套 / 多件）的补偿事务。
///
/// 本文件**不依赖 UIKit / SwiftUI**：App 里由 `LocalStore`/`MediaStore`/`ImagePipeline` 实现
/// `CaptureTransactionOps`，本机 harness（`scripts/p3-harness`）用内存替身直接跑同一份逻辑。
///
/// 复审 ① 写死的策略（选「整批回滚保稿」）：
/// - **内容问题**（属性不合法、缺裁切框、裁切框过小）：按件跳过，`skipped` 记原因，其余件照常入库；
/// - **落盘 / 插库失败**（系统层）：**整批回滚**——删掉本批已插入的行与已落盘的媒体文件，一件都不留；
///   草稿留在表单里可重试，绝不把半批数据当成功清稿；
/// - 回滚只碰本批新建的行与文件，**不动用户原有数据**（无误删）；回滚自身失败进 `rollbackFailures`，
///   由调用方按「有残留」报错。
@MainActor
protocol CaptureTransactionOps {
    associatedtype ItemID: Hashable
    associatedtype Media

    /// 第 `index` 件：裁切 + 三档落盘并返回媒体句柄。
    /// 内容问题抛 `CapturePieceSkip`；系统错误抛其它 Error，且**失败时不得留下半截文件**
    /// （由落盘实现自己清理，与 `MediaStaging` 的语义一致）。
    func stage(_ index: Int) throws -> Media

    /// 落库；失败必须抛错（不能静默跳过）。
    func insert(_ media: Media, at index: Int) throws -> ItemID

    /// 删掉还没入库那件的媒体文件；返回是否已清干净（文件本来就不存在也算干净）。
    func discardMedia(_ media: Media) -> Bool

    /// 回滚本批已插入的行（硬删、不进回收站）；行本来就不存在也算成功。
    func deleteItem(_ id: ItemID) -> Bool
}

/// 事务结果。
struct CaptureTransactionResult<ItemID: Hashable> {
    /// 成功入库的 id（按件序）。
    var ids: [ItemID] = []
    var savedIndices: [Int] = []
    /// 内容问题跳过的原因（`invalid_garment` / `crop_failed`），按件序。
    var skipped: [String] = []
    /// 是否发生了整批回滚（true 时 `ids` 必为空）。
    var rolledBack = false
    /// 回滚时清不掉的项（正常应为空）。
    var rollbackFailures: [String] = []
}

@MainActor
enum CaptureTransaction {
    /// 逐件执行；系统层失败时整批回滚。`count` 为待处理件数。
    static func run<Ops: CaptureTransactionOps>(_ ops: Ops,
                                                count: Int) -> CaptureTransactionResult<Ops.ItemID> {
        var rows: [(id: Ops.ItemID, media: Ops.Media)] = []
        var pending: [Ops.Media] = []
        var skipped: [String] = []
        var savedIndices = [Int]()

        for index in 0..<max(0, count) {
            do {
                let media = try ops.stage(index)
                pending.append(media)
                let id = try ops.insert(media, at: index)
                rows.append((id, media))
                savedIndices.append(index)
                pending.removeLast()
            } catch let skip as CapturePieceSkip {
                skipped.append(skip.reason)
            } catch {
                // 系统层失败：整批回滚（先删行，再删文件；只动本批新建的东西）。
                var failures: [String] = []
                for row in rows.reversed() {
                    if !ops.deleteItem(row.id) { failures.append("delete_item") }
                    if !ops.discardMedia(row.media) { failures.append("discard_media") }
                }
                for media in pending {
                    if !ops.discardMedia(media) { failures.append("discard_media") }
                }
                return CaptureTransactionResult(ids: [],
                                                skipped: skipped,
                                                rolledBack: true,
                                                rollbackFailures: failures)
            }
        }

        return CaptureTransactionResult(ids: rows.map(\.id),
                                        savedIndices: savedIndices,
                                        skipped: skipped,
                                        rolledBack: false,
                                        rollbackFailures: [])
    }
}