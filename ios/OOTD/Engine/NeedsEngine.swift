import Foundation

/// 与 `server/src/services/matcher.ts` 的 `scan()` 对齐的「添置缺失」引擎。
/// 分桶顺序全部靠显式数组维护，严禁遍历 Swift `Dictionary`。
enum NeedsEngine {
    private struct Bucket {
        var layer: String
        var accessoryGroup: String
        var colorGroup: String
        var styleType: String
        var colorName: String
        var colorHex: String
        var lookIds: [String]
        var lookSet: Set<String>
    }

    private static func key(layer: String, part: String, group: String) -> String {
        layer + "\u{1F}" + part + "\u{1F}" + group
    }

    static func scan(slots: [EngineSlot], items: [EngineItem]) -> [NeedRow] {
        var lookOrder = [String]()
        var grouped = [String: [EngineSlot]]()
        for slot in slots {
            if grouped[slot.lookId] == nil {
                lookOrder.append(slot.lookId)
                grouped[slot.lookId] = []
            }
            grouped[slot.lookId]?.append(slot)
        }

        var bucketOrder = [String]()
        var buckets = [String: Bucket]()
        for lookId in lookOrder {
            let rows = MatcherEngine.match(slots: grouped[lookId] ?? [], items: items)
            for row in rows where row.status == MatchStatus.miss {
                let slot = row.slot
                let part = slot.layer == "accessory" ? MatcherEngine.accessoryGroup(slot.styleType) : ""
                let group = ColorEngine.group(slot.color)
                let bucketKey = key(layer: slot.layer, part: part, group: group)
                if buckets[bucketKey] == nil {
                    bucketOrder.append(bucketKey)
                    buckets[bucketKey] = Bucket(layer: slot.layer,
                                                accessoryGroup: part,
                                                colorGroup: group,
                                                styleType: slot.styleType,
                                                colorName: slot.colorName,
                                                colorHex: slot.colorHex,
                                                lookIds: [],
                                                lookSet: [])
                }
                if buckets[bucketKey]?.lookSet.insert(lookId).inserted == true {
                    buckets[bucketKey]?.lookIds.append(lookId)
                }
            }
        }

        // lookCount 降序，并列按首次出现顺序（对应 JS Map 插入序 + 稳定排序）。
        return bucketOrder.enumerated()
            .compactMap { index, bucketKey -> (index: Int, row: NeedRow)? in
                guard let bucket = buckets[bucketKey] else { return nil }
                let row = NeedRow(layer: bucket.layer,
                                  accessoryGroup: bucket.accessoryGroup,
                                  colorGroup: bucket.colorGroup,
                                  styleType: bucket.styleType,
                                  colorName: bucket.colorName,
                                  colorHex: bucket.colorHex,
                                  lookIds: bucket.lookIds,
                                  lookCount: bucket.lookIds.count)
                return (index, row)
            }
            .sorted { lhs, rhs in
                if lhs.row.lookCount != rhs.row.lookCount { return lhs.row.lookCount > rhs.row.lookCount }
                return lhs.index < rhs.index
            }
            .map(\.row)
    }
}
