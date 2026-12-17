import Foundation

/// 确认清单的一行（纯数据，不依赖 UI 与图片；两个入口共用组件但行的主数据模型不同）。
struct DeleteConfirmRow: Identifiable, Equatable {
    enum Kind: Equatable {
        /// 多选入口：1 行 = 1 个已选衣橱单品。
        case multiSelect
        /// 拍合照入口：1 行 = 合照里识别出的 1 件。
        case photo
    }

    /// 行标识：多选 = 衣橱单品 id；拍合照 = `piece-<识别件下标>`。
    let id: String
    let kind: Kind
    /// 多选入口：该行唯一对应的衣橱单品 id；拍合照入口为 nil。
    let itemId: String?
    /// 拍合照入口：识别件在 `recognizeMulti` 结果里的下标；多选入口为 nil。
    let pieceIndex: Int?
    /// 拍合照入口：识别件；多选入口为 nil。
    let piece: RecognizedPiece?
    /// 该行可选的衣橱单品 id：
    /// - 多选入口：`[itemId]`；
    /// - 拍合照入口：最高分候选（唯一最高分 1 个；并列最高分全部列出；无候选为空）。
    let candidateIds: [String]
    /// 初始勾选项：多选入口默认全选；拍合照入口仅唯一最高分默认勾选，并列/无候选为 nil。
    let defaultSelection: String?

    /// 拍合照入口的并列候选（同一行多个最高分 chips）。
    var isTied: Bool { kind == .photo && candidateIds.count > 1 }
    /// 是否有可移出的衣橱单品（拍合照无候选时为 false，行内提示「衣橱里找不到相近单品」）。
    var hasCandidates: Bool { !candidateIds.isEmpty }
}

/// 由入口数据构造确认清单行（纯函数，可单测）。
enum DeleteConfirmBuilder {
    /// 多选入口：1 行 = 1 个已选衣橱单品（按衣橱顺序；默认全部勾选）。
    static func multiSelect(ids: [String], items: [WardrobeItem]) -> [DeleteConfirmRow] {
        let wanted = Set(ids)
        return items.filter { wanted.contains($0.id) }.map { item in
            DeleteConfirmRow(id: item.id,
                             kind: .multiSelect,
                             itemId: item.id,
                             pieceIndex: nil,
                             piece: nil,
                             candidateIds: [item.id],
                             defaultSelection: item.id)
        }
    }

    /// 拍合照入口：1 行 = 1 个识别件（行数恒等于识别件数）；候选取匹配结果的最高分候选。
    static func photo(pieces: [RecognizedPiece], items: [WardrobeItem]) -> [DeleteConfirmRow] {
        let matches = PhotoDeleteMatcher.match(pieces: pieces, items: items)
        return pieces.enumerated().map { index, piece in
            let match = index < matches.count ? matches[index] : .empty(pieceIndex: index)
            let top = match.topCandidates.map(\.itemId)
            return DeleteConfirmRow(id: "piece-\(index)",
                                    kind: .photo,
                                    itemId: nil,
                                    pieceIndex: index,
                                    piece: piece,
                                    candidateIds: top,
                                    defaultSelection: match.defaultItemId)
        }
    }
}

/// 确认清单的勾选状态（纯逻辑，可单测；不依赖 UI）。
struct DeleteSelectionModel: Equatable {
    let rows: [DeleteConfirmRow]
    /// rowId → 当前勾选的衣橱单品 id；缺省 = 该行未勾选。
    private(set) var selection: [String: String]

    init(rows: [DeleteConfirmRow]) {
        self.rows = rows
        var initial = [String: String]()
        for row in rows {
            if let selected = row.defaultSelection, row.candidateIds.contains(selected) {
                initial[row.id] = selected
            }
        }
        selection = initial
    }

    func selectedItem(for row: DeleteConfirmRow) -> String? { selection[row.id] }
    func selectedItem(rowID: String) -> String? { selection[rowID] }
    func isSelected(rowID: String, itemID: String) -> Bool { selection[rowID] == itemID }

    /// 当前勾选的全部衣橱单品 id（按行顺序去重；两行选中同一件时只算 1 件）。
    var selectedIds: [String] {
        var seen = Set<String>()
        var result = [String]()
        for row in rows {
            guard let id = selection[row.id], !seen.contains(id) else { continue }
            seen.insert(id)
            result.append(id)
        }
        return result
    }

    /// 勾选件数（= 主按钮「移出 N 件」的 N）。
    var count: Int { selectedIds.count }

    /// 有候选可移出的行（拍合照无候选行不计入全选/取消全选）。
    var selectableRows: [DeleteConfirmRow] { rows.filter(\.hasCandidates) }

    /// 所有可移出的行都已勾选。
    var allSelected: Bool {
        let rows = selectableRows
        guard !rows.isEmpty else { return false }
        return rows.allSatisfy { selection[$0.id] != nil }
    }

    /// 点选/取消某一行里的某件候选：点已选中的 → 取消该行；点未选中的 → 改选/勾选该件。
    mutating func toggle(rowID: String, itemID: String) {
        guard let row = rows.first(where: { $0.id == rowID }), row.candidateIds.contains(itemID) else { return }
        if selection[rowID] == itemID {
            selection[rowID] = nil
        } else {
            selection[rowID] = itemID
        }
    }

    /// 点整行：已勾选 → 取消；未勾选 → 选默认（并列候选无默认时选第一个候选）；无候选行不动。
    mutating func toggleRow(_ row: DeleteConfirmRow) {
        guard row.hasCandidates else { return }
        if selection[row.id] != nil {
            selection[row.id] = nil
        } else {
            selection[row.id] = row.defaultSelection ?? row.candidateIds.first
        }
    }

    /// 全选：多选入口恢复全选；拍合照入口给每个有候选的行勾上默认候选（并列行取第一个候选）。
    mutating func selectAll() {
        for row in selectableRows where selection[row.id] == nil {
            selection[row.id] = row.defaultSelection ?? row.candidateIds.first
        }
    }

    /// 取消全选：全部行置为未勾选。
    mutating func clearAll() {
        selection.removeAll()
    }

    mutating func toggleAll() {
        if allSelected { clearAll() } else { selectAll() }
    }
}

/// 相似款提示（与 `SimilarityEngine` 同源）：对当前勾选的衣橱单品，找衣橱里其余相似款。
enum DeleteSimilarity {
    /// `itemID` 在 `items` 里的相似款（排除自己；排序沿用 `SimilarityEngine.similar`）。
    static func similarItems(to itemID: String, in items: [WardrobeItem]) -> [WardrobeItem] {
        guard let target = items.first(where: { $0.id == itemID }) else { return [] }
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let subjects = items.map { SimilaritySubject(item: $0) }
        let similar = SimilarityEngine.similar(to: SimilaritySubject(item: target), in: subjects)
        return similar.compactMap { byId[$0.id] }
    }
}
