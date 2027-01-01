import Foundation

/// 与 `server/src/services/packing.ts` 对齐的出游打包引擎。
///
/// V2.3 B5/B6 扩参：
/// - `selectedLookIds` 非 nil 时，候选池只取所选灵感；零匹配的所选灵感记入 `skippedLookIds`。
/// - `tendency` 三倾向：极简（现有算法原样）/ 多面 / 主题色；倾向只在（过滤后的）候选池内生效。
enum PackingEngine {
    static let groups = ["outer", "top", "bottom", "accessories"]

    static func category(_ layers: [String]) -> String {
        if layers.contains("outer") { return "outer" }
        if layers.contains("mid") || layers.contains("inner") { return "top" }
        return layers.contains("bottom") ? "bottom" : "accessories"
    }

    private static func coverage(_ counts: StatusCounts) -> Double {
        let total = counts.hit + counts.alt + counts.miss
        guard total > 0 else { return 0 }
        return Double(counts.hit + counts.alt) / Double(total)
    }

    /// 出游打包。
    ///
    /// - Parameters:
    ///   - tendency: 倾向，缺省 `.minimal`（= 2.2.1 现有算法原样，黄金向量不变）。
    ///   - themeColor: `ColorEngine.group` 原值（含 `custom:名称`）；仅 `.theme` 时生效并回显。
    ///   - selectedLookIds: 自选灵感 id 集合；nil = 程序推荐。不存在的 id 忽略（界面负责剔除）。
    ///     非 nil 时零匹配（一件已有单品都匹配不到）的所选灵感不进 `available`，按 `covers` 顺序记入 `skippedLookIds`。
    ///
    /// 目标套数：极简/多面 = `min(available.count, nights+1)`；主题色 = `min(候选数, nights+1)`，候选不足不补齐。
    static func plan(season: String,
                     nights: Int,
                     covers: [LookCover],
                     slots: [EngineSlot],
                     items: [EngineItem],
                     tendency: TripTendency = .minimal,
                     themeColor: String? = nil,
                     selectedLookIds: Set<String>? = nil,
                     themeColors: [String] = [],
                     selection: TripSelection = TripSelection(),
                     ordered: [String]? = nil) -> PackingResult {
        let colors = themeColors.isEmpty ? themeColor.map { [$0] } ?? [] : themeColors
        let (available, skipped) = candidates(covers: covers, slots: slots, items: items, selectedLookIds: selectedLookIds)
        let byID = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var looks = (ordered ?? selection.pinned).compactMap { byID[$0] }
        if ordered == nil {
            looks = Array(looks.prefix(max(0, nights + 1)))
            let pool = available.filter { !selection.removed.contains($0.id) && !selection.pinned.contains($0.id) }
            for seen in [false, true] where looks.count < nights + 1 {
                let options = pool.filter { selection.shown.contains($0.id) == seen }
                let target = min(options.count, nights + 1 - looks.count)
                let packed = Set(looks.flatMap(\.itemIds))
                switch tendency {
                case .minimal:
                    looks += minimalSelection(available: options, target: target, packed: packed)
                case .versatile:
                    looks += TripTendencyScoring.versatileSelection(available: options, target: target, packed: packed)
                case .theme:
                    looks += TripTendencyScoring.themeRanked(available: options, themeColors: colors).prefix(target)
                }
            }
        }
        let missing = ordered?.filter { byID[$0] == nil } ?? skipped
        return assemble(season: season, nights: nights, items: items, looks: looks, tendency: tendency,
                        colors: colors, themeEmpty: tendency == .theme && looks.isEmpty && ordered == nil,
                        skippedLookIds: missing)
    }

    static func candidates(covers: [LookCover], slots: [EngineSlot], items: [EngineItem],
                           selectedLookIds: Set<String>? = nil) -> ([PackingCandidate], [String]) {
        var grouped = [String: [EngineSlot]]()
        for slot in slots { grouped[slot.lookId, default: []].append(slot) }

        // B5：非 nil 时候选池只取所选灵感，按 `covers` 顺序保留（不存在的 id 不在 covers 里，自然忽略）。
        let considered: [LookCover]
        if let selectedLookIds {
            considered = covers.filter { selectedLookIds.contains($0.id) }
        } else {
            considered = covers
        }

        var skippedLookIds = [String]()
        var available = [PackingCandidate]()
        for cover in considered {
            let rows = MatcherEngine.match(slots: grouped[cover.id] ?? [], items: items)
            var counts = StatusCounts()
            var itemIds = [String]()
            var seen = Set<String>()
            for row in rows {
                switch row.status {
                case MatchStatus.hit: counts.hit += 1
                case MatchStatus.alt: counts.alt += 1
                default: counts.miss += 1
                }
                if let item = row.item, seen.insert(item.id).inserted {
                    itemIds.append(item.id)
                }
            }
            guard !itemIds.isEmpty else {
                // B5：自选时零匹配的所选灵感可见地跳过；程序推荐保持旧行为静默剔除（黄金向量不变）。
                if selectedLookIds != nil { skippedLookIds.append(cover.id) }
                continue
            }
            available.append(PackingCandidate(id: cover.id,
                                              thumbImagePath: cover.thumbImagePath,
                                              previewImagePath: cover.previewImagePath,
                                              counts: counts,
                                              itemIds: itemIds,
                                              themeGroups: TripTendencyScoring.themeGroups(rows)))
        }

        return (available, skippedLookIds)
    }

    static func themeHint(covers: [LookCover], slots: [EngineSlot], items: [EngineItem],
                          colors: [String], target: Int, localize: ((String, Int) -> String)? = nil) -> String {
        let (pool, _) = candidates(covers: covers, slots: slots, items: items)
        let count = pool.filter { look in
            look.themeGroups.contains(where: colors.contains)
        }.count
        guard count < target else { return "" }
        if let localize {
            return colors.count < 3 && pool.count > count ? localize("还差 %@ 套，可加选颜色", target - count) : localize("本季只够 %@ 套", count)
        }
        return colors.count < 3 && pool.count > count
            ? "还差 \(target - count) 套，可加选颜色" : "本季只够 \(count) 套"
    }

    private static func assemble(season: String, nights: Int, items: [EngineItem], looks: [PackingCandidate],
                                 tendency: TripTendency, colors: [String], themeEmpty: Bool,
                                 skippedLookIds: [String]) -> PackingResult {
        var packed = [String: [String]]()
        for look in looks {
            for id in look.itemIds { packed[id, default: []].append(look.id) }
        }

        let list = items.enumerated()
            .filter { packed[$0.element.id] != nil }
            .map { offset, item -> (offset: Int, row: PackingItemRow) in
                let lookIds = packed[item.id] ?? []
                return (offset, PackingItemRow(item: item,
                                               group: category(item.layers),
                                               lookCount: lookIds.count,
                                               lookIds: lookIds))
            }
            .sorted { lhs, rhs in
                if precedes(lhs.row, rhs.row) { return true }
                if precedes(rhs.row, lhs.row) { return false }
                return lhs.offset < rhs.offset
            }
            .map(\.row)

        return PackingResult(season: season,
                             nights: nights,
                             summary: PackingSummary(itemCount: list.count, lookCount: looks.count),
                             items: list,
                             looks: looks.map {
                                 PackingLookRow(id: $0.id,
                                                thumbImagePath: $0.thumbImagePath,
                                                previewImagePath: $0.previewImagePath,
                                                counts: $0.counts,
                                                itemIds: $0.itemIds)
                             },
                             tendency: tendency,
                             themeColors: tendency == .theme ? colors : [],
                             themeEmpty: themeEmpty,
                             skippedLookIds: skippedLookIds)
    }

    private static func precedes(_ lhs: PackingItemRow, _ rhs: PackingItemRow) -> Bool {
        let left = groups.firstIndex(of: lhs.group) ?? groups.count
        let right = groups.firstIndex(of: rhs.group) ?? groups.count
        if left != right { return left < right }
        if lhs.lookCount != rhs.lookCount { return lhs.lookCount > rhs.lookCount }
        return lhs.item.id < rhs.item.id
    }

    /// 把同一件衣物的多条记录并成一件，用到它的灵感一并归过来。
    /// 共有一层、颜色能互相匹配且 `samePhoto` 成立才算同一件。
    static func merging(_ plan: PackingResult, samePhoto: (EngineItem, EngineItem) -> Bool) -> PackingResult {
        var kept = [EngineItem](), alias = [String: String]()
        for item in plan.items.map(\.item) {
            let twin = kept.first {
                !Set($0.layers).isDisjoint(with: item.layers) &&
                    ColorEngine.status($0.color, item.color) != MatchStatus.miss && samePhoto($0, item)
            }
            if let twin { alias[item.id] = twin.id } else { kept.append(item) }
        }
        guard !alias.isEmpty else { return plan }
        var result = plan
        for index in result.looks.indices {
            var seen = Set<String>()
            result.looks[index].itemIds = result.looks[index].itemIds.map { alias[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        result.items = kept.map { item in
            let lookIds = result.looks.filter { $0.itemIds.contains(item.id) }.map(\.id)
            return PackingItemRow(item: item, group: category(item.layers), lookCount: lookIds.count, lookIds: lookIds)
        }.sorted(by: precedes)
        result.summary.itemCount = result.items.count
        return result
    }

    /// 极简：2.2.1 现有算法原样搬入——先用无缺失灵感，再按缺失数补足 target；贪心选套
    /// （首套最大化复用、之后最小化「新增件数」= `itemIds.count − reuse`）。
    /// 排序与兜底必须与旧实现逐行一致（黄金向量对拍）。
    private static func minimalSelection(available: [PackingCandidate], target: Int, packed initial: Set<String>) -> [PackingCandidate] {
        var pool = available.filter { $0.counts.miss == 0 }
        if pool.count < target {
            let incomplete = available.enumerated()
                .filter { $0.element.counts.miss > 0 }
                .sorted { lhs, rhs in
                    if lhs.element.counts.miss != rhs.element.counts.miss {
                        return lhs.element.counts.miss < rhs.element.counts.miss
                    }
                    let left = coverage(lhs.element.counts)
                    let right = coverage(rhs.element.counts)
                    if left != right { return left > right }
                    if lhs.element.id != rhs.element.id { return lhs.element.id < rhs.element.id }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)
            pool.append(contentsOf: incomplete.prefix(max(0, target - pool.count)))
        }

        var frequency = [String: Int]()
        for look in pool {
            for id in look.itemIds { frequency[id, default: 0] += 1 }
        }

        var packed = [String: [String]]()
        for id in initial { packed[id] = [] }
        var looks = [PackingCandidate]()
        while looks.count < target {
            let first = packed.isEmpty
            let scored = pool.enumerated().map { offset, look -> (offset: Int, look: PackingCandidate, cost: Int, tie: Int) in
                let reuse = look.itemIds.filter { packed[$0] != nil }.count
                let shared = first ? look.itemIds.reduce(0) { $0 + (frequency[$1] ?? 0) - 1 } : 0
                let cost = first ? -shared : look.itemIds.count - reuse
                let tie = first ? look.counts.hit : reuse
                return (offset, look, cost, tie)
            }
            guard let winner = scored.sorted(by: { lhs, rhs in
                if lhs.cost != rhs.cost { return lhs.cost < rhs.cost }
                if lhs.look.counts.miss != rhs.look.counts.miss {
                    return lhs.look.counts.miss < rhs.look.counts.miss
                }
                if lhs.tie != rhs.tie { return lhs.tie > rhs.tie }
                if lhs.look.id != rhs.look.id { return lhs.look.id < rhs.look.id }
                return lhs.offset < rhs.offset
            }).first else { break }
            pool.remove(at: winner.offset)
            looks.append(winner.look)
            for id in winner.look.itemIds {
                packed[id, default: []].append(winner.look.id)
            }
        }
        return looks
    }
}
