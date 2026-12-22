import Foundation
import UIKit

/// 无 UI 的入库保存（规格 B2 / 第 228 行；5.2 把「CaptureService 抽取」归 P3）。
///
/// 把「识别结果 + 已备好的照片」落成库里的单品或灵感：裁切、媒体落盘、色名归一都在这里，
/// **不碰 `@Published`、不弹界面、不关表单**——App 内表单链路（`Ingest`）与 AI 接口
/// （`存进衣橱` / `存为灵感`）共用同一份实现，避免两套保存规则漂移。
///
/// 复审 ①：保存策略写死在 `CaptureTransaction`（纯逻辑，`scripts/p3-harness` 可直接跑）——
/// **内容问题按件跳过；落盘/插库失败整批回滚**，绝不把 `finalize`/`insert` 错误当 `crop_failed`
/// 之后整批报成功，导致草稿被清、库里半批数据。外层 `Ingest` 再按「整单」调用 `rollback`
/// 保证多张图/多行保存也是原子的。
@MainActor
struct CaptureService {
    /// 多件入库结果：成功件 id 与内容问题跳过原因（`invalid_garment` / `crop_failed`）。
    struct PiecesResult: Equatable {
        var ids: [String] = []
        var savedIndices: [Int] = []
        var skipped: [String] = []
    }

    /// 多件后台预裁切产物：`crops` 是已裁好的三档临时文件（系统临时目录，交给 `finalize` 搬走）；
    /// `cropFailed` 是与 stage 同口径判定的内容问题件（裁切失败 → `crop_failed`）。
    struct PreCroppedPieces: Equatable {
        var crops: [Int: CroppedPhoto] = [:]
        var cropFailed: Set<Int> = []
    }

    enum CapturedKind: Equatable {
        case item
        case look
    }

    /// 已保存的一行（`Ingest` 整单回滚用）。
    struct CapturedRow: Equatable {
        var kind: CapturedKind
        var ids: [String]
    }

    /// 测试注入：让第 `index` 件的 stage / insert 抛存储错误，验证整批回滚（生产恒为 nil）。
    struct FaultInjection: Equatable {
        enum Step: Equatable {
            case stage
            case insert
        }

        var step: Step
        var index: Int
    }

    let store: LocalStore
    let media: MediaStore

    init(store: LocalStore, media: MediaStore) {
        self.store = store
        self.media = media
    }

    // MARK: - 单品

    /// 存一件单品：属性/颜色不合法抛 `AppFailure.invalid`（内容问题）；
    /// 落盘或插库失败抛 `AppFailure.storage`（**已整批回滚，库里没有半件**）。
    @discardableResult
    func saveItem(_ garment: Garment,
                  from photo: PreparedPhoto,
                  fault: FaultInjection? = nil) throws -> String {
        // 空颜色不能在归一化时被替换为灰色，合法的手动色值仍走原路径。
        guard Garment.filled(garment.color_name) || Garment.filled(garment.color_hex) else { throw AppFailure.invalid }
        var garment = garment
        Self.normalizeColor(&garment)
        guard garment.valid else { throw AppFailure.invalid }
        let color: ColorValue
        do {
            color = try ColorEngine.color(name: garment.color_name ?? "", hex: garment.color_hex)
        } catch {
            throw AppFailure.invalid
        }
        let id = UUID().uuidString.lowercased()
        let ops = StoreCaptureOps(store: store,
                                  media: media,
                                  source: .item(id: id, garment: garment, color: color, photo: photo),
                                  fault: fault)
        let result = CaptureTransaction.run(ops, count: 1)
        try Self.requireSuccess(result)
        guard let saved = result.ids.first else { throw AppFailure.invalid }
        return saved
    }

    // MARK: - 整套灵感

    /// 存一套灵感：没有合法槽位抛 `AppFailure.invalid`；落盘/插库失败抛 `AppFailure.storage`。
    @discardableResult
    func saveLook(slots: [Garment],
                  season: String,
                  from photo: PreparedPhoto,
                  fault: FaultInjection? = nil) throws -> String {
        guard !slots.isEmpty, slots.allSatisfy({ $0.valid && Garment.filled($0.layer) }) else { throw AppFailure.invalid }
        var slotDrafts = [SlotDraft]()
        for original in slots {
            var slot = original
            Self.normalizeColor(&slot)
            let color: ColorValue
            do {
                color = try ColorEngine.color(name: slot.color_name ?? "", hex: slot.color_hex)
            } catch {
                throw AppFailure.invalid
            }
            slotDrafts.append(SlotDraft(id: UUID().uuidString.lowercased(),
                                        layer: slot.layer ?? "",
                                        styleType: slot.style_type ?? "",
                                        fit: slot.fit ?? "常规",
                                        colorName: color.colorName,
                                        colorHex: color.colorHex))
        }
        guard !slotDrafts.isEmpty else { throw AppFailure.invalid }
        let id = UUID().uuidString.lowercased()
        let ops = StoreCaptureOps(store: store,
                                  media: media,
                                  source: .look(id: id, season: season, slots: slotDrafts, photo: photo),
                                  fault: fault)
        let result = CaptureTransaction.run(ops, count: 1)
        try Self.requireSuccess(result)
        guard let saved = result.ids.first else { throw AppFailure.invalid }
        return saved
    }

    // MARK: - 多件（合照拆解）

    /// 后台预裁切多件（不占主线程；原图只解码一次，避免每件重复解码）。
    ///
    /// 校验口径与 `StoreCaptureOps.stage(.pieces)` 保持一致：属性不合法 / 缺裁切框 / 颜色不可归一的件不裁，
    /// 交给事务按原规则记 `invalid_garment` / `crop_failed`；裁切本身失败记 `cropFailed`。
    func preCropPieces(_ pieces: [Garment], from photo: PreparedPhoto) async -> PreCroppedPieces {
        var indexed = [(Int, [Double])]()
        for index in pieces.indices {
            let original = pieces[index]
            guard original.valid else { continue }
            var piece = original
            Self.normalizeColor(&piece)
            guard let bbox = piece.bbox else { continue }
            guard (try? ColorEngine.color(name: piece.color_name ?? "", hex: piece.color_hex)) != nil else { continue }
            indexed.append((index, bbox))
        }
        let results = await ImagePipeline.cropBatch(originalURL: photo.originalURL, bboxes: indexed.map { $0.1 })
        var out = PreCroppedPieces()
        for (position, result) in results.enumerated() {
            switch result {
            case .success(let crop):
                out.crops[indexed[position].0] = crop
            case .failure:
                out.cropFailed.insert(indexed[position].0)
            }
        }
        return out
    }

    /// 逐件裁切入库：内容问题按件进 `skipped`；**任一落盘/插库失败整批回滚**（抛 `AppFailure.storage`），
    /// 一件都不留，草稿可重试。
    ///
    /// `preCropped` 非空时优先复用后台预裁切产物（`Ingest.save` 走这条路径，主线程不再解码/裁切）；
    /// 为 nil 或某件无产物时退回原同步裁切，保证单测 / 旧调用点行为不变。
    @discardableResult
    func savePieces(_ pieces: [Garment],
                    from photo: PreparedPhoto,
                    fault: FaultInjection? = nil,
                    preCropped: PreCroppedPieces? = nil) throws -> PiecesResult {
        guard !pieces.isEmpty else { throw AppFailure.invalid }
        let ops = StoreCaptureOps(store: store,
                                  media: media,
                                  source: .pieces(pieces, photo, preCropped),
                                  fault: fault)
        defer { Self.removeTempCrops(preCropped) }
        let result = CaptureTransaction.run(ops, count: pieces.count)
        try Self.requireSuccess(result)
        guard !result.ids.isEmpty else { throw AppFailure.invalid }
        return PiecesResult(ids: result.ids, savedIndices: result.savedIndices, skipped: result.skipped)
    }

    /// 清掉预裁切里没被 `finalize` 搬走的临时文件：成功件已搬走（删除是 no-op），
    /// 失败/回滚/未消费的件不留系统临时目录孤儿。
    private static func removeTempCrops(_ preCropped: PreCroppedPieces?) {
        guard let preCropped else { return }
        for crop in preCropped.crops.values {
            for url in [crop.originalURL, crop.previewURL, crop.thumbURL] {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - 整单回滚（Ingest 多行保存失败用）

    /// 回滚一批**刚保存**的行：硬删库行 + 按 id 删三档媒体（不进回收站、不动用户原有数据）。
    /// 返回清不掉的项（空 = 全部清理干净）。媒体路径由入库 id 唯一确定，不会误删别人的图。
    func rollback(_ rows: [CapturedRow]) -> [String] {
        var residuals = [String]()
        for row in rows.reversed() {
            for id in row.ids {
                do {
                    switch row.kind {
                    case .item: try store.rollbackInsertedItem(id: id)
                    case .look: try store.rollbackInsertedLook(id: id)
                    }
                } catch {
                    residuals.append("delete_row")
                    continue
                }
                let paths = [MediaStore.originalRelativePath(id: id),
                             MediaStore.previewRelativePath(id: id),
                             MediaStore.thumbRelativePath(id: id)]
                media.removeFiles(paths)
                if paths.contains(where: { media.exists($0) }) {
                    residuals.append("discard_media")
                }
            }
        }
        return residuals
    }

    // MARK: - 共用规则

    /// VLM 色名先按 ColorEngine 归一：预设色/同义词直接落标准 Hex，归不了保留原词并给最近预设色兜底。
    static func normalizeColor(_ garment: inout Garment) {
        let name = (garment.color_name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = ColorEngine.palette[name] {
            garment.color_name = name
            garment.color_hex = hex
            return
        }
        let validHex = (garment.color_hex ?? "").range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil
        if validHex && !name.isEmpty {
            garment.color_name = name
            return
        }
        if let preset = ColorEngine.presetName(name) {
            garment.color_name = preset
            garment.color_hex = ColorEngine.palette[preset]
            return
        }
        let near = ColorEngine.nearest(hex: validHex ? (garment.color_hex ?? "#808080") : "#808080")
        garment.color_name = name.isEmpty ? near.name : name
        garment.color_hex = ColorEngine.palette[near.name]
    }

    /// 事务失败 → 统一的存储错误；回滚没清干净单独上报（上层必须报错保稿）。
    private static func requireSuccess<ID: Hashable>(_ result: CaptureTransactionResult<ID>) throws {
        guard result.rolledBack else { return }
        if !result.rollbackFailures.isEmpty {
            throw CaptureRollbackFailure(residuals: result.rollbackFailures)
        }
        throw AppFailure.storage
    }
}

/// `CaptureTransaction` 的 App 侧适配：把裁切/落盘/插库/回滚接到 `MediaStore`/`LocalStore`。
@MainActor
private final class StoreCaptureOps: CaptureTransactionOps {
    enum Source {
        case item(id: String, garment: Garment, color: ColorValue, photo: PreparedPhoto)
        case look(id: String, season: String, slots: [SlotDraft], photo: PreparedPhoto)
        case pieces([Garment], PreparedPhoto, CaptureService.PreCroppedPieces?)
    }

    let store: LocalStore
    let media: MediaStore
    let source: Source
    let fault: CaptureService.FaultInjection?

    private var itemDrafts: [Int: ItemDraft] = [:]
    private var lookDraft: LookDraft?

    init(store: LocalStore,
         media: MediaStore,
         source: Source,
         fault: CaptureService.FaultInjection?) {
        self.store = store
        self.media = media
        self.source = source
        self.fault = fault
    }

    func stage(_ index: Int) throws -> MediaPaths {
        if fault?.step == .stage, fault?.index == index { throw AppFailure.storage }
        switch source {
        case let .item(id, garment, color, photo):
            let paths = try finalizeCopy(of: photo, id: id)
            itemDrafts[index] = ItemDraft(id: id,
                                          styleType: garment.style_type ?? "",
                                          fit: garment.fit ?? "常规",
                                          layers: garment.layers ?? [],
                                          colorName: color.colorName,
                                          colorHex: color.colorHex,
                                          originalImagePath: paths.original,
                                          previewImagePath: paths.preview,
                                          thumbImagePath: paths.thumb)
            return paths

        case let .look(id, season, slots, photo):
            let paths = try finalizeCopy(of: photo, id: id)
            lookDraft = LookDraft(id: id,
                                  season: season,
                                  coverImagePath: paths.original,
                                  previewImagePath: paths.preview,
                                  thumbImagePath: paths.thumb,
                                  slots: slots)
            return paths

        case let .pieces(pieces, photo, preCropped):
            let original = pieces[index]
            guard original.valid else { throw CapturePieceSkip.invalidGarment }
            var piece = original
            CaptureService.normalizeColor(&piece)
            guard let bbox = piece.bbox else { throw CapturePieceSkip.cropFailed }
            let color: ColorValue
            do {
                color = try ColorEngine.color(name: piece.color_name ?? "", hex: piece.color_hex)
            } catch {
                throw CapturePieceSkip.invalidGarment
            }
            let cropped: CroppedPhoto
            if let preCropped {
                if preCropped.cropFailed.contains(index) { throw CapturePieceSkip.cropFailed }
                if let cached = preCropped.crops[index] {
                    cropped = cached
                } else {
                    // 预裁切没覆盖到（理论上只有不合法的件才会这样）：退回同步裁切，保持旧语义。
                    cropped = try Self.cropOnMain(originalURL: photo.originalURL, bbox: bbox)
                }
            } else {
                cropped = try Self.cropOnMain(originalURL: photo.originalURL, bbox: bbox)
            }
            let id = UUID().uuidString.lowercased()
            let croppedPhoto = PreparedPhoto(id: id,
                                             originalURL: cropped.originalURL,
                                             previewURL: cropped.previewURL,
                                             thumbURL: cropped.thumbURL)
            let paths: MediaPaths
            do {
                paths = try media.finalize(prepared: croppedPhoto)
            } catch {
                // 落盘失败：把裁切临时文件也清掉，别把系统临时目录当垃圾桶。
                [croppedPhoto.originalURL, croppedPhoto.previewURL, croppedPhoto.thumbURL]
                    .forEach { try? FileManager.default.removeItem(at: $0) }
                throw error
            }
            itemDrafts[index] = ItemDraft(id: id,
                                          styleType: piece.style_type ?? "",
                                          fit: piece.fit ?? "常规",
                                          layers: piece.layers ?? [],
                                          colorName: color.colorName,
                                          colorHex: color.colorHex,
                                          originalImagePath: paths.original,
                                          previewImagePath: paths.preview,
                                          thumbImagePath: paths.thumb)
            return paths
        }
    }

    /// 同步裁切回退路径（仅单测/未预裁切时使用）：裁切内容问题（框太小/解不出来）按件跳过；
    /// 文件系统错误按存储失败整批回滚。
    private static func cropOnMain(originalURL: URL, bbox: [Double]) throws -> CroppedPhoto {
        do {
            return try ImagePipeline.crop(originalURL: originalURL, bbox: bbox)
        } catch {
            if let failure = error as? AppFailure, failure == AppFailure.invalid { throw CapturePieceSkip.cropFailed }
            throw error
        }
    }

    func insert(_ media: MediaPaths, at index: Int) throws -> String {
        if fault?.step == .insert, fault?.index == index { throw AppFailure.storage }
        do {
            switch source {
            case .item:
                guard let draft = itemDrafts[index] else { throw AppFailure.storage }
                _ = try store.insertItem(draft)
                return draft.id
            case .look:
                guard let draft = lookDraft else { throw AppFailure.storage }
                _ = try store.insertLook(draft)
                return draft.id
            case .pieces:
                guard let draft = itemDrafts[index] else { throw AppFailure.storage }
                _ = try store.insertItem(draft)
                return draft.id
            }
        } catch {
            throw AppFailure.storage
        }
    }

    func discardMedia(_ paths: MediaPaths) -> Bool {
        let all = [paths.original, paths.preview, paths.thumb]
        media.removeFiles(all)
        return all.allSatisfy { !media.exists($0) }
    }

    func deleteItem(_ id: String) -> Bool {
        do {
            switch source {
            case .look: try store.rollbackInsertedLook(id: id)
            case .item, .pieces: try store.rollbackInsertedItem(id: id)
            }
        } catch {
            return false
        }
        switch source {
        case .look: return store.look(id: id) == nil
        case .item, .pieces: return store.item(id: id) == nil
        }
    }

    /// 保存用的**一次性副本**：`MediaStore.finalize` 会 move 文件，直接吃掉表单里的原稿
    /// 会让「失败后重试」丢图（复审 ①：回滚要保稿）。多件是裁切产物，不需要复制。
    private func finalizeCopy(of photo: PreparedPhoto, id: String) throws -> MediaPaths {
        let copy = try stagedCopy(of: photo, id: id)
        do {
            return try media.finalize(prepared: copy)
        } catch {
            media.removeFiles([media.relativePath(for: copy.originalURL),
                               media.relativePath(for: copy.previewURL),
                               media.relativePath(for: copy.thumbURL)])
            throw error
        }
    }

    private func stagedCopy(of photo: PreparedPhoto, id: String) throws -> PreparedPhoto {
        var written = [URL]()
        func copy(_ url: URL, _ suffix: String) throws -> URL {
            let data = try Data(contentsOf: url)
            let target = try media.writeTempJPEG(data, prefix: id + "-" + suffix)
            written.append(target)
            return target
        }
        do {
            let original = try copy(photo.originalURL, "original")
            let preview = try copy(photo.previewURL, "preview")
            let thumb = try copy(photo.thumbURL, "thumb")
            return PreparedPhoto(id: id,
                                 originalURL: original,
                                 previewURL: preview,
                                 thumbURL: thumb)
        } catch {
            written.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
    }
}

/// 素材三档落盘：任一档写失败都抛错并**清掉已写的临时文件**，绝不返回断链路径
/// （复审 ④：种子/导入都不能插入指向不存在文件的库行）。
@MainActor
enum MediaStaging {
    static func stage(id: String, data: Data, media: MediaStore) throws -> MediaPaths {
        try stage(id: id,
                  data: data,
                  write: { data, suffix in try media.writeTempJPEG(data, prefix: id + "-" + suffix) },
                  cleanup: { urls in urls.forEach { try? FileManager.default.removeItem(at: $0) } },
                  finalize: { try media.finalize(prepared: $0) })
    }

    /// 可注入写入器/清理器：单测把第二档写成失败，验证抛错且第一档临时文件被清掉。
    static func stage(id: String,
                      data: Data,
                      write: (Data, String) throws -> URL,
                      cleanup: ([URL]) -> Void,
                      finalize: (PreparedPhoto) throws -> MediaPaths) throws -> MediaPaths {
        var written = [URL]()
        do {
            let original = try write(data, "original")
            written.append(original)
            let preview = try write(data, "preview")
            written.append(preview)
            let thumb = try write(data, "thumb")
            written.append(thumb)
            return try finalize(PreparedPhoto(id: id,
                                              originalURL: original,
                                              previewURL: preview,
                                              thumbURL: thumb))
        } catch {
            cleanup(written)
            throw error
        }
    }
}
