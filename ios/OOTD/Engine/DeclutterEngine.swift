import Foundation

/// 与 `server/src/services/declutter.ts` 对齐的断舍离引擎。
enum DeclutterEngine {
    static let minLooksRequired = 5
    static let protectionWindowMs: Int64 = 14 * 86_400_000

    /// 与 JS 一样：资格判定从不消费单品，可重复计入。
    static func eligibility(slot: EngineSlot, item: EngineItem) -> String {
        switch slot.override {
        case .auto:
            return MatcherEngine.compatible(slot: slot, item: item)
                ? ColorEngine.status(slot.color, item.color)
                : MatchStatus.miss
        case .missing:
            return MatchStatus.miss
        case let .manual(id):
            return id == item.id ? "manual" : MatchStatus.miss
        }
    }

    // 灵感 ID、槽位 ID 和版型均不参与 eligibility。重复槽位只需判定一次。
    private struct Rule: Hashable {
        let layer, style, name, hex: String
        let preset: String?
        let override: SlotOverride
    }

    static func evaluate(totalLooks: Int,
                         slots: [EngineSlot],
                         items: [EngineItem],
                         nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> DeclutterOutcome {
        let coldStart = totalLooks < minLooksRequired
        var stale: [(offset: Int, item: EngineItem)] = []
        if !coldStart {
            var seen = Set<Rule>()
            let rules = slots.filter { slot in
                slot.override != .missing && seen.insert(Rule(
                    layer: slot.layer, style: slot.layer == "accessory" ? slot.styleType : "",
                    name: slot.colorName, hex: slot.colorHex, preset: slot.mappedPresetColor,
                    override: slot.override)).inserted
            }
            for (offset, item) in items.enumerated() where nowMs - item.createdAtMs >= protectionWindowMs {
                let used = rules.contains { eligibility(slot: $0, item: item) != MatchStatus.miss }
                if !used { stale.append((offset, item)) }
            }
            stale.sort { lhs, rhs in
                if lhs.item.createdAtMs != rhs.item.createdAtMs { return lhs.item.createdAtMs < rhs.item.createdAtMs }
                return lhs.offset < rhs.offset
            }
        }
        return DeclutterOutcome(coldStart: coldStart,
                                totalLooks: totalLooks,
                                minLooksRequired: minLooksRequired,
                                items: stale.map(\.item))
    }
}
