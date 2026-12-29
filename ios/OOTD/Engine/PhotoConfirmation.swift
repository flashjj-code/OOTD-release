import Foundation

/// 只在默认智谱拍照批删中使用。候选来自兼容层，编号只在本行、本次请求内有效。
enum PhotoConfirmation {
    private static func family(_ style: String) -> String {
        for words in ["短裤", "裙", "裤", "T恤", "衬衫", "卫衣", "毛衣 针织衫", "羽绒服 棉服",
                      "风衣", "夹克 牛仔外套", "大衣", "帽 帽子", "靴 靴子", "鞋 鞋子", "包"] {
            if words.split(separator: " ").contains(where: { style.hasSuffix(String($0)) }) { return words }
        }
        return style
    }

    static func shortlist(_ piece: RecognizedPiece, items: [WardrobeItem], count: Int) -> [String] {
        guard !piece.styleType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !piece.layers.isEmpty, !piece.colorName.isEmpty,
              (piece.sourceCount == 1 && count == 1) || piece.bbox.count == 4 else { return [] }
        let byID = Dictionary(grouping: items, by: \.id)
        let candidates = PhotoDeleteMatcher.match(piece: piece, items: items).candidates
        guard candidates.allSatisfy({ byID[$0.itemId]?.count == 1 && !$0.itemId.isEmpty }) else { return [] }
        let kind = family(piece.styleType)
        // 同分保留原匹配顺序。先确定前三，再检查图片，不能跳过缺图项补位。
        let scored = candidates.compactMap { candidate -> (String, Int)? in
            guard let item = byID[candidate.itemId]?.first else { return nil }
            let score = (family(item.styleType) == kind ? 4 : 0)
                + (item.colorName == piece.colorName ? 2 : 0)
                + (item.styleType == piece.styleType ? 1 : 0)
            return (item.id, score)
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(3).map { $0.0 }
    }

    // 对图确认仍看当前候选。分层不确定时，只允许新旧前三候选共有的 ID 自动勾选。
    private static func canSelect(_ id: String, for piece: RecognizedPiece, items: [WardrobeItem], count: Int) -> Bool {
        guard shortlist(piece, items: items, count: count).contains(id) else { return false }
        guard let prior = piece.priorMatch else { return true }
        var previous = piece
        previous.layers = prior.layers
        previous.styleType = prior.style
        return shortlist(previous, items: items, count: count).contains(id)
    }

    static func rows(pieces: [RecognizedPiece], items: [WardrobeItem], confirmed: [Int: String]) -> [DeleteConfirmRow] {
        let manual = DeleteConfirmBuilder.photo(pieces: pieces, items: items)
        let frequencies = Dictionary(grouping: confirmed.values, by: { $0 })
        return manual.enumerated().map { index, row in
            var selected: String?
            var ids = row.candidateIds
            let piece = pieces[index]
            // 缺色或空款式无法评分时，只提供同层手选，不生成默认选择。
            if ids.isEmpty, piece.styleType.isEmpty || piece.colorName.isEmpty {
                let layers = Set(piece.layers)
                ids = items.filter { !layers.isDisjoint(with: $0.layers) }.map(\.id)
            }
            if let id = confirmed[index], frequencies[id]?.count == 1,
               canSelect(id, for: piece, items: items, count: pieces.count) {
                selected = id
                if !ids.contains(id) { ids.append(id) }
            }
            return DeleteConfirmRow(id: row.id, kind: row.kind, itemId: nil, pieceIndex: index,
                                    piece: pieces[index], candidateIds: ids, defaultSelection: selected,
                                    isLowConfidence: selected == nil && row.isLowConfidence)
        }
    }
}

// 每次拍摄独享的计时和结果。无论图片适配器是否响应取消，到期都立即交付已确认行。
@MainActor
final class PhotoConfirmationRun {
    private var finished: CheckedContinuation<[Int: String], Never>?
    private var accepted = [Int: String]()
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    private func finish() {
        guard let continuation = finished else { return }
        finished = nil
        worker?.cancel()
        timer?.cancel()
        worker = nil
        timer = nil
        // 先汇总到截止时间为止的全部答复；同一 ID 重复确认时，不能先到先得。
        let counts = Dictionary(grouping: accepted.values, by: { $0 })
        continuation.resume(returning: accepted.filter { counts[$0.value]?.count == 1 })
    }

    static func run(pieces: [RecognizedPiece], items: [WardrobeItem], budget: Duration = .seconds(60),
                    prepare: @escaping @MainActor (RecognizedPiece, [String]) async -> Data?,
                    confirm: @escaping @MainActor (Data, [String], ContinuousClock.Instant) async -> String?) async -> [Int: String] {
        let run = PhotoConfirmationRun()
        let deadline = ContinuousClock.now.advanced(by: budget)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                run.finished = continuation
                guard !Task.isCancelled else { run.finish(); return }
                run.timer = Task {
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    if !Task.isCancelled { run.finish() }
                }
                run.worker = Task {
                    defer { run.finish() }
                    for (index, piece) in pieces.enumerated() {
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                        let ids = PhotoConfirmation.shortlist(piece, items: items, count: pieces.count).shuffled()
                        guard !ids.isEmpty, let jpeg = await prepare(piece, ids) else { continue }
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                        let choice = await confirm(jpeg, ids, deadline)
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                        if let choice, ids.contains(choice) { run.accepted[index] = choice }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in run.finish() }
        }
    }
}
