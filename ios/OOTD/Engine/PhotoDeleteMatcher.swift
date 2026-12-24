import Foundation

/// 仅为手选清单排序。保留全部候选，不产生默认选中项。
enum PhotoCandidateRanking {
    struct Entry {
        let item: WardrobeItem
        let score: Int
        let nameSimilarity: Double
        let exactOuterwear: Bool
    }

    private static let upper: Set<String> = ["outer", "mid", "inner"]

    // 先识别整件和复合词。只用于手选排序，不改变原衣橱数据或旧自动匹配。
    private static func family(_ style: String, preset: Bool) -> String? {
        let name = localizedStyle(style, preset: preset)
        if preset && RecognizedLook.coverall(name) { return "jumpsuit" }
        for (key, terms) in [
            ("dress","连衣裙 衬衫裙 长袍 连身裙 背带裙 吊带裙 礼服裙"),
            ("jumpsuit","连身裤 连体裤 背带裤"),
            ("skirt","裙"), ("pants","裤"),
            ("boots","靴 靴子"), ("shoes","鞋 鞋子 凉拖"),
            ("backpack","背包 双肩包 书包"),
            ("carry","手提包 托特包 手袋 购物袋 草编包 帆布包"),
            ("bag","包 包袋"), ("jacket","夹克 棉服 棉衣 棉袄 羽绒服 棉服外套 绗缝外套"),
            ("shirt","衬衫 衬衣"), ("sweater","毛衣 针织衫 针织短袖 短袖针织"), ("tee","T恤 体恤")
        ] {
            if terms.split(separator:" ").contains(where:{ name.hasSuffix(String($0)) }) { return key }
        }
        if preset && ["外套","外衣","风衣","雨衣","冲锋衣","大衣","皮衣","防晒衣","茄克"].contains(where:name.hasSuffix) {
            return "coat"
        }
        return nil
    }

    private static func category(_ family:String?) -> String? {
        switch family {
        case "boots","shoes": return "shoes"
        case "backpack","carry","bag": return "bag"
        case "skirt","pants": return "bottom"
        case "dress","jumpsuit": return family
        case "shirt","sweater","tee","jacket","coat": return "top"
        default: return nil
        }
    }

    // 以同色系 35、字面相近 60、同名 90 为基准；色差只做小幅排序修正。
    private static let familyBonus = 65
    private static let synonymBonus = 48
    private static let colorBonus = 12.0

    private static func domain(_ family:String?, _ layers:[String]) -> String? {
        if let type = category(family) {
            return ["shoes","bag"].contains(type) ? type : "clothing"
        }
        let domains = Set(layers.map { upper.contains($0) || $0 == "bottom" ? "clothing" : $0 })
        return domains.count == 1 ? domains.first : nil
    }

    static func rank(_ piece: RecognizedPiece, items: [WardrobeItem], rawColor: String = "", preset: Bool = true) -> [Entry] {
        let original = Set(EngineLayers.normalize(piece.layers))
        let layers = original.isDisjoint(with: upper) ? original : original.union(upper)
        let style = piece.styleType.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = family(style, preset: preset)
        let group = category(kind)
        let onePiece = group == "dress" || group == "jumpsuit"
        guard !layers.isEmpty || onePiece, let domain = domain(kind, piece.layers) else { return [] }
        let name = piece.colorName.isEmpty ? rawColor : piece.colorName
        // 清单的自定义色可能只有色名，补出的色值不能作为实测色差证据。
        let hex = preset && !rawColor.isEmpty && ColorEngine.palette[name] == nil ? "" : piece.colorHex
        let colors = colorGroups(name, hex: hex)
        let outerwear = kind == "jacket" || kind == "coat"
        guard !style.isEmpty || !colors.isEmpty else { return [] }
        var result = [Entry]()
        for item in items {
            let other = family(item.styleType, preset: preset)
            let sameKind = kind != nil && kind == other
            let relatedCoat = outerwear && (other == "jacket" || other == "coat")
            guard Self.domain(other,item.layers) == domain else { continue }
            let sameLayer = !original.isDisjoint(with: item.layers)
            let relation = PhotoDeleteMatcher.styleRelation(style, item.styleType)
            let score: Int
            if colors.isEmpty {
                score = relation.rank * 60 + (sameLayer ? 1 : 0)
            } else {
                let stylePoints = relation == .exact ? PhotoDeleteMatcher.exactStyleScore
                    : relation == .close ? PhotoDeleteMatcher.closeStyleScore : 0
                let matchesColor = !colors.isDisjoint(with: colorGroups(item.colorName, hex: item.colorHex))
                score = stylePoints * 3 + (matchesColor ? 35 : 0) + (sameLayer ? 15 : 0)
                    + (name == item.colorName ? 5 : 0)
            }
            var adjusted = score
            if domain == "clothing" && !sameKind {
                if layers.isDisjoint(with:item.layers) { adjusted -= 15 }
                if let group, let target = category(other), group != target { adjusted -= 15 }
            }
            if domain == "accessory" && MatcherEngine.accessoryGroup(style) != MatcherEngine.accessoryGroup(item.styleType) {
                adjusted -= 60
            }
            // 跨外衣子类时，「外套」两字和同类证据只取一次。
            if relatedCoat && !sameKind && relation == .none { adjusted += familyBonus }
            if sameKind {
                // 近称应排在只有同色、同层的候选之前。保留原同名和相似度优势。
                adjusted += familyBonus
                if relation == .none && !["pants","shoes","bag"].contains(kind ?? "") { adjusted += synonymBonus }
            }
            if !colors.isEmpty, !hex.isEmpty, ColorEngine.rgb(hex) != nil,
               ColorEngine.rgb(item.colorHex) != nil {
                let distance = ColorEngine.ciede2000(hex,item.colorHex)
                adjusted += Int(max(-8, min(colorBonus, colorBonus - distance / 2)))
            }
            result.append(Entry(item: item, score: adjusted, nameSimilarity: similarity(style, item.styleType),
                                exactOuterwear: preset && outerwear && relation == .exact))
        }
        return result.sorted { a, b in
            if a.exactOuterwear != b.exactOuterwear { return a.exactOuterwear }
            if a.score != b.score { return a.score > b.score }
            if a.nameSimilarity != b.nameSimilarity { return a.nameSimilarity > b.nameSimilarity }
            return a.item.createdAt > b.item.createdAt
        }
    }

    // 同分时用相邻字对的 Dice 系数，完全相同的款名优先。
    private static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = lhs.lowercased().filter { !$0.isWhitespace }
        let b = rhs.lowercased().filter { !$0.isWhitespace }
        if a == b { return 1 }
        let left = PhotoDeleteMatcher.bigrams(a)
        let right = PhotoDeleteMatcher.bigrams(b)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        return 2 * Double(left.intersection(right).count) / Double(left.count + right.count)
    }

    /// 只给候选排序提供色系。多色花纹可匹配任一组成色，不生成虚构色值。
    static func colorGroups(_ name: String, hex: String = "") -> Set<String> {
        let stripped = name.replacingOccurrences(of: #"(条纹|格纹|格子|拼色|印花)$"#, with: "", options: .regularExpression)
        let parts = stripped == name || ColorEngine.presetName(stripped) != nil ? [stripped] : stripped.map(String.init)
        var groups = Set<String>()
        for part in parts {
            let base = String(part.drop(while: { "浅淡深亮暗".contains($0) }))
            if let preset = ColorEngine.presetName(part) ?? ColorEngine.presetName(base) {
                groups.insert(ColorEngine.groups[preset] ?? preset)
            } else if ["粉", "粉色", "粉红", "粉红色"].contains(base) {
                groups.insert("粉色系")
            }
        }
        if groups.isEmpty, !name.isEmpty, let color = try? ColorEngine.color(name: name, hex: hex) {
            groups.insert(ColorEngine.group(color))
        }
        return groups
    }
}

/// 款式名与识别件的相近关系（拍合照删多件匹配用；只影响加分，不决定能否入围）。
enum PhotoDeleteStyleRelation: String, Equatable, Sendable {
    case exact
    case close
    case none

    var rank: Int {
        switch self {
        case .exact: return 2
        case .close: return 1
        case .none: return 0
        }
    }
}

/// 一个识别件在衣橱里的候选。
struct PhotoDeleteCandidate: Equatable, Sendable {
    let itemId: String
    let score: Int
    /// 是否最高分；得分并列时所有并列最高分候选都为 true。
    let isTop: Bool
    /// 是否与识别件同色系（同色系优先加分；异色候选为低置信，永不默认勾选）。
    let colorMatched: Bool
    let styleRelation: PhotoDeleteStyleRelation
    let fitMatched: Bool
}

/// 一个识别件的匹配结果。
struct PhotoDeleteMatch: Equatable, Sendable {
    /// 识别件在 `recognizeMulti` 结果里的下标。
    let pieceIndex: Int
    /// 全部入围候选（层兼容；同色系优先高分，异色为低置信候选）：分数降序；同分按衣橱单品 id 升序（确定性排序）。
    let candidates: [PhotoDeleteCandidate]

    /// 最高分候选（唯一命中 1 个；并列最高分全部列出）。
    var topCandidates: [PhotoDeleteCandidate] { candidates.filter(\.isTop) }
    var topScore: Int? { candidates.first?.score }
    /// 最高分是否并列。
    var isTied: Bool { topCandidates.count > 1 }
    var hasCandidates: Bool { !candidates.isEmpty }
    /// 最高分候选全部是异色（低置信：不得默认勾选/不得被全选选中，只能用户明确点选）。
    var isLowConfidence: Bool {
        hasCandidates && topCandidates.allSatisfy { !$0.colorMatched }
    }
    /// 唯一最高分且同色才默认勾选；并列最高分、异色低置信或无候选为 nil。
    var requiresManualSelection = false
    var defaultItemId: String? {
        guard !requiresManualSelection else { return nil }
        guard topCandidates.count == 1, let first = topCandidates.first, first.colorMatched else { return nil }
        return first.itemId
    }

    static func empty(pieceIndex: Int) -> PhotoDeleteMatch {
        PhotoDeleteMatch(pieceIndex: pieceIndex, candidates: [])
    }
}

/// 拍合照删多件的匹配规则（纯函数，可单测）。规格 B3：
/// 1. **层兼容为必须**：与 `SimilarityEngine.layersMatch` 同口径（层有交集；只有配饰层时按配饰部位细分）；
/// 2. **同色系优先**：同色系候选加 `colorScore`（最高权重），任何同色候选都排在异色候选之前；
/// 3. 异色候选只作为低置信候选保留（仍可手动点选），**不得默认勾选、不得被全选选中**；
/// 4. 同色基础上依次加分：款式名相同/相近（exact/close）+ 版型相同；
/// 5. 得分并列（含最高分）即「并列候选」：全部列为候选，必须明确点选；同分按衣橱单品 id 升序稳定排序。
enum PhotoDeleteMatcher {
    /// 同色系加分（最高权重：同色系基础分 > 异色候选的最高分 closeStyleScore + fitScore）。
    static let colorScore = 60
    /// 款式名完全相同加分。
    static let exactStyleScore = 30
    /// 款式名相近加分（互相包含或共享 2 字片段）。
    static let closeStyleScore = 20
    /// 版型相同加分。
    static let fitScore = 10

    /// 批量匹配 `recognizeMulti` 的结果；输出顺序与识别件顺序一一对应（含无候选的识别件）。
    static func match(pieces: [RecognizedPiece], items: [WardrobeItem]) -> [PhotoDeleteMatch] {
        pieces.enumerated().map { index, piece in
            match(piece: piece, items: items, pieceIndex: index)
        }
    }

    /// 单个识别件匹配：层兼容为必须；同色系加高分、异色低分；按分数降序稳定排序。
    static func match(piece: RecognizedPiece, items: [WardrobeItem], pieceIndex: Int = 0) -> PhotoDeleteMatch {
        let layers = EngineLayers.normalize(piece.layers)
        guard !layers.isEmpty, !piece.colorName.isEmpty else { return .empty(pieceIndex: pieceIndex) }
        let pieceSubject = SimilaritySubject(id: "piece-\(pieceIndex)",
                                             styleType: normalizedStyle(piece.styleType),
                                             fit: normalizedFit(piece.fit),
                                             layers: layers,
                                             color: normalizedColor(name: piece.colorName, hex: piece.colorHex))
        var scored = [PhotoDeleteCandidate]()
        for item in items {
            let subject = SimilaritySubject(item: item)
            guard SimilarityEngine.layersMatch(pieceSubject, subject) else { continue }
            let colorMatched = pieceSubject.colorGroup == subject.colorGroup
            let relation = styleRelation(piece.styleType, item.styleType)
            let fitMatched = false
            var score = 0
            if colorMatched { score += colorScore }
            switch relation {
            case .exact: score += exactStyleScore
            case .close: score += closeStyleScore
            case .none: break
            }

            scored.append(PhotoDeleteCandidate(itemId: item.id,
                                               score: score,
                                               isTop: false,
                                               colorMatched: colorMatched,
                                               styleRelation: relation,
                                               fitMatched: fitMatched))
        }
        guard let top = scored.map(\.score).max() else {
            return .empty(pieceIndex: pieceIndex)
        }
        // 稳定排序：分数降序 → 同色优先 → 款式关系（exact > close > none）→ 版型相同 → 衣橱单品 id 升序。
        // 同分不依赖衣橱抓取顺序或 Array.sort 的稳定性，并列候选（如黑大衣 A/B）始终按 id 输出。
        let ordered = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.colorMatched != rhs.colorMatched { return lhs.colorMatched }
            if lhs.styleRelation.rank != rhs.styleRelation.rank {
                return lhs.styleRelation.rank > rhs.styleRelation.rank
            }
            return lhs.itemId < rhs.itemId
        }
        let candidates = ordered.map { value -> PhotoDeleteCandidate in
            PhotoDeleteCandidate(itemId: value.itemId,
                                 score: value.score,
                                 isTop: value.score == top,
                                 colorMatched: value.colorMatched,
                                 styleRelation: value.styleRelation,
                                 fitMatched: value.fitMatched)
        }
        return PhotoDeleteMatch(pieceIndex: pieceIndex, candidates: candidates,
                                requiresManualSelection: normalizedStyle(piece.styleType).isEmpty)
    }

    // MARK: - 规则细节（纯函数，供单测）

    /// 款式名关系：完全相同 → exact；互相包含或共享任一 2 字片段 → close；否则 none。
    static func styleRelation(_ recognized: String, _ item: String) -> PhotoDeleteStyleRelation {
        let a = normalizedStyle(recognized)
        let b = normalizedStyle(item)
        guard !a.isEmpty, !b.isEmpty else { return .none }
        if a == b { return .exact }
        if a.contains(b) || b.contains(a) { return .close }
        if sharesBigram(a, b) { return .close }
        return .none
    }

    private static func normalizedStyle(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedFit(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fitMatches(_ recognized: String, _ item: String) -> Bool {
        let a = normalizedFit(recognized)
        let b = normalizedFit(item)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b
    }

    private static func sharesBigram(_ a: String, _ b: String) -> Bool {
        let left = bigrams(a)
        guard !left.isEmpty else { return false }
        return !left.isDisjoint(with: bigrams(b))
    }

    fileprivate static func bigrams(_ text: String) -> Set<String> {
        let characters = Array(text)
        guard characters.count >= 2 else { return [] }
        var result = Set<String>()
        result.reserveCapacity(characters.count - 1)
        for index in 0..<(characters.count - 1) {
            result.insert(String(characters[index...index + 1]))
        }
        return result
    }

    /// 识别件颜色按 `ColorEngine.color(name:hex:)` 归一；非法输入回退最近预设色，保证匹配不崩。
    private static func normalizedColor(name: String, hex: String) -> ColorValue {
        if let value = try? ColorEngine.color(name: name, hex: hex) {
            return value
        }
        let valid = hex.range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil
        let safeHex = valid ? hex : "#808080"
        let near = ColorEngine.nearest(hex: safeHex)
        return ColorValue(colorName: name, colorHex: safeHex, mappedPresetColor: near.d <= 22 ? near.name : nil)
    }
}
