import Foundation

/// 每次动作独占临时目录：三档、裁切与识别中间文件都写在这里，成功提交后才离开，失败整目录清理。
@MainActor
private final class CaptureBatch {
    let scratch: MediaStore
    let store: LocalStore
    private let deadline = ContinuousClock.now.advanced(by: AIServiceProvider.totalBudget)

    init(_ store: LocalStore) {
        self.store = store
        scratch = MediaStore(root: store.media.tmpRoot.appendingPathComponent(UUID().uuidString))
    }

    func clean() {
        try? FileManager.default.removeItem(at: scratch.root)
    }

    func check() throws {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { throw AIFailure.timeout }
    }

    /// 正式媒体目录快照（相对 `OOTDLocal` 根）：提交失败时据此回收本次新增文件，不留孤儿；
    /// 快照失败返回 nil，此时宁可不清理也不能把既有文件当新增删掉。
    private func mediaFiles() -> Set<String>? {
        guard let subpaths = try? FileManager.default.subpathsOfDirectory(atPath: store.media.mediaRoot.path) else {
            return nil
        }
        return Set(subpaths.map { "Media/" + $0 })
    }

    /// 经 P3 `CaptureService` 落库：存储失败时 `CaptureService` 已整批回滚，这里再兜底清掉
    /// 本次新增的媒体文件（含已 finalize 的三档与裁切件），绝不把半批当成功。
    func deliver<T>(_ work: () throws -> T) throws -> T {
        let before = mediaFiles()
        do {
            return try work()
        } catch {
            if let before, let after = mediaFiles() {
                store.media.removeFiles(Array(after.subtracting(before)))
            }
            throw error
        }
    }

    // 不等待忽略取消的模型任务。后台任务只持有输入字节，不能访问临时文件或提交数据。
    func withTimeout<T: Sendable>(until limit: ContinuousClock.Instant? = nil,
                                  _ operation: @escaping @Sendable () async -> T) async throws -> T {
        try check()
        let end = min(deadline, limit ?? ContinuousClock.now.advanced(by: AIServiceProvider.callBudget))
        guard ContinuousClock.now < end else { throw AIFailure.timeout }
        let (stream, continuation) = AsyncStream<T>.makeStream()
        let work = Task.detached {
            continuation.yield(await operation())
            continuation.finish()
        }
        let timer = Task {
            try await Task.sleep(until: end, clock: .continuous)
            continuation.finish()
        }
        defer {
            work.cancel()
            timer.cancel()
            continuation.finish()
        }
        for await value in stream {
            guard ContinuousClock.now < end else { throw AIFailure.timeout }
            return value
        }
        throw AIFailure.timeout
    }

    // 两次请求共享一个识别截止时间。首问在时限内交付后，只有补问可以降级。
    private func recognize<T: Sendable>(_ first: @escaping @Sendable () async -> T?,
                                         followUp: @escaping @Sendable (T, ContinuousClock.Instant) async -> T?) async throws -> T? {
        let end = min(deadline, ContinuousClock.now.advanced(by: AIServiceProvider.callBudget))
        guard let primary = try await withTimeout(until: end, first) else { return nil }
        let completed = try? await withTimeout(until: end) { await followUp(primary, end) }
        try check()
        return completed ?? primary
    }

    func recognizeLook(_ vision: VisionService, jpeg: Data) async throws -> RecognizedLook? {
        guard let cloud = vision as? CloudVisionClient, cloud.usesPresetRouting else {
            return try await withTimeout { await vision.recognizeLook(imageData: jpeg) }
        }
        return try await recognize({ await cloud.initialLook(jpeg) }) { primary, end in
            await cloud.completeLook(primary, imageData: jpeg, deadline: end)
        }
    }

    func recognizeMulti(_ vision: VisionService, jpeg: Data) async throws -> [RecognizedPiece]? {
        guard let cloud = vision as? CloudVisionClient, cloud.usesPresetRouting else {
            return try await withTimeout { await vision.recognizeMulti(imageData: jpeg) }
        }
        let result = try await recognize({ await cloud.initialMulti(jpeg) }) { primary, end in
            await cloud.completeMulti(primary, imageData: jpeg, deadline: end)
        }
        return result?.isEmpty == true ? nil : result
    }
}

/// 测试注入：Intent 侧保存事务第 `index` 件在 stage/insert 抛存储错误（生产恒为 nil）。
/// 用于验证 P3 二审「存储错误整批回滚并映射 `storage_failed`、不当作内容 skipped」。
@MainActor
enum AICaptureTestHooks {
    static var fault: CaptureService.FaultInjection?
}

extension AIService {
    private func capture(_ input: Data,
                         body: (CaptureBatch, PreparedPhoto, VisionService, Data) async throws -> Response) async throws -> Response {
        let batch = CaptureBatch(store)
        defer { batch.clean() }
        guard let vision = AIServiceProvider.vision(settings) else { throw AIFailure.vision }
        try batch.scratch.prepare()
        let photo: PreparedPhoto
        do { photo = try ImagePipeline.prepare(data: input, store: batch.scratch) }
        catch AppFailure.invalid { throw AIFailure.invalid }
        let jpeg = try ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 1024, quality: 0.8)
        return try await body(batch, photo, vision, jpeg)
    }

    private func layerNotice(_ names: [String?]) -> String {
        let items = names.enumerated().compactMap { index, name in
            name.map { "第\(index + 1)件\($0)" }
        }
        return items.isEmpty ? "" : "，请在 App 内确认分层（" + items.joined(separator: "、") + "）"
    }

    func saveInspiration(_ input: Data, season: String?) async throws -> Response {
        if let season, !seasons.contains(season) { throw AIFailure.invalid }
        return try await capture(input) { batch, photo, vision, jpeg in
            let result = try await batch.recognizeLook(vision, jpeg: jpeg)
            guard let result, !result.slots.isEmpty else { throw AIFailure.vision }
            var review = [String?]()
            let slots = result.slots.compactMap { slot -> Garment? in
                guard EngineLayers.all.contains(slot.layer), Garment.filled(slot.styleType), Garment.filled(slot.colorName),
                      (try? ColorEngine.color(name: slot.colorName, hex: slot.colorHex)) != nil else {
                    return nil
                }
                review.append(slot.needsLayerConfirmation ? slot.styleType : nil)
                let fit = Garment.filled(slot.fit) ? slot.fit : "常规"
                return Garment(layer: slot.layer, layers: [slot.layer], style_type: slot.styleType,
                               fit: fit, color_name: slot.colorName, color_hex: slot.colorHex)
            }
            guard !slots.isEmpty else { throw AIFailure.vision }
            try batch.check()
            _ = try AIAccess.checked(store, write: true)
            let chosen = season ?? settings.season
            let lookID: String
            do {
                lookID = try batch.deliver {
                    try CaptureService(store: store, media: store.media)
                        .saveLook(slots: slots, season: chosen, from: photo, fault: AICaptureTestHooks.fault)
                }
            } catch AppFailure.invalid {
                throw AIFailure.vision
            } catch let failure as AIFailure {
                throw failure
            } catch AppFailure.storage {
                throw AIFailure.storage
            } catch is CaptureRollbackFailure {
                throw AIFailure.storage
            } catch {
                throw AIFailure.storage
            }
            let summary = (store.look(id: lookID)?.slots ?? []).map {
                ["layer": $0.layer, "styleType": $0.styleType, "colorName": $0.colorName]
            }
            let count = summary.isEmpty ? slots.count : summary.count
            let skipped = result.slots.count - slots.count
            let partial = skipped > 0 ? "，跳过 \(skipped) 件，可在 App 内补充" : ""
            let warning = result.possibleOmissions ? "，可能有漏件" : ""
            return (["lookId": lookID, "slots": summary], "已存为灵感 · \(count) 件单品" + partial + warning + layerNotice(review))
        }
    }

    func saveWardrobeItem(_ input: Data, split: Bool?, fit: String?, layer: String?) async throws -> Response {
        if let layer, !EngineLayers.all.contains(layer) { throw AIFailure.invalid }
        return try await capture(input) { batch, photo, vision, jpeg in
            // B2：显式 split 直接跳过 classify；缺省先 classify，分类失败/超时在剩余总预算内按单件处理。
            let multi: Bool
            if let split {
                multi = split
            } else {
                let kind: ClassifyKind?
                do { kind = try await batch.withTimeout { await vision.classify(imageData: jpeg) } }
                catch { kind = nil }
                multi = kind == .multi
            }
            try batch.check()
            if multi {
                let result: CaptureService.PiecesResult
                let sourceCount: Int
                let possibleDuplicate: Bool
                let review: [String?]
                do {
                    let recognized = try await batch.recognizeMulti(vision, jpeg: jpeg)
                    let pieces = Array((recognized ?? []).prefix(12))
                    guard !pieces.isEmpty else { throw AIFailure.vision }
                    sourceCount = pieces.first?.sourceCount ?? pieces.count
                    possibleDuplicate = RecognizedPiece.hasLikelyDuplicate(pieces)
                    review = pieces.map { $0.needsLayerConfirmation ? $0.styleType : nil }
                    try batch.check()
                    _ = try AIAccess.checked(store, write: true)
                    let garments = pieces.map { piece in
                        Garment(layers: EngineLayers.normalize(piece.layers), style_type: piece.styleType,
                                fit: piece.fit, color_name: piece.colorName, color_hex: piece.colorHex,
                                bbox: piece.bbox.isEmpty ? nil : piece.bbox)
                    }
                    result = try batch.deliver {
                        try CaptureService(store: store, media: store.media)
                            .savePieces(garments, from: photo, fault: AICaptureTestHooks.fault)
                    }
                } catch let failure as AIFailure {
                    throw failure
                } catch AppFailure.invalid {
                    // 全部件失败（invalid_garment / crop_failed）才落到这里：按 B2 返回 vision_failed。
                    throw AIFailure.vision
                } catch AppFailure.storage {
                    // P3 二审：落盘/插库失败整批回滚后的存储错误 → storage_failed，绝不当作 skipped/成功。
                    throw AIFailure.storage
                } catch is CaptureRollbackFailure {
                    throw AIFailure.storage
                } catch {
                    throw AIFailure.storage
                }
                let saved = result.ids.compactMap { store.item(id: $0) }
                guard saved.count == result.ids.count, !saved.isEmpty else { throw AIFailure.vision }
                for item in saved { AIServiceProvider.enqueue(item.id, store: store) }
                let hint = layerNotice(result.savedIndices.map { review[$0] })
                let skipped = result.skipped.map { ["reason": $0] }
                return (["items": saved.map(itemJSON), "count": saved.count, "skipped": skipped],
                        "已存进衣橱 · \(saved.count) 件" + (possibleDuplicate || sourceCount > saved.count ? "，可能有漏件" : "") + hint)
            }
            let recognized = try await batch.withTimeout { await vision.recognizeSingle(imageData: jpeg) }
            guard let item = recognized else { throw AIFailure.vision }
            let layers = EngineLayers.normalize(layer.map { [$0] } ?? item.layers)
            let garment = Garment(layer: layer ?? item.layers.first, layers: layers,
                                  style_type: item.styleType, fit: fit ?? item.fit,
                                  color_name: item.colorName, color_hex: item.colorHex)
            guard garment.valid, (try? ColorEngine.color(name: item.colorName, hex: item.colorHex)) != nil else {
                throw AIFailure.vision
            }
            try batch.check()
            _ = try AIAccess.checked(store, write: true)
            let id: String
            do {
                id = try batch.deliver {
                    try CaptureService(store: store, media: store.media)
                        .saveItem(garment, from: photo, fault: AICaptureTestHooks.fault)
                }
            } catch AppFailure.invalid {
                throw AIFailure.vision
            } catch let failure as AIFailure {
                throw failure
            } catch AppFailure.storage {
                throw AIFailure.storage
            } catch is CaptureRollbackFailure {
                throw AIFailure.storage
            } catch {
                throw AIFailure.storage
            }
            guard let saved = store.item(id: id) else { throw AIFailure.storage }
            AIServiceProvider.enqueue(saved.id, store: store)
            let hint = layerNotice([layer == nil && item.needsLayerConfirmation ? item.styleType : nil])
            return (["items": [itemJSON(saved)], "count": 1, "skipped": []], "已存进衣橱 · 1 件" + hint)
        }
    }
}
