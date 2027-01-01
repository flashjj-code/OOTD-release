import Foundation

/// 仅为手选清单排序。保留全部候选，不产生默认选中项。
enum PhotoCandidateRanking {
    struct Entry {
        let item: WardrobeItem
        let score: Int
        let nameSimilarity: Double
        let tier: Int?
        let colorCloseness: Double?

        init(item: WardrobeItem, score: Int, nameSimilarity: Double,
             tier: Int? = nil, colorCloseness: Double? = nil) {
            self.item = item
            self.score = score
            self.nameSimilarity = nameSimilarity
            self.tier = tier
            self.colorCloseness = colorCloseness
        }
    }

    private static let upper: Set<String> = ["outer", "mid", "inner"]

    // 其他服务沿用的旧分类。只用于手选排序，不改变原衣橱数据或旧自动匹配。
    private static func family(_ style: String) -> String? {
        let name = localizedStyle(style, preset: false)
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
        return nil
    }

    private static func category(_ family:String?) -> String? {
        switch family {
        case "boots","shoes": return "shoes"
        case "backpack","carry","bag": return "bag"
        case "skirt","pants": return "bottom"
        case "dress","jumpsuit": return family
        case "shirt","sweater","tee","jacket": return "top"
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

    // MARK: - 默认智谱：先按品类分档，档内比款名、颜色和层

    private static let aliases = [("马球衫","POLO衫"),("T恤衫","T恤"),("体恤","T恤"),("衬衣","衬衫"),
                                  ("茄克","夹克"),("皮革夹克","皮夹克"),("皮衣","皮夹克")]

    private static func canonical(_ style: String) -> String {
        let name = localizedStyle(style, cleanMixed: true).uppercased().filter { !$0.isWhitespace }
            .replacingOccurrences(of:"[（(][^()（）]*[）)]$",with:"",options:.regularExpression)
        return aliases.reduce(name) { $0.replacingOccurrences(of:$1.0,with:$1.1) }
    }

    private static func core(_ name: String) -> String {
        let plain = name.replacingOccurrences(of:"圆领|短袖|基础款?|经典|日常|简约|宽松|修身",with:"",options:.regularExpression)
        return plain.isEmpty ? name : plain
    }

    /// 顺序即优先级：先整件，再按末尾品类归类。`name` 须先归一。
    private static func kind(_ name: String) -> String? {
        func ends(_ terms: String) -> Bool { terms.split(separator:" ").contains { name.hasSuffix(String($0)) } }
        func has(_ terms: String) -> Bool { terms.split(separator:" ").contains { name.contains(String($0)) } }
        if ends("泳衣 睡衣 睡袍 内衣 文胸") { return "underwear" }
        if ends("长袍 旗袍") || (RecognizedLook.onePiece(name) && ends("裙 裙子 DRESS")) { return "dress" }
        if RecognizedLook.onePiece(name) || (has("背带 连体 连身") && ends("裤 裤子 衣 服 工装")) { return "jumpsuit" }
        if ends("裙 裙子") { return "skirt" }
        if ends("裤 裤子") { return "pants" }
        if ends("靴 靴子") { return "boots" }
        if ends("鞋 鞋子 凉拖 人字拖 一脚蹬 玛丽珍") { return "shoes" }
        if ends("背包 双肩包 书包 背囊") { return "backpack" }
        if ends("手提包 托特包 托特 手袋 手提袋 购物袋 帆布袋 草编包 编织包 帆布包") { return "carry" }
        if ends("包 包袋") { return "bag" }
        if ends("马甲 背心 坎肩 吊带 吊带衫") || (has("无袖") && ends("衫 上衣 毛衣 T恤")) { return "vest" }
        if ends("POLO衫 POLO") { return "polo" }
        if ends("衬衫 罩衫 雪纺衫 衬衫式外套 衬衫外套") { return "shirt" }
        if has("开衫") || (has("开襟") && ends("衫 毛衣")) || ends("针织外套") { return "cardigan" }
        if ends("卫衣 连帽衫 运动衫") { return "hoodie" }
        if ends("毛衣 针织衫 套头衫 毛衫 羊绒衫 线衫 高领衫 针织上衣 针织短袖 短袖针织 针织") { return "sweater" }
        if has("西装 西服") { return "blazer" }
        if ends("夹克 棉服 棉衣 棉袄 羽绒服") || (has("皮 机车 牛仔 绗缝 棉 羽绒 工装") && ends("外套")) { return "jacket" }
        if ends("外套 外衣 风衣 雨衣 冲锋衣 大衣 防晒衣 皮草 披风 斗篷") { return "coat" }
        if ends("T恤 圆领T 短袖 长袖 短袖上衣 长袖上衣 打底衫 短袖圆领 长袖圆领") { return "tee" }
        return nil
    }

    private static func accessory(_ name: String) -> String {
        if ["发箍","发带","发夹"].contains(where:name.hasSuffix) { return "hair" }
        return WardrobeCount.pairKind(name) ?? MatcherEngine.accessoryGroup(name)
    }

    private static func area(_ kind: String?, layers: [String]) -> String? {
        switch kind {
        case "boots","shoes": return "shoes"
        case "backpack","carry","bag": return "bag"
        case "skirt","pants": return "bottom"
        case "dress","jumpsuit": return "onePiece"
        case nil:
            let values = Set(layers.map { upper.contains($0) ? "top" : $0 })
            return values.count == 1 ? values.first : nil
        default: return "top"
        }
    }

    // 同一件常被叫成相邻品类，排在同品类之后、其他品类之前。
    private static let nearby: [Set<String>] = [
        ["jacket","coat","blazer"], ["cardigan","sweater"], ["cardigan","vest"], ["cardigan","coat"], ["cardigan","jacket"],
        ["cardigan","blazer"], ["hoodie","coat"], ["hoodie","jacket"], ["hoodie","sweater"], ["shirt","jacket"], ["shirt","polo"],
        ["tee","polo"], ["tee","sweater"], ["tee","vest"], ["vest","jacket"], ["dress","skirt"], ["jumpsuit","pants"],
        ["boots","shoes"], ["backpack","carry","bag"]
    ]

    /// 颜色接近程度，0 到 1。名称对不上时比参考色值，浅蓝与青这类邻近色仍能得分。
    private struct Shade {
        let name: String, preset: String?, groups: Set<String>, hexes: [String]
        init(_ name: String, _ hex: String) {
            self.name = name
            preset = ColorEngine.presetName(name)
            groups = colorGroups(name, hex:hex)
            // 自定义色名的色值可能是补出来的，有参考色时以色名为准。
            hexes = visionReferenceHex(name).map { [$0] } ?? (ColorEngine.rgb(hex) == nil ? [] : [hex])
        }
        func closeness(_ other: Shade) -> Double {
            if !name.isEmpty, name == other.name { return 1 }
            let distance = hexes.flatMap { a in other.hexes.map { ColorEngine.ciede2000(a,$0) } }.min()
            let near = distance.map { max(0, 1 - $0 / 45) } ?? 0
            if !groups.isDisjoint(with:other.groups) { return max(0.8, near) }
            let mixed = ColorEngine.alternatives.contains { pair in
                pair.contains(preset ?? "") && pair.contains(other.preset ?? "")
            }
            return mixed ? max(0.6, near) : near
        }
    }

    private static func presetRank(_ piece: RecognizedPiece, items: [WardrobeItem], rawColor: String) -> [Entry] {
        let name = canonical(piece.styleType), kind = kind(name)
        // 展示只留一种颜色，比较时仍用原始色名里的每一种。
        let mixed = ColorEngine.single(name: rawColor).name != rawColor
        let shade = Shade(mixed || piece.colorName.isEmpty ? rawColor : piece.colorName, piece.colorHex)
        let layers = EngineLayers.normalize(piece.layers)
        guard !name.isEmpty || !shade.groups.isEmpty,
              !layers.isEmpty || kind == "dress" || kind == "jumpsuit" else { return [] }
        func domain(_ area: String?) -> String? {
            area.map { ["top","bottom","onePiece"].contains($0) ? "clothing" : $0 }
        }
        func sectionOf(_ area: String?, _ layers: [String]) -> String? {
            let all = Set(layers.map { upper.contains($0) || $0 == "bottom" ? "clothing" : $0 })
            return domain(area) ?? (all.count == 1 ? all.first : nil)
        }
        let area = area(kind,layers:layers)
        guard let section = sectionOf(area,layers) else { return [] }
        let plain = core(name)
        // 衣橱里同名同色很多，每种写法只解析一次。
        var styles = [String:(name:String, core:String, kind:String?)]()
        var shades = [String:Shade]()
        let ranked = items.compactMap { item -> (entry:Entry,tier:Int)? in
            let parsed = styles[item.styleType] ?? {
                let name = canonical(item.styleType)
                return (name, core(name), Self.kind(name))
            }()
            styles[item.styleType] = parsed
            let other = parsed.name, otherKind = parsed.kind
            let otherArea = Self.area(otherKind,layers:item.layers)
            guard sectionOf(otherArea,item.layers) == section else { return nil }
            let exact = !name.isEmpty && name == other
            // 领型、袖长、「经典」等修饰词常被漏写，去掉后相同也算相近。
            let similar = max(similarity(name,other), 0.9 * similarity(plain,parsed.core))
            let tint = shades[item.colorName + item.colorHex] ?? Shade(item.colorName,item.colorHex)
            shades[item.colorName + item.colorHex] = tint
            let color = shade.closeness(tint)
            let tier: Int
            if section == "accessory" {
                tier = exact || accessory(name) == accessory(other) ? 1 : 4
            } else if exact && (color >= 0.8 || outerwear.contains(kind ?? "")) {
                tier = 0
            } else if exact || (kind != nil && kind == otherKind) {
                tier = 1
            } else if let kind, let otherKind, nearby.contains(where:{ $0.contains(kind) && $0.contains(otherKind) }) {
                tier = 2
            } else {
                tier = area != nil && area == otherArea ? 3 : 4
            }
            let score = (exact ? nameWeight : similar * nameWeight * 0.7) + color * colorWeight
                + (Set(layers).isDisjoint(with:item.layers) ? 0 : layerWeight)
            return (Entry(item:item,score:Int((score * 10).rounded()),nameSimilarity:similar, tier:tier, colorCloseness:color),tier)
        }
        return ranked.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.entry.score != b.entry.score { return a.entry.score > b.entry.score }
            if a.entry.nameSimilarity != b.entry.nameSimilarity { return a.entry.nameSimilarity > b.entry.nameSimilarity }
            return a.entry.item.createdAt > b.entry.item.createdAt
        }.map(\.entry)
    }

    private static let outerwear: Set<String> = ["jacket","coat","blazer"]
    private static let nameWeight = 30.0
    private static let colorWeight = 50.0
    private static let layerWeight = 5.0

    static func rank(_ piece: RecognizedPiece, items: [WardrobeItem], rawColor: String = "", preset: Bool = true) -> [Entry] {
        if preset { return presetRank(piece, items: items, rawColor: rawColor) }
        let original = Set(EngineLayers.normalize(piece.layers))
        let layers = original.isDisjoint(with: upper) ? original : original.union(upper)
        let style = piece.styleType.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = family(style)
        let group = category(kind)
        let onePiece = group == "dress" || group == "jumpsuit"
        guard !layers.isEmpty || onePiece, let domain = domain(kind, piece.layers) else { return [] }
        let name = piece.colorName.isEmpty ? rawColor : piece.colorName
        let hex = piece.colorHex
        let colors = colorGroups(name, hex: hex)
        guard !style.isEmpty || !colors.isEmpty else { return [] }
        var result = [Entry]()
        for item in items {
            let other = family(item.styleType)
            let sameKind = kind != nil && kind == other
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
            result.append(Entry(item: item, score: adjusted, nameSimilarity: similarity(style, item.styleType)))
        }
        return result.sorted { a, b in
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
