import Foundation

let seasons = ["summer", "spring_autumn", "winter"]

struct SimItem {
    let id: String
    let styleType: String
    let fit: String
    let layers: [String]
    let color: ColorValue
    var engine: EngineItem {
        EngineItem(id: id, styleType: styleType, fit: fit, layers: layers,
                   colorName: color.colorName, colorHex: color.colorHex,
                   mappedPresetColor: color.mappedPresetColor, createdAtMs: 0)
    }
}

struct SimSlot {
    let id: String
    let lookId: String
    let layer: String
    let styleType: String
    let fit: String
    let color: ColorValue
    let override: SlotOverride
    var engine: EngineSlot {
        EngineSlot(id: id, lookId: lookId, layer: layer, styleType: styleType, fit: fit,
                   colorName: color.colorName, colorHex: color.colorHex,
                   mappedPresetColor: color.mappedPresetColor, override: override)
    }
}

struct SimLook {
    let id: String
    let season: String
    let slots: [SimSlot]
    var cover: LookCover { LookCover(id: id, thumbImagePath: "", previewImagePath: "") }
}

func matched(_ look: SimLook, items: [EngineItem], theme: String? = nil) -> (rows: [MatchRow], hit: Int, miss: Int, themeCount: Int) {
    let rows = MatcherEngine.match(slots: look.slots.map(\.engine), items: items)
    let hit = rows.filter { $0.status == MatchStatus.hit }.count
    let miss = rows.filter { $0.status == MatchStatus.miss }.count
    let themeCount = rows.compactMap(\.item).filter { ColorEngine.group($0.color) == theme }.count
    return (rows, hit, miss, themeCount)
}

@main
struct EngineSim {
    static func main() {
        let black = try! ColorEngine.color(name: "黑色", hex: "#26262a")
        // insertion order: A, B, then 14 palette colors except 黑色
        var insertOrder: [(String, String, String, [String], ColorValue)] = [
            ("A", "大衣", "宽松", ["outer"], black),
            ("B", "大衣", "宽松", ["outer"], black)
        ]
        for entry in ColorEngine.orderedPalette where entry.name != "黑色" {
            let c = try! ColorEngine.color(name: entry.name, hex: entry.hex)
            insertOrder.append((entry.name, "大衣", "宽松", ["inner"], c))
        }
        // wardrobeItems(): createdAt desc → reverse insertion
        let items = insertOrder.reversed().map { SimItem(id: $0.0, styleType: $0.1, fit: $0.2, layers: $0.3, color: $0.4).engine }
        var looks = [SimLook]()
        for season in seasons {
            let sets: [[(String, SlotOverride)]] = [
                [("outer", .manual("A")), ("outer", .auto)],
                [("outer", .auto)],
                [("outer", .auto), ("bag", .auto)],
                [("bag", .auto)]
            ]
            for (i, set) in sets.enumerated() {
                let slots = set.enumerated().map { idx, entry in
                    SimSlot(id: "\(season)-\(i)-s\(idx)", lookId: "\(season)-\(i)", layer: entry.0,
                            styleType: "大衣", fit: "宽松", color: black, override: entry.1)
                }
                looks.append(SimLook(id: "\(season)-\(i)", season: season, slots: slots))
            }
        }
        func reached(_ season: String) -> [SimLook] { looks.filter { $0.season == season } }
        func rankMinimal(_ season: String) -> [SimLook] {
            reached(season).map { look -> (SimLook, Int, Int, Int) in
                let m = matched(look, items: items)
                return (look, m.hit, m.miss, m.themeCount)
            }.filter { $0.2 < $0.0.slots.count }
                .sorted { a, b in
                    if a.2 != b.2 { return a.2 < b.2 }
                    if a.1 != b.1 { return a.1 > b.1 }
                    return a.0.id < b.0.id
                }.map(\.0)
        }
        let ranked = rankMinimal("winter")
        print("A minimal winter order:", ranked.map(\.id))
        let rec = Array(ranked.prefix(3))
        print("A default outfits:", rec.map(\.id))
        let first = rec[0]
        let m0 = matched(first, items: items, theme: "黑色")
        print("A first hit/miss/themeCount:", m0.hit, m0.miss, m0.themeCount)
        print("A first slots items:", m0.rows.map { $0.item?.id ?? "nil" })
        // theme black order
        let themed = reached("winter").map { ($0, matched($0, items: items, theme: "黑色")) }
            .filter { $0.1.miss < $0.0.slots.count && $0.1.themeCount > 0 }
            .sorted { a, b in
                if a.1.themeCount != b.1.themeCount { return a.1.themeCount > b.1.themeCount }
                if a.1.miss != b.1.miss { return a.1.miss < b.1.miss }
                if a.1.hit != b.1.hit { return a.1.hit > b.1.hit }
                return a.0.id < b.0.id
            }.map(\.0.id)
        print("A theme black order:", themed)
        // similar A
        let subjects = items.map { item -> SimilaritySubject in
            SimilaritySubject(id: item.id, styleType: item.styleType, fit: item.fit, layers: item.layers,
                              colorName: item.colorName, colorHex: item.colorHex, mappedPresetColor: item.mappedPresetColor)
        }
        let a = subjects.first { $0.id == "A" }!
        print("D similar A:", SimilarityEngine.similar(to: a, in: subjects).map(\.id))
        // F planning
        func plan(season: String, nights: Int, tendency: TripTendency = .minimal, theme: String? = nil, selected: Set<String>? = nil) -> PackingResult {
            let sl = reached(season)
            return PackingEngine.plan(season: season, nights: nights, covers: sl.map(\.cover),
                                      slots: sl.flatMap { $0.slots.map(\.engine) }, items: items,
                                      tendency: tendency, themeColor: theme, selectedLookIds: selected)
        }
        let auto = plan(season: "winter", nights: 3)
        print("F auto winter nights=3 lookCount:", auto.summary.lookCount, "itemCount:", auto.summary.itemCount, "looks:", auto.looks.map(\.id))
        let complete = reached("winter").filter { matched($0, items: items).miss == 0 }.map(\.id)
        print("F complete winter:", complete)
        let selected = plan(season: "winter", nights: 3, selected: Set(complete))
        print("F selected complete lookCount:", selected.summary.lookCount, "ids:", selected.looks.map(\.id))
        let zero = reached("winter").first { matched($0, items: items).hit == 0 }!.id
        let skip = plan(season: "winter", nights: 3, selected: Set(complete + [zero]))
        print("F selected with zero:", skip.summary.lookCount, "skipped:", skip.skippedLookIds, "looks:", skip.looks.map(\.id))
        let blackTheme = plan(season: "winter", nights: 3, tendency: .theme, theme: "黑色", selected: Set(complete + [zero]))
        print("F theme black selected: lookCount=", blackTheme.summary.lookCount, "themeEmpty=", blackTheme.themeEmpty, "items=", blackTheme.items.map(\.item.id))
        let otherGroup = "酒红色"
        let emptyTheme = plan(season: "winter", nights: 3, tendency: .theme, theme: otherGroup, selected: Set(complete + [zero]))
        print("F theme 酒红 selected: lookCount=", emptyTheme.summary.lookCount, "themeEmpty=", emptyTheme.themeEmpty, "items=", emptyTheme.items.map(\.item.id))
        // custom look theme check
        let neon = try! ColorEngine.color(name: "霓虹粉", hex: "#ff00ff")
        print("custom group:", ColorEngine.group(neon))
        let customItem = SimItem(id: "custom-1", styleType: "连衣裙", fit: "常规", layers: ["inner"], color: neon).engine
        let allItemsCustom = items + [customItem]
        let customSlot = SimSlot(id: "custom-slot", lookId: "winter-custom", layer: "inner", styleType: "连衣裙", fit: "常规", color: neon, override: .auto)
        let customLook = SimLook(id: "winter-custom", season: "winter", slots: [customSlot])
        let cm = matched(customLook, items: allItemsCustom, theme: "custom:霓虹粉")
        print("custom look hit/miss/themeCount:", cm.hit, cm.miss, cm.themeCount)
        // blue group count in base wardrobe
        let blue = items.filter { ColorEngine.group($0.color) == "蓝色系" }.map(\.id)
        print("blue group items:", blue)
        // onlyComplete counts base (no custom)
        var completeAll = 0
        for season in seasons {
            completeAll += reached(season).filter { matched($0, items: items).miss == 0 }.count
        }
        print("onlyComplete base (no custom):", completeAll)
        // winter available count
        print("winter available:", reached("winter").filter { matched($0, items: items).miss < $0.slots.count }.map(\.id))
        // total outfit available incl custom
        let withCustomLook = reached("winter").map { look in (look, matched(look, items: allItemsCustom)) } + [("winter-custom", customLook, cm)]
        let availableCount = reached("winter").filter { matched($0, items: allItemsCustom).miss < $0.slots.count }.count + (cm.miss < 1 ? 1 : 0)
        print("winter available incl custom:", availableCount)
        _ = withCustomLook
    }
}
