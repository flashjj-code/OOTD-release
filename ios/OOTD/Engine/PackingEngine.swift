import Foundation

/// 与 `server/src/services/packing.ts` 对齐的出游打包引擎。
enum PackingEngine {
    static let groups = ["outer", "top", "bottom", "accessories"]

    static func category(_ layers: [String]) -> String {
        if layers.contains("outer") { return "outer" }
        if layers.contains("mid") || layers.contains("inner") { return "top" }
        return layers.contains("bottom") ? "bottom" : "accessories"
    }

    private struct AvailableLook {
        var id: String
        var thumbImagePath: String
        var previewImagePath: String
        var counts: StatusCounts
        var itemIds: [String]
    }

    private static func coverage(_ counts: StatusCounts) -> Double {
        let total = counts.hit + counts.alt + counts.miss
        guard total > 0 else { return 0 }
        return Double(counts.hit + counts.alt) / Double(total)
    }

    static func plan(season: String,
                     nights: Int,
                     covers: [LookCover],
                     slots: [EngineSlot],
                     items: [EngineItem]) -> PackingResult {
        var grouped = [String: [EngineSlot]]()
        for slot in slots { grouped[slot.lookId, default: []].append(slot) }

        let available = covers.compactMap { cover -> AvailableLook? in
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
            guard !itemIds.isEmpty else { return nil }
            return AvailableLook(id: cover.id,
                                 thumbImagePath: cover.thumbImagePath,
                                 previewImagePath: cover.previewImagePath,
                                 counts: counts,
                                 itemIds: itemIds)
        }

        let target = min(available.count, nights + 1)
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
        var looks = [AvailableLook]()
        while looks.count < target {
            let first = looks.isEmpty
            let scored = pool.enumerated().map { offset, look -> (offset: Int, look: AvailableLook, cost: Int, tie: Int) in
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
                let left = groups.firstIndex(of: lhs.row.group) ?? groups.count
                let right = groups.firstIndex(of: rhs.row.group) ?? groups.count
                if left != right { return left < right }
                if lhs.row.lookCount != rhs.row.lookCount { return lhs.row.lookCount > rhs.row.lookCount }
                if lhs.row.item.id != rhs.row.item.id { return lhs.row.item.id < rhs.row.item.id }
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
                             })
    }
}
