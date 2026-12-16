import Foundation

/// 与 `server/src/services/matcher.ts` 逐行对齐的搭配匹配引擎。
/// 所有排序都显式携带原始索引兜底，严禁依赖 Swift `Array.sort` 的稳定性。
enum MatcherEngine {
    /// 款式是自由文本，按关键词归部位，靠前者优先（「皮带手表」算手表）。
    private static let parts: [(group: String, words: [String])] = [
        ("watch", ["手表", "腕表"]),
        ("waist", ["腰带", "皮带"]),
        ("eyewear", ["眼镜", "墨镜", "太阳镜"]),
        ("head", ["帽"]),
        ("hand", ["手套"]),
        ("neck", ["围巾", "丝巾", "披肩"]),
        ("earring", ["耳环", "耳钉"]),
        ("necklace", ["项链", "吊坠"]),
        ("bracelet", ["手链", "手镯"]),
        ("ring", ["戒指"]),
        ("brooch", ["胸针"]),
    ]

    static func accessoryGroup(_ styleType: String) -> String {
        for entry in parts where entry.words.contains(where: { styleType.contains($0) }) {
            return entry.group
        }
        return "custom:" + styleType
    }

    static func compatible(slot: EngineSlot, item: EngineItem) -> Bool {
        guard item.layers.contains(slot.layer) else { return false }
        guard slot.layer == "accessory" else { return true }
        return accessoryGroup(slot.styleType) == accessoryGroup(item.styleType)
    }

    private static func score(_ slot: EngineSlot, _ item: EngineItem) -> Int {
        let alt = ColorEngine.status(slot.color, item.color) == MatchStatus.alt ? 1000 : 0
        let styleDiff = item.styleType == slot.styleType ? 0 : 200
        let fitDiff = item.fit == slot.fit ? 0 : 30
        return alt + styleDiff + fitDiff
    }

    private struct Pool {
        var index: Int
        var slot: EngineSlot
        var candidates: [EngineItem]
    }

    /// 两轮贪心 + 稳定排序：先消化手动指定，再按候选池从短到长依次占用。
    static func match(slots: [EngineSlot], items: [EngineItem]) -> [MatchRow] {
        var used = Set<String>()
        var chosen = [String: EngineItem]()

        func take(_ slot: EngineSlot, _ item: EngineItem?) {
            guard let item, !used.contains(item.id) else { return }
            used.insert(item.id)
            chosen[slot.id] = item
        }

        // 第 1 轮：手动指定优先。
        for slot in slots {
            guard case let .manual(targetId) = slot.override else { continue }
            take(slot, items.first { $0.id == targetId && compatible(slot: slot, item: $0) })
        }

        // 第 2 轮：非 missing 且未选中的槽位，按候选池长度升序贪心占用。
        var pools = [Pool]()
        for (index, slot) in slots.enumerated() {
            guard slot.override != .missing, chosen[slot.id] == nil else { continue }
            let candidates = items.enumerated()
                .filter { entry in
                    !used.contains(entry.element.id)
                        && compatible(slot: slot, item: entry.element)
                        && ColorEngine.status(slot.color, entry.element.color) != MatchStatus.miss
                }
                .sorted { lhs, rhs in
                    let left = score(slot, lhs.element)
                    let right = score(slot, rhs.element)
                    if left != right { return left < right }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)
            pools.append(Pool(index: index, slot: slot, candidates: candidates))
        }
        pools.sort { lhs, rhs in
            if lhs.candidates.count != rhs.candidates.count {
                return lhs.candidates.count < rhs.candidates.count
            }
            return lhs.index < rhs.index
        }
        for pool in pools {
            take(pool.slot, pool.candidates.first { !used.contains($0.id) })
        }

        let rows = slots.map { slot -> MatchRow in
            let item = chosen[slot.id]
            let status: String
            if let item {
                status = slot.override.isManual ? MatchStatus.hit : ColorEngine.status(slot.color, item.color)
            } else {
                status = MatchStatus.miss
            }
            let isEquivalent = item.map { slot.styleType != $0.styleType } ?? false
            let fitDifference: String? = item.flatMap { slot.fit != $0.fit ? slot.fit + " → " + $0.fit : nil }
            return MatchRow(slot: slot,
                            item: item,
                            status: status,
                            isEquivalent: isEquivalent,
                            fitDifference: fitDifference,
                            candidates: [])
        }

        // 候选池：与 app.ts `/api/looks/:id` 一致，按单品原数组顺序；occupied = 被别的槽位占用。
        return rows.map { row -> MatchRow in
            var copy = row
            copy.candidates = items
                .filter { compatible(slot: row.slot, item: $0) }
                .map { candidate in
                    MatchCandidate(id: candidate.id,
                                   occupied: rows.contains { other in
                                       other.slot.id != row.slot.id && other.item?.id == candidate.id
                                   })
                }
            return copy
        }
    }
}
