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
    /// 初始勾选项：多选入口默认全选；拍合照入口仅同色唯一最高分默认勾选，并列/异色低置信/无候选为 nil。
    let defaultSelection: String?
    /// 拍合照入口：最高分候选全部为异色低置信（不得默认勾选/不得被全选选中，只能明确点选）。
    var isLowConfidence: Bool = false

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

    /// 拍合照入口：1 行 = 1 个识别件（行数恒等于识别件数）；候选取匹配结果的最高分候选；
    /// 只有同色唯一最高分才默认勾选（并列/异色低置信默认不勾，必须明确点选 chip）。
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
                                    defaultSelection: match.defaultItemId,
                                    isLowConfidence: match.isLowConfidence)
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

    /// 可被「全选/取消全选」操作的行（有明确默认候选：多选行 / 同色唯一最高分）。
    /// 并列候选、异色低置信等未决行不在内：必须用户显式点 chip，显式选择不被全选/取消全选改动。
    var actionableRows: [DeleteConfirmRow] {
        rows.filter { row in
            guard row.hasCandidates, let selected = row.defaultSelection else { return false }
            return row.candidateIds.contains(selected)
        }
    }

    /// 是否存在可操作项；无任何可操作项时「全选/取消全选」按钮禁用、toggleAll 不动作。
    var hasActionableRows: Bool { !actionableRows.isEmpty }

    /// 所有可操作项是否都已勾选（决定按钮显示「取消全选」还是「全选」）。
    /// 只看 `actionableRows`，不含并列/异色未决行（它们未选也不算「未全选」）。
    var allActionableSelected: Bool {
        let rows = actionableRows
        guard !rows.isEmpty else { return false }
        return rows.allSatisfy { selection[$0.id] != nil }
    }

    /// 所有可移出的行（含未决行）都已勾选（兼容旧语义/测试；UI 全选按钮用 `allActionableSelected`）。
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

    /// 点整行：
    /// - 已勾选 → 取消该行；
    /// - 未勾选且有明确默认（多选行 / 同色唯一最高分）→ 勾选默认项；
    /// - **未决（并列候选 / 异色低置信，`defaultSelection == nil`）→ 跳过**，必须明确点选 chip，绝不默认勾选第一个候选。
    mutating func toggleRow(_ row: DeleteConfirmRow) {
        guard row.hasCandidates else { return }
        if selection[row.id] != nil {
            selection[row.id] = nil
        } else if let selected = row.defaultSelection, row.candidateIds.contains(selected) {
            selection[row.id] = selected
        }
    }

    /// 全选可操作项：只勾选有明确默认候选的行；**并列/异色低置信未决行跳过**（必须明确点选 chip）。
    /// **用户已显式点选的并列/异色行原样保留**（不清除、不改写）。
    mutating func selectAll() {
        for row in actionableRows where selection[row.id] == nil {
            if let selected = row.defaultSelection, row.candidateIds.contains(selected) {
                selection[row.id] = selected
            }
        }
    }

    /// 取消全选：只取消可操作项（有默认候选的行）；**保留用户显式点选/显式选择**（并列/异色未决行）。
    mutating func deselectActionable() {
        for row in actionableRows {
            selection[row.id] = nil
        }
    }

    /// 取消全选（只取消可操作项，保留用户显式选择）；与 UI「取消全选」同语义。
    mutating func clearAll() {
        deselectActionable()
    }

    /// 彻底清空所有选择（连同用户显式点选的并列/异色行；用于重置/测试）。
    mutating func resetAll() {
        selection.removeAll()
    }

    /// 全选/取消全选（只作用于可操作项）：
    /// - 无任何可操作项 → 不动作（UI 禁用按钮）；
    /// - 全部可操作项已选 → 取消全选（只清可操作项，保留用户显式点选）；
    /// - 否则 → 全选可操作项（同样保留用户显式点选）。
    /// 连点两次在「可操作项全未选 ↔ 全选」之间切换；不会选中/取消并列 A/B 或异色低置信未决行。
    mutating func toggleAll() {
        guard hasActionableRows else { return }
        if allActionableSelected {
            deselectActionable()
        } else {
            selectAll()
        }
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

/// 确认清单提交结果：`removed` = 实际移出件数（`deleteItems` 返回的实际提交计数），`checked` = 清单勾选件数。
/// P1 第 2 轮后 `deleteItems` 保留「忽略缺失 id」契约并按实际移出计数返回；
/// 两者不等说明清单/衣橱状态已变化（如确认期间 B 已被别处移走），必须提示复核，不能谎报成功件数。
struct DeleteSubmitOutcome: Equatable {
    let removed: Int
    let checked: Int

    init(removed: Int, checked: Int) {
        self.removed = max(0, removed)
        self.checked = max(0, checked)
    }

    var isMismatch: Bool { removed != checked }
    var missingCount: Int { max(0, checked - removed) }

    /// 父层 toast：正常 `已移出衣橱 · N 件`；件数不等时给实际件数并提示复核。
    var toastText: String {
        guard isMismatch else { return "已移出衣橱 · \(removed) 件" }
        if removed == 0 { return "清单已变化：勾选的 \(checked) 件已不在衣橱，请复核" }
        return "已移出衣橱 · \(removed) 件（勾选 \(checked) 件，\(missingCount) 件已不在衣橱，请复核）"
    }

    /// 清单内复核提示（供调试/后续展示；与 toastText 同口径）。
    var localizedToast: String {
        guard isMismatch else { return AppLanguage.text("已移出衣橱 · %@ 件", String(removed)) }
        if removed == 0 {
            return AppLanguage.text("清单已变化：勾选的 %@ 件已不在衣橱，请复核", String(checked))
        }
        return AppLanguage.text("已移出衣橱 · %@ 件（勾选 %@ 件，%@ 件已不在衣橱，请复核）",
                                String(removed), String(checked), String(missingCount))
    }

    var reviewMessage: String? {
        guard isMismatch else { return nil }
        if removed == 0 { return "清单已变化：勾选的 \(checked) 件已不在衣橱，请复核" }
        return "实际移出 \(removed) 件，勾选 \(checked) 件，有 \(missingCount) 件已不在衣橱，请复核"
    }
}

/// 衣橱页「最近删除」角标状态：件数读取失败不静默当 0 件，显示「未知」。
enum TrashBadge: Equatable {
    case count(Int)
    case unknown

    var title: String {
        switch self {
        case .count(let value): return value > 0 ? "最近删除 \(value)" : "最近删除"
        case .unknown: return "最近删除 未知"
        }
    }

    var accessibilityValue: String {
        switch self {
        case .count(let value): return "\(value)"
        case .unknown: return "未知"
        }
    }
}

/// 确认清单/单删文案（②：读失败、无匹配、无候选、单删 0 件必须区分，不混）。
enum DeleteListNotice {
    /// 衣橱清单读取失败（读失败 → 错误提示，不当作无匹配/空清单）。
    static let readFailure = "衣橱清单读取失败，请重试"
    /// 多选确认清单：所选单品都已不在衣橱（无匹配/空清单提示）。
    static let noSelectionMatch = "所选单品已不在衣橱"
    /// 拍合照确认清单：该识别件在衣橱里没有相近候选。
    static let noCandidate = "衣橱里没找到这件"
    /// 单件删除：实际移出 0 件（已被别处移走/已不在衣橱）时的准确提示，不得报「已移出」。
    static let singleDeleteGone = "该单品已不在衣橱"

    /// 单件删除结果：`removed > 0` 返回 nil（成功可报「已移出」）；0 件返回准确失败提示。
    static func singleDeleteFailure(removed: Int) -> String? {
        removed > 0 ? nil : singleDeleteGone
    }
}

/// 最近删除列表加载状态机（纯逻辑，可单测）：
/// ③ 清理失败进入不可用后，revision 触发的自动刷新不得清空错误态/用陈旧列表覆盖；
/// 只有成功的重试/重新进入（清理成功、恢复可用）才恢复列表与错误态。
struct TrashListModel: Equatable {
    private(set) var items: [TrashedItem] = []
    private(set) var loaded = false
    private(set) var loadFailed = false

    init() {}

    /// 进入/重试：先尝试清理（可抛错），成功后再读列表；清理失败保持错误态、不展示陈旧列表。
    mutating func load(purge: () throws -> Void, read: () throws -> [TrashedItem]) {
        do {
            try purge()
            items = try read()
            loadFailed = false
        } catch {
            items = []
            loadFailed = true
        }
        loaded = true
    }

    /// revision 变化触发的自动刷新：回收站不可用时保留错误态与当前展示（不清空错误、不读陈旧列表）；
    /// 可用时才重读列表（读失败也保留错误态）。
    mutating func refresh(unavailable: Bool, read: () throws -> [TrashedItem]) {
        guard !unavailable else {
            loadFailed = true
            loaded = true
            return
        }
        do {
            items = try read()
            loadFailed = false
        } catch {
            loadFailed = true
        }
        loaded = true
    }
}
