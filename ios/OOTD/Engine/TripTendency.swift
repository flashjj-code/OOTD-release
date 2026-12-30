import Foundation

/// 出游推荐倾向（V2.3 B6）。`rawValue` 同时是对外接口 `tendency` 的取值。
enum TripTendency: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case minimal
    case versatile
    case theme

    /// 界面按钮/统计行文案（`极简` / `多面` / `主题色`）。
    var title: String {
        switch self {
        case .minimal: return "极简"
        case .versatile: return "多面"
        case .theme: return "主题色"
        }
    }
}

/// 出游打包的候选灵感：至少匹配到 1 件已有单品（旧 `available` 口径）。
/// `itemIds` = 该灵感槽位匹配到的已有单品（hit / alt / 手动指定）去重后的 id，按槽位顺序。
struct PackingCandidate: Equatable, Sendable {
    var id: String
    var thumbImagePath: String
    var previewImagePath: String
    var counts: StatusCounts
    var itemIds: [String]
    var themeGroups: [String]
}

/// 主题色色系圆点行的一项。
struct ThemeColorOption: Equatable, Identifiable, Sendable {
    /// `ColorEngine.group` 原值（含 `custom:名称` 前缀）；界面传参、接口一律用原值。
    let group: String
    /// 圆点填充色：预设色系取 `orderedPalette` 中该色系首个预设色的 hex；自定义色取衣橱单品 hex。
    let colorHex: String

    var id: String { group }

    /// 界面展示名：自定义色去掉 `custom:` 前缀；预设色系原样。
    var displayName: String { ThemeColorOption.displayName(for: group) }

    static func displayName(for group: String) -> String {
        let prefix = "custom:"
        guard group.hasPrefix(prefix) else { return group }
        return String(group.dropFirst(prefix.count))
    }
}

/// 出游倾向的打分与排序（纯函数，可单测）。
///
/// 口径（规格书 B6 / 6.3）：
/// - 极简：现有算法原样，见 `PackingEngine`。
/// - 多面：目标套数 = `min(available.count, nights+1)`；首套取 `hit` 最高，
///   之后每套取「新增单品数」最多（`itemIds − 已打包`），并列取 `hit` 高、再按 id。
/// - 主题色：候选灵感的该色件数 = 匹配到的外套与下装（hit 或 alt 均计）里属于该色系的数量；
///   滤掉 0 件的，按件数降序、并列 `hit` 高、再按 id；目标套数 = `min(候选数, nights+1)`，不补齐。
enum TripTendencyScoring {
    /// 多面选套：首套 `hit` 最高；之后每套「新增单品数」最多。并列 `hit` 高、再按 id、输入顺序兜底。
    static func versatileSelection(available: [PackingCandidate], target: Int, packed initial: Set<String> = []) -> [PackingCandidate] {
        guard target > 0, !available.isEmpty else { return [] }
        var remaining = available.enumerated().map { (offset: $0.offset, look: $0.element) }
        var packed = initial
        var selected = [PackingCandidate]()
        while selected.count < target, !remaining.isEmpty {
            let first = packed.isEmpty
            let scored = remaining.map { entry -> (offset: Int, look: PackingCandidate, newItems: Int, hit: Int) in
                let newItems = entry.look.itemIds.filter { !packed.contains($0) }.count
                return (entry.offset, entry.look, first ? 0 : newItems, entry.look.counts.hit)
            }
            guard let winner = scored.sorted(by: { lhs, rhs in
                if !first && lhs.newItems != rhs.newItems { return lhs.newItems > rhs.newItems }
                if lhs.look.counts.hit != rhs.look.counts.hit { return lhs.look.counts.hit > rhs.look.counts.hit }
                if lhs.look.id != rhs.look.id { return lhs.look.id < rhs.look.id }
                return lhs.offset < rhs.offset
            }).first else { break }
            remaining.removeAll { $0.offset == winner.offset }
            selected.append(winner.look)
            packed.formUnion(winner.look.itemIds)
        }
        return selected
    }

    private static func themeLayer(_ layer: String) -> Bool {
        layer == "outer" || layer == "bottom"
    }

    private static func themeGroup(_ item: EngineItem) -> String? {
        guard item.layers.contains(where: themeLayer) else { return nil }
        if let preset = item.mappedPresetColor, !preset.isEmpty {
            guard ColorEngine.palette[preset] != nil else { return nil }
        } else {
            guard !item.colorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ColorEngine.rgb(item.colorHex) != nil else { return nil }
        }
        return ColorEngine.group(item.color)
    }

    // 同一单品可有多个层级，穿作中层时不借用它的外套资格。
    static func themeGroups(_ rows: [MatchRow]) -> [String] {
        rows.compactMap { row in
            guard themeLayer(row.slot.layer), let item = row.item else { return nil }
            return themeGroup(item)
        }
    }

    /// 主题色选套：按该色件数降序、并列 hit 高、再按 id、输入顺序兜底；件数为 0 的滤掉。
    static func themeRanked(available: [PackingCandidate],
                            themeColors: [String]) -> [PackingCandidate] {
        guard !themeColors.isEmpty else { return [] }
        let scored = available.enumerated().compactMap { offset, look -> (offset: Int, look: PackingCandidate, count: Int)? in
            let count = look.themeGroups.filter(themeColors.contains).count
            guard count > 0 else { return nil }
            return (offset, look, count)
        }
        var ranked = scored.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.look.counts.hit != rhs.look.counts.hit { return lhs.look.counts.hit > rhs.look.counts.hit }
            if lhs.look.id != rhs.look.id { return lhs.look.id < rhs.look.id }
            return lhs.offset < rhs.offset
        }.map(\.look)
        var first = [PackingCandidate]()
        for color in themeColors {
            if let index = ranked.firstIndex(where: { look in
                look.themeGroups.contains(color)
            }) { first.append(ranked.remove(at: index)) }
        }
        return first + ranked
    }

    /// 主题色色系圆点行：只列衣橱里外套与下装的有效色系。
    ///
    /// 对衣橱现有单品逐件取 `ColorEngine.group`，去重后按 `orderedPalette` 顺序列出
    /// （同色系取 `orderedPalette` 中最先出现的预设色 hex）；自定义色（`custom:名称`）
    /// 排在预设色系之后、按名称升序，hex 取该色系在衣橱里的首个单品。
    static func themeColorOptions(items: [EngineItem]) -> [ThemeColorOption] {
        var present = Set<String>()
        var customHex = [String: String]()
        for item in items {
            guard let group = themeGroup(item) else { continue }
            present.insert(group)
            if group.hasPrefix("custom:") {
                if customHex[group] == nil { customHex[group] = item.colorHex }
            }
        }
        var options = [ThemeColorOption]()
        var emitted = Set<String>()
        for entry in ColorEngine.orderedPalette {
            let group = ColorEngine.groups[entry.name] ?? entry.name
            guard present.contains(group), emitted.insert(group).inserted else { continue }
            options.append(ThemeColorOption(group: group, colorHex: entry.hex))
        }
        let customGroups = present.filter { $0.hasPrefix("custom:") }.sorted()
        for group in customGroups {
            options.append(ThemeColorOption(group: group, colorHex: customHex[group] ?? "#000000"))
        }
        return options
    }
}

/// 一次编辑或换批的完整快照。顺序与成员身份分开保存。
struct TripSelection: Equatable, Sendable {
    var ids = [String]()
    var pinned = [String]()
    var removed = Set<String>()
    var shown = Set<String>()
    var exhausted = false

    mutating func select(_ selection: [String]) {
        let added = selection.filter { !ids.contains($0) }
        removed.formUnion(ids.filter { !selection.contains($0) })
        removed.subtract(selection)
        pinned = pinned.filter(selection.contains) + added
        ids = ids.filter(selection.contains) + added
        shown.formUnion(ids)
        exhausted = false
    }

    mutating func prune(_ valid: Set<String>) {
        ids.removeAll { !valid.contains($0) }
        pinned.removeAll { !valid.contains($0) }
        removed.formIntersection(valid)
        shown.formIntersection(valid)
        exhausted = false
    }
}
