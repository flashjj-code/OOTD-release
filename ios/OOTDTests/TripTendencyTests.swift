import XCTest
@testable import OOTD

/// V2.3 P5 出游：B5 自选灵感 + B6 三倾向（规格书 6.3 `TripTendencyTests`）。
///
/// 数值断言只在下方**固定测试衣橱**上成立（B6 验收 1/3：不写成普遍规律）；
/// 极简另与 `golden.json` 的 packing 黄金向量逐条对拍（B6 验收 2）。
final class TripTendencyTests: XCTestCase {

    // MARK: - 黄金向量 fixture

    private struct GoldenFixture: Decodable {
        var packingCases: [PackingCase]
    }

    private struct PackingCase: Decodable {
        var name: String
        var season: String
        var nights: Int
        var covers: [LookCover]
        var slots: [EngineSlot]
        var items: [EngineItem]
        var expected: PackingResult
    }

    private func loadGolden() throws -> GoldenFixture {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: "golden", withExtension: "json"),
                                "golden.json 未打进 OOTDTests Bundle")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(GoldenFixture.self, from: data)
    }

    // MARK: - 固定测试衣橱（8 套灵感：A–F 有匹配，G/H 零匹配）

    private enum TripFixture {
        static let items: [EngineItem] = [
            tendencyItem("i_black_top", "针织衫", ["inner"], "黑色", "#26262a", "黑色"),
            tendencyItem("i_white_shirt", "衬衫", ["inner"], "白色", "#fbfaf7", "白色"),
            tendencyItem("i_navy_top", "针织衫", ["inner"], "藏青色", "#2a3854", "藏青色"),
            tendencyItem("i_denim_bottom", "牛仔裤", ["bottom"], "牛仔蓝", "#5f82aa", "牛仔蓝"),
            tendencyItem("i_black_bottom", "牛仔裤", ["bottom"], "黑色", "#26262a", "黑色"),
            tendencyItem("i_navy_bottom", "休闲裤", ["bottom"], "藏青色", "#2a3854", "藏青色"),
            tendencyItem("i_brown_coat", "大衣", ["outer"], "深棕色", "#5c4031", "深棕色"),
            tendencyItem("i_camel_bottom", "休闲裤", ["bottom"], "驼色", "#b08256", "驼色"),
            tendencyItem("i_custom_top", "卫衣", ["inner"], "香芋紫", "#e879f9", nil),
            tendencyItem("i_olive_top", "大衣", ["outer"], "军绿色", "#6d7150", "军绿色"),
        ]

        static let covers: [LookCover] = ["lookA", "lookB", "lookC", "lookD", "lookE", "lookF", "lookG", "lookH"].map {
            LookCover(id: $0, thumbImagePath: "Media/thumbs/\($0).jpg", previewImagePath: "Media/previews/\($0).jpg")
        }

        static let slots: [EngineSlot] = [
            // lookA：hit 3 齐全；白（白色系）/ 牛仔蓝（蓝色系）/ 深棕（棕驼系）
            tendencySlot("a1", "lookA", "inner", "衬衫", "白色", "#fbfaf7", "白色"),
            tendencySlot("a2", "lookA", "bottom", "牛仔裤", "牛仔蓝", "#5f82aa", "牛仔蓝"),
            tendencySlot("a3", "lookA", "outer", "大衣", "深棕色", "#5c4031", "深棕色"),
            // lookB：hit 2 齐全；黑色 x2
            tendencySlot("b1", "lookB", "inner", "针织衫", "黑色", "#26262a", "黑色"),
            tendencySlot("b2", "lookB", "bottom", "牛仔裤", "黑色", "#26262a", "黑色"),
            // lookC：hit 3 齐全；藏青 x2 + 棕驼 x1
            tendencySlot("c1", "lookC", "inner", "针织衫", "藏青色", "#2a3854", "藏青色"),
            tendencySlot("c2", "lookC", "bottom", "休闲裤", "藏青色", "#2a3854", "藏青色"),
            tendencySlot("c3", "lookC", "outer", "大衣", "深棕色", "#5c4031", "深棕色"),
            // lookD：hit 1 + alt 1 齐全；藏青 + 棕驼（槽位卡其色 → 单品驼色，alt 也计入主题色件数）
            tendencySlot("d1", "lookD", "inner", "针织衫", "藏青色", "#2a3854", "藏青色"),
            tendencySlot("d2", "lookD", "bottom", "休闲裤", "卡其色", "#ab9569", "卡其色"),
            // lookE：hit 2 + miss 1；自定义香芋紫 + 棕驼
            tendencySlot("e1", "lookE", "inner", "卫衣", "香芋紫", "#e879f9", nil),
            tendencySlot("e2", "lookE", "bottom", "休闲裤", "驼色", "#b08256", "驼色"),
            tendencySlot("e3", "lookE", "shoes", "运动鞋", "黑色", "#26262a", "黑色"),
            // lookF：hit 2 + miss 1；白色系 + 藏青
            tendencySlot("f1", "lookF", "inner", "衬衫", "白色", "#fbfaf7", "白色"),
            tendencySlot("f2", "lookF", "bottom", "休闲裤", "藏青色", "#2a3854", "藏青色"),
            tendencySlot("f3", "lookF", "outer", "大衣", "黑色", "#26262a", "黑色"),
            // lookG：零匹配
            tendencySlot("g1", "lookG", "inner", "针织衫", "军绿色", "#6d7150", "军绿色"),
            tendencySlot("g2", "lookG", "bottom", "半身裙", "酒红色", "#762f39", "酒红色"),
            // lookH：零匹配
            tendencySlot("h1", "lookH", "inner", "卫衣", "军绿色", "#6d7150", "军绿色"),
            tendencySlot("h2", "lookH", "bottom", "半身裙", "酒红色", "#762f39", "酒红色"),
        ]

        static func plan(nights: Int = 3,
                         tendency: TripTendency = .minimal,
                         themeColor: String? = nil,
                         selectedLookIds: Set<String>? = nil) -> PackingResult {
            PackingEngine.plan(season: "summer",
                               nights: nights,
                               covers: covers,
                               slots: slots,
                               items: items,
                               tendency: tendency,
                               themeColor: themeColor,
                               selectedLookIds: selectedLookIds)
        }
    }

    private func assertPlanInvariants(_ plan: PackingResult,
                                      file: StaticString = #filePath,
                                      line: UInt = #line) {
        let coverIds = Set(TripFixture.covers.map(\.id))
        let itemIds = Set(TripFixture.items.map(\.id))
        XCTAssertEqual(plan.summary.itemCount, plan.items.count, "件数汇总与清单一致", file: file, line: line)
        XCTAssertEqual(plan.summary.lookCount, plan.looks.count, "套数汇总与灵感一致", file: file, line: line)
        XCTAssertTrue(plan.looks.allSatisfy { coverIds.contains($0.id) }, "每套灵感来自本季", file: file, line: line)
        XCTAssertTrue(plan.items.allSatisfy { itemIds.contains($0.item.id) }, "每件单品来自衣橱", file: file, line: line)
        XCTAssertTrue(plan.looks.allSatisfy { $0.itemIds.allSatisfy(itemIds.contains) }, file: file, line: line)
        let lookIds = Set(plan.looks.map(\.id))
        for row in plan.items {
            XCTAssertEqual(row.lookCount, row.lookIds.count, file: file, line: line)
            XCTAssertTrue(row.lookIds.allSatisfy(lookIds.contains), file: file, line: line)
            for id in row.lookIds {
                XCTAssertTrue(plan.looks.first { $0.id == id }?.itemIds.contains(row.item.id) == true, file: file, line: line)
            }
        }
        for look in plan.looks {
            for id in look.itemIds {
                XCTAssertTrue(plan.items.first { $0.item.id == id }?.lookIds.contains(look.id) == true, file: file, line: line)
            }
        }
        XCTAssertEqual(Set(plan.items.map(\.item.id)), Set(plan.looks.flatMap(\.itemIds)), "清单=所选灵感用到的去重单品", file: file, line: line)
    }

    // MARK: - 验收 2：极简与 2.2.1 黄金向量逐条一致

    func testMinimalMatchesGoldenPackingVectors() throws {
        let fixture = try loadGolden()
        XCTAssertGreaterThanOrEqual(fixture.packingCases.count, 4)
        for item in fixture.packingCases {
            // 旧调用（不传新参数）必须仍可编译，且结果逐字段等于旧黄金向量。
            let actual = PackingEngine.plan(season: item.season,
                                            nights: item.nights,
                                            covers: item.covers,
                                            slots: item.slots,
                                            items: item.items)
            XCTAssertEqual(actual, item.expected, "极简打包必须与黄金向量一致：\(item.name)")
            XCTAssertEqual(actual.tendency, .minimal, item.name)
            XCTAssertNil(actual.themeColor, item.name)
            XCTAssertFalse(actual.themeEmpty, item.name)
            XCTAssertEqual(actual.skippedLookIds, [], item.name)

            // 显式 .minimal 与缺省值等价。
            let explicit = PackingEngine.plan(season: item.season,
                                              nights: item.nights,
                                              covers: item.covers,
                                              slots: item.slots,
                                              items: item.items,
                                              tendency: .minimal,
                                              themeColor: nil,
                                              selectedLookIds: nil)
            XCTAssertEqual(explicit, actual, "显式 .minimal 应与缺省一致：\(item.name)")

            // 旧黄金向量没有新字段：解码后的期望值走 Codable 缺省。
            XCTAssertEqual(item.expected.tendency, .minimal, item.name)
            XCTAssertNil(item.expected.themeColor, item.name)
            XCTAssertFalse(item.expected.themeEmpty, item.name)
            XCTAssertEqual(item.expected.skippedLookIds, [], item.name)
        }
    }

    func testPackingResultCodableDefaultsAndRoundTrip() throws {
        // 2.2.1 旧格式（无 tendency/themeColor/themeEmpty/skippedLookIds）解码出缺省值。
        let legacy = #"{"season":"summer","nights":2,"summary":{"itemCount":1,"lookCount":1},"items":[],"looks":[]}"#
        let decoded = try JSONDecoder().decode(PackingResult.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.tendency, .minimal)
        XCTAssertNil(decoded.themeColor)
        XCTAssertFalse(decoded.themeEmpty)
        XCTAssertEqual(decoded.skippedLookIds, [])
        XCTAssertEqual(decoded.season, "summer")
        XCTAssertEqual(decoded.nights, 2)
        XCTAssertEqual(decoded.summary, PackingSummary(itemCount: 1, lookCount: 1))

        // 新字段可往返（含自定义色原值 `custom:名称` 与中文色系名）。
        let full = PackingResult(season: "winter",
                                 nights: 3,
                                 summary: PackingSummary(itemCount: 2, lookCount: 1),
                                 items: [],
                                 looks: [],
                                 tendency: .theme,
                                 themeColor: "custom:香芋紫",
                                 themeEmpty: true,
                                 skippedLookIds: ["lookG", "lookH"])
        let encoded = try JSONEncoder().encode(full)
        let roundTrip = try JSONDecoder().decode(PackingResult.self, from: encoded)
        XCTAssertEqual(roundTrip, full)
        XCTAssertEqual(roundTrip.tendency, .theme)
        XCTAssertEqual(roundTrip.themeColor, "custom:香芋紫")
        XCTAssertTrue(roundTrip.themeEmpty)
        XCTAssertEqual(roundTrip.skippedLookIds, ["lookG", "lookH"])
    }

    // MARK: - 验收 1：固定衣橱上三倾向的精确件数 / 套数

    /// 极简 = 现有算法原样：6 套有匹配、3 晚 → target = min(6, 4) = 4；先用无缺失（A–D），贪心首套最大化复用。
    func testFixedWardrobeMinimalExact() {
        let plan = TripFixture.plan(nights: 3)
        assertPlanInvariants(plan)
        XCTAssertEqual(plan.tendency, .minimal)
        XCTAssertNil(plan.themeColor)
        XCTAssertFalse(plan.themeEmpty)
        XCTAssertEqual(plan.skippedLookIds, [])
        // 套数 = target = min(6, 3+1) = 4；去重单品 8 件。
        XCTAssertEqual(plan.summary, PackingSummary(itemCount: 8, lookCount: 4))
        // 贪心顺序：C（共享棕驼大衣，复用最多）→ D（复用藏青针织衫，少带一件）→ A → B。
        XCTAssertEqual(plan.looks.map(\.id), ["lookC", "lookD", "lookA", "lookB"])
        XCTAssertEqual(plan.looks.map(\.counts), [
            StatusCounts(hit: 3, alt: 0, miss: 0),
            StatusCounts(hit: 1, alt: 1, miss: 0),
            StatusCounts(hit: 3, alt: 0, miss: 0),
            StatusCounts(hit: 2, alt: 0, miss: 0),
        ])
        XCTAssertEqual(plan.looks.map(\.itemIds), [
            ["i_navy_top", "i_navy_bottom", "i_brown_coat"],
            ["i_navy_top", "i_camel_bottom"],
            ["i_white_shirt", "i_denim_bottom", "i_brown_coat"],
            ["i_black_top", "i_black_bottom"],
        ])
        XCTAssertEqual(plan.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_black_top", "i_white_shirt",
            "i_black_bottom", "i_camel_bottom", "i_denim_bottom", "i_navy_bottom",
        ])
        XCTAssertEqual(plan.items.map(\.group), [
            "outer", "top", "top", "top", "bottom", "bottom", "bottom", "bottom",
        ])
        XCTAssertEqual(plan.items.map(\.lookCount), [2, 2, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(plan.items[0].lookIds, ["lookC", "lookA"])

        // 1 晚 → target = min(6, 2) = 2：仍是 C、D（C 共享最多；第二步 D 比 A/B 少带新件）。
        let one = TripFixture.plan(nights: 1)
        assertPlanInvariants(one)
        XCTAssertEqual(one.summary, PackingSummary(itemCount: 4, lookCount: 2))
        XCTAssertEqual(one.looks.map(\.id), ["lookC", "lookD"])
        XCTAssertEqual(one.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_camel_bottom", "i_navy_bottom",
        ])
    }

    /// 三倾向同衣橱同晚数：各自精确套数/件数；每套灵感来自本季、每件单品来自衣橱；
    /// 多面的去重单品数 ≥ 极简（B6 验收 1/3）。
    func testFixedWardrobeThreeTendenciesExact() {
        let minimal = TripFixture.plan(nights: 3, tendency: .minimal)
        let versatile = TripFixture.plan(nights: 3, tendency: .versatile)
        let theme = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "藏青色")

        for plan in [minimal, versatile, theme] {
            assertPlanInvariants(plan)
        }

        // 极简：4 套 / 8 件。
        XCTAssertEqual(minimal.summary, PackingSummary(itemCount: 8, lookCount: 4))
        XCTAssertEqual(minimal.looks.map(\.id), ["lookC", "lookD", "lookA", "lookB"])

        // 多面：4 套 / 9 件；首套 hit 最高（A/C 并列 hit 3 → id A 先），之后新增单品最多（C、B、E）。
        XCTAssertEqual(versatile.tendency, .versatile)
        XCTAssertNil(versatile.themeColor)
        XCTAssertEqual(versatile.summary, PackingSummary(itemCount: 9, lookCount: 4))
        XCTAssertEqual(versatile.looks.map(\.id), ["lookA", "lookC", "lookB", "lookE"])
        XCTAssertEqual(versatile.looks.map(\.counts), [
            StatusCounts(hit: 3, alt: 0, miss: 0),
            StatusCounts(hit: 3, alt: 0, miss: 0),
            StatusCounts(hit: 2, alt: 0, miss: 0),
            StatusCounts(hit: 2, alt: 0, miss: 1),
        ])
        XCTAssertEqual(versatile.items.map(\.item.id), [
            "i_brown_coat", "i_black_top", "i_custom_top", "i_navy_top", "i_white_shirt",
            "i_black_bottom", "i_camel_bottom", "i_denim_bottom", "i_navy_bottom",
        ])
        // U8：固定衣橱上多面的去重单品数 ≥ 极简（9 ≥ 8）；多面代价是件数更多。
        XCTAssertGreaterThanOrEqual(versatile.summary.itemCount, minimal.summary.itemCount)
        XCTAssertGreaterThan(versatile.summary.itemCount, minimal.summary.itemCount)

        // 主题色（藏青色）：C、F 的下装命中，D 只有内搭命中，不补齐。
        XCTAssertEqual(theme.tendency, .theme)
        XCTAssertEqual(theme.themeColor, "藏青色")
        XCTAssertFalse(theme.themeEmpty)
        XCTAssertEqual(theme.skippedLookIds, [])
        XCTAssertEqual(theme.summary, PackingSummary(itemCount: 4, lookCount: 2))
        XCTAssertEqual(theme.looks.map(\.id), ["lookC", "lookF"])
        XCTAssertEqual(theme.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_white_shirt", "i_navy_bottom",
        ])

        // 极简/多面的 target 均为 min(available 6, nights+1 4) = 4。
        XCTAssertEqual(minimal.summary.lookCount, min(6, 3 + 1))
        XCTAssertEqual(versatile.summary.lookCount, min(6, 3 + 1))
    }

    /// 多面：首套 hit 最高；之后每套「新增单品数」最多，并列 hit 高、再按 id。
    func testVersatilePicksHighestHitThenMostNewItems() {
        let plan = TripFixture.plan(nights: 3, tendency: .versatile)
        // 首套：A/C 都 hit=3，按 id 取 A。
        XCTAssertEqual(plan.looks.first?.id, "lookA")
        XCTAssertEqual(plan.looks.first?.counts.hit, 3)
        // 第二套：A 已带 {white, denim, brown}；C 新增 2 件（navy_top、navy_bottom）+ hit 3，
        // 压过 B/E（新增 2 件但 hit 2）与 F（新增 1 件）。
        XCTAssertEqual(plan.looks[1].id, "lookC")
        XCTAssertEqual(plan.looks[1].counts.hit, 3)
        // 第三套：B 与 E 都新增 2 件、hit 2，按 id 取 B。
        XCTAssertEqual(plan.looks[2].id, "lookB")
        XCTAssertEqual(plan.looks[2].counts.hit, 2)
        // 第四套：E 新增 2 件（custom、camel），比齐全但只新增 1 件的 D 多 → 多面允许带缺件、件数更多。
        XCTAssertEqual(plan.looks[3].id, "lookE")
        XCTAssertEqual(plan.looks[3].counts, StatusCounts(hit: 2, alt: 0, miss: 1))
        XCTAssertEqual(plan.items.count, 9)

        // 1 晚：target = 2 → A + C（C 并列新增 2 件但 hit 3 最高）。
        let one = TripFixture.plan(nights: 1, tendency: .versatile)
        assertPlanInvariants(one)
        XCTAssertEqual(one.looks.map(\.id), ["lookA", "lookC"])
        XCTAssertEqual(one.summary, PackingSummary(itemCount: 5, lookCount: 2))
    }

    // MARK: - 主题色：排序、并列 hit、alt 计入、不补齐

    func testThemeUsesOnlyMatchedOuterAndBottomLayers() throws {
        let black = "#26262a"
        let others = ["inner", "mid", "shoes", "bag", "accessory"].map {
            tendencyItem($0, $0, [$0], "黑色", black, "黑色")
        }
        let bottom = tendencyItem("pants", "长裤", ["bottom"], "牛仔蓝", "#5f82aa", "牛仔蓝")
        let coat = tendencyItem("coat", "大衣", ["outer"], "黑色", black, "黑色")
        let invalid = tendencyItem("empty", "长裤", ["bottom"], " ", "", nil)
        let custom = tendencyItem("suit", "连体裤", ["bottom"], "香芋紫", "#e879f9", nil)
        func groups(_ items: [EngineItem]) -> [String] {
            TripTendencyScoring.themeColorOptions(items: items).map(\.group)
        }
        XCTAssertEqual(groups(others + [invalid]), [])
        XCTAssertEqual(groups(others + [bottom]), ["蓝色系"])
        XCTAssertEqual(groups([coat]), ["黑色"])
        XCTAssertEqual(groups(others + [coat, bottom]), ["黑色", "蓝色系"])
        XCTAssertEqual(groups([custom]), ["custom:香芋紫"])
        var innerSuit = custom
        innerSuit.layers = ["inner"]
        XCTAssertTrue(groups([innerSuit]).isEmpty)
        var invalidHex = custom
        invalidHex.colorHex = "not-a-color"
        XCTAssertTrue(groups([invalidHex]).isEmpty)
        let legacy = try JSONDecoder().decode(EngineItem.self, from: JSONEncoder().encode(bottom))
        XCTAssertEqual(groups([legacy]), ["蓝色系"])
        let emptyPlan = PackingEngine.plan(season: "summer", nights: 3,
            covers: [LookCover(id: "only-inner", thumbImagePath: "", previewImagePath: "")],
            slots: [tendencySlot("s", "only-inner", "inner", "inner", "黑色", black, "黑色")],
            items: others + [invalid], tendency: .theme, themeColor: "黑色")
        XCTAssertTrue(emptyPlan.themeEmpty)
        XCTAssertTrue(emptyPlan.items.isEmpty)
        XCTAssertTrue(emptyPlan.looks.isEmpty)
        let multi = tendencyItem("multi", "夹克", ["outer", "mid"], "黑色", black, "黑色")
        let items = [multi, bottom, coat]
        let covers = ["summer", "coat", "both"].map { LookCover(id: $0, thumbImagePath: "", previewImagePath: "") }
        let slots = [
            tendencySlot("m", "summer", "mid", "夹克", "黑色", black, "黑色"),
            tendencySlot("b", "summer", "bottom", "长裤", "牛仔蓝", "#5f82aa", "牛仔蓝"),
            tendencySlot("c", "coat", "outer", "大衣", "黑色", black, "黑色"),
            tendencySlot("o", "both", "outer", "大衣", "黑色", black, "黑色"),
            tendencySlot("p", "both", "bottom", "长裤", "牛仔蓝", "#5f82aa", "牛仔蓝"),
        ]
        func plan(_ group: String) -> PackingResult {
            PackingEngine.plan(season: "summer", nights: 3, covers: covers, slots: slots, items: items,
                               tendency: .theme, themeColor: group)
        }
        XCTAssertEqual(plan("黑色").looks.map(\.id), ["both", "coat"])
        XCTAssertEqual(plan("蓝色系").looks.map(\.id), ["both", "summer"])
        XCTAssertEqual(plan("蓝色系").looks.last?.itemIds, ["multi", "pants"])
        XCTAssertEqual(PackingEngine.themeHint(covers: covers, slots: slots, items: items,
                                               colors: ["黑色"], target: 3), "还差 1 套，可加选颜色")
    }

    func testThemeColorRankingAndNoPadding() {
        // 藏青色：C、F 各 1 件，下装命中；候选 2 < target 4，不补齐。
        let navy = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "藏青色")
        XCTAssertEqual(navy.looks.map(\.id), ["lookC", "lookF"])
        XCTAssertEqual(navy.summary, PackingSummary(itemCount: 4, lookCount: 2))
        XCTAssertNotEqual(navy.summary.lookCount, 4, "候选不足 target 时不补齐")
        XCTAssertEqual(navy.looks.map(\.itemIds), [
            ["i_navy_top", "i_navy_bottom", "i_brown_coat"],
            ["i_white_shirt", "i_navy_bottom"],
        ])

        // 藏青色 1 晚 → target = min(2, 2) = 2：只取 C、F。
        let navyOne = TripFixture.plan(nights: 1, tendency: .theme, themeColor: "藏青色")
        assertPlanInvariants(navyOne)
        XCTAssertEqual(navyOne.looks.map(\.id), ["lookC", "lookF"])
        XCTAssertEqual(navyOne.summary, PackingSummary(itemCount: 4, lookCount: 2))
        XCTAssertEqual(navyOne.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_white_shirt", "i_navy_bottom",
        ])

        // 棕驼系：A/C/E/D 各 1 件（D 的驼色下装来自 alt 匹配，hit/alt 均计）；并列按 hit 降序、再 id。
        // A(hit3) → C(hit3, id) → E(hit2) → D(hit1)；候选 4 = target 4，全部入选。
        let camel = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "棕驼系")
        assertPlanInvariants(camel)
        XCTAssertEqual(camel.looks.map(\.id), ["lookA", "lookC", "lookE", "lookD"])
        XCTAssertEqual(camel.looks.map(\.counts.hit), [3, 3, 2, 1])
        XCTAssertEqual(camel.looks.map(\.counts.alt), [0, 0, 0, 1], "lookD 的棕驼件来自 alt 匹配")
        XCTAssertEqual(camel.summary, PackingSummary(itemCount: 7, lookCount: 4))
        XCTAssertEqual(camel.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_custom_top", "i_white_shirt",
            "i_camel_bottom", "i_denim_bottom", "i_navy_bottom",
        ])
        XCTAssertEqual(camel.items.first(where: { $0.item.id == "i_camel_bottom" })?.lookIds, ["lookE", "lookD"])

        // 棕驼系 1 晚 → target = 2：A、C（hit 3 并列，按 id）。
        let camelOne = TripFixture.plan(nights: 1, tendency: .theme, themeColor: "棕驼系")
        XCTAssertEqual(camelOne.looks.map(\.id), ["lookA", "lookC"])
        XCTAssertEqual(camelOne.summary, PackingSummary(itemCount: 5, lookCount: 2))

        // 白色系只在内搭，不能入选。
        let white = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "白色系")
        assertPlanInvariants(white)
        XCTAssertEqual(white.looks, [])
        XCTAssertEqual(white.summary, PackingSummary(itemCount: 0, lookCount: 0))
        XCTAssertEqual(white.items, [])
        XCTAssertTrue(white.themeEmpty)

        // 蓝色系：只有 A 带牛仔蓝（1 件）→ 只出 1 套，不补齐。
        let blue = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "蓝色系")
        XCTAssertEqual(blue.looks.map(\.id), ["lookA"])
        XCTAssertEqual(blue.summary, PackingSummary(itemCount: 3, lookCount: 1))
        XCTAssertFalse(blue.themeEmpty)

        // 黑色：只有 B（下装黑色）→ 1 套 2 件。
        let black = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "黑色")
        XCTAssertEqual(black.looks.map(\.id), ["lookB"])
        XCTAssertEqual(black.summary, PackingSummary(itemCount: 2, lookCount: 1))

        // 自定义色：传原值 `custom:香芋紫`，E 只有内搭命中，排除；不传 `custom:` 前缀的裸名不算命中。
        let custom = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "custom:香芋紫")
        assertPlanInvariants(custom)
        XCTAssertEqual(custom.themeColor, "custom:香芋紫")
        XCTAssertEqual(custom.looks, [])
        XCTAssertEqual(custom.summary, PackingSummary(itemCount: 0, lookCount: 0))
        XCTAssertEqual(custom.items, [])
        XCTAssertTrue(custom.themeEmpty)
        let bareName = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "香芋紫")
        XCTAssertTrue(bareName.themeEmpty, "主题色用 group 原值，裸名 `香芋紫` 不匹配 `custom:香芋紫`")
        XCTAssertEqual(bareName.summary, PackingSummary(itemCount: 0, lookCount: 0))
    }

    // MARK: - 空候选 / themeEmpty

    func testThemeRotationRemovalAndManualOverrides() throws {
        func plan(_ colors: [String], _ state: TripSelection = TripSelection(), ordered: [String]? = nil) -> PackingResult {
            PackingEngine.plan(season: "summer", nights: 1, covers: TripFixture.covers, slots: TripFixture.slots,
                               items: TripFixture.items, tendency: .theme, themeColors: colors, selection: state, ordered: ordered)
        }
        let colors = ["黑色", "藏青色"]
        let first = plan(colors)
        XCTAssertEqual(first.looks.map(\.id), ["lookB", "lookC"])
        XCTAssertEqual(plan(Array(colors.reversed())).looks.map(\.id), ["lookC", "lookB"])
        var state = TripSelection(ids: ["lookB", "lookC"], shown: ["lookB", "lookC"])
        let second = plan(colors, state)
        XCTAssertEqual(second.looks.map(\.id), ["lookF", "lookB"])
        state.shown.formUnion(second.looks.map(\.id))
        XCTAssertTrue(Set(plan(colors, state).looks.map(\.id)).isSubset(of: state.shown))
        let original = state
        state.select(["lookC"])
        XCTAssertEqual(plan(colors, state, ordered: state.ids).summary, PackingSummary(itemCount: 3, lookCount: 1))
        let removed = state
        state.select(["lookC", "lookA"])
        XCTAssertEqual(state.pinned, ["lookA"])
        XCTAssertEqual(plan(colors, state, ordered: state.ids).summary, PackingSummary(itemCount: 5, lookCount: 2))
        XCTAssertEqual(plan(colors, state).looks.map(\.id), ["lookA", "lookC"])
        XCTAssertEqual(plan(colors, removed, ordered: removed.ids).looks.map(\.id), ["lookC"])
        XCTAssertEqual(plan(colors, original, ordered: original.ids), first)
        let stale = TripSelection(pinned: ["lookA", "lookC", "lookB"])
        XCTAssertEqual(plan(colors, stale).looks.map(\.id), ["lookA", "lookC"])
        let empty = plan(colors, state, ordered: [])
        XCTAssertFalse(empty.themeEmpty)
        XCTAssertTrue(empty.items.isEmpty)
        let data = try JSONEncoder().encode(first)
        XCTAssertEqual(try JSONDecoder().decode(PackingResult.self, from: data).themeColors, colors)
        let legacy = #"{"season":"summer","nights":1,"summary":{"itemCount":0,"lookCount":0},"items":[],"looks":[],"themeColor":"黑色"}"#
        XCTAssertEqual(try JSONDecoder().decode(PackingResult.self, from: Data(legacy.utf8)).themeColors, ["黑色"])
    }

    func testHintsOnlyRecommendUsefulColors() {
        func hint(_ colors: [String], _ target: Int) -> String {
            PackingEngine.themeHint(covers: TripFixture.covers, slots: TripFixture.slots, items: TripFixture.items,
                                    colors: colors, target: target)
        }
        XCTAssertEqual(hint(["黑色"], 4), "还差 3 套，可加选颜色")
        XCTAssertEqual(hint(["黑色", "藏青色", "军绿色"], 5), "本季只够 3 套")
        XCTAssertEqual(hint(["棕驼系", "黑色", "藏青色"], 7), "本季只够 6 套")
        XCTAssertEqual(hint(["藏青色"], 2), "")
    }

    func testThemeEmptyWhenNoCandidate() {
        // 衣橱里有军绿色大衣，但本季灵感里没有该色 → 0 套、themeEmpty = true，提示由界面给出。
        let olive = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "军绿色")
        XCTAssertEqual(olive.tendency, .theme)
        XCTAssertEqual(olive.themeColor, "军绿色")
        XCTAssertTrue(olive.themeEmpty)
        XCTAssertEqual(olive.looks, [])
        XCTAssertEqual(olive.items, [])
        XCTAssertEqual(olive.summary, PackingSummary(itemCount: 0, lookCount: 0))
        XCTAssertEqual(olive.skippedLookIds, [])

        // 衣橱和本季灵感都没有的颜色（引擎层同样按无候选处理，不崩）。
        let wine = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "酒红色")
        XCTAssertTrue(wine.themeEmpty)
        XCTAssertEqual(wine.summary, PackingSummary(itemCount: 0, lookCount: 0))

        // 主题色未选色系：无候选 → themeEmpty，且不回退成极简。
        let unset = TripFixture.plan(nights: 3, tendency: .theme, themeColor: nil)
        XCTAssertEqual(unset.tendency, .theme)
        XCTAssertNil(unset.themeColor)
        XCTAssertTrue(unset.themeEmpty)
        XCTAssertEqual(unset.looks, [])
        XCTAssertEqual(unset.items, [])

        // 非主题色倾向：themeColor 不生效、不回显；极简/多面不会置 themeEmpty。
        let minimal = TripFixture.plan(nights: 3, tendency: .minimal, themeColor: "军绿色")
        XCTAssertEqual(minimal, TripFixture.plan(nights: 3, tendency: .minimal))
        XCTAssertNil(minimal.themeColor)
        XCTAssertFalse(minimal.themeEmpty)
        let versatile = TripFixture.plan(nights: 3, tendency: .versatile, themeColor: "藏青色")
        XCTAssertNil(versatile.themeColor)
        XCTAssertFalse(versatile.themeEmpty)
        XCTAssertEqual(versatile.looks.map(\.id), ["lookA", "lookC", "lookB", "lookE"])
    }

    // MARK: - B5：selectedLookIds 零匹配跳过 / 未知 id / 目标套数

    func testSelectedLookIdsSkipsZeroMatchLooks() {
        // 选 A、B、G（G 零匹配）：available = A、B，target = min(2, 4) = 2；G 进 skippedLookIds 且不进清单。
        let mixed = TripFixture.plan(nights: 3, selectedLookIds: ["lookA", "lookB", "lookG"])
        assertPlanInvariants(mixed)
        XCTAssertEqual(mixed.tendency, .minimal)
        XCTAssertEqual(mixed.skippedLookIds, ["lookG"])
        XCTAssertEqual(mixed.looks.map(\.id), ["lookA", "lookB"])
        XCTAssertEqual(mixed.summary, PackingSummary(itemCount: 5, lookCount: 2), "套数用参与计算的 available，不是所选数 3")
        XCTAssertEqual(mixed.items.map(\.item.id), [
            "i_brown_coat", "i_black_top", "i_white_shirt", "i_black_bottom", "i_denim_bottom",
        ])
        // 清单里只有所选两套用到的单品（未被选中的 C/D/E/F 相关单品不出现）。
        XCTAssertFalse(mixed.items.contains { $0.item.id == "i_navy_bottom" })

        // 不存在的 id（已删/改了季度）：忽略、不计入 skippedLookIds（界面负责剔除）。
        let stale = TripFixture.plan(nights: 3, selectedLookIds: ["lookA", "lookC", "lookG", "lookMissing"])
        XCTAssertEqual(stale.skippedLookIds, ["lookG"])
        XCTAssertEqual(stale.looks.map(\.id), ["lookA", "lookC"])
        XCTAssertEqual(stale.summary, PackingSummary(itemCount: 5, lookCount: 2))
        XCTAssertEqual(stale.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_white_shirt", "i_denim_bottom", "i_navy_bottom",
        ])

        // 全部所选灵感都零匹配：0 套，skippedLookIds 按 covers 顺序列出；不是推荐态。
        let allSkipped = TripFixture.plan(nights: 3, selectedLookIds: ["lookH", "lookG"])
        assertPlanInvariants(allSkipped)
        XCTAssertEqual(allSkipped.skippedLookIds, ["lookG", "lookH"])
        XCTAssertEqual(allSkipped.looks, [])
        XCTAssertEqual(allSkipped.items, [])
        XCTAssertEqual(allSkipped.summary, PackingSummary(itemCount: 0, lookCount: 0))
        XCTAssertFalse(allSkipped.themeEmpty)

        // 空集合（引擎层优雅返回空结果；AI 接口层会先以 invalid_parameter 拒绝空 lookIds）。
        let empty = TripFixture.plan(nights: 3, selectedLookIds: [])
        XCTAssertEqual(empty.skippedLookIds, [])
        XCTAssertEqual(empty.looks, [])
        XCTAssertEqual(empty.summary, PackingSummary(itemCount: 0, lookCount: 0))

        // 程序推荐（nil）：零匹配灵感静默剔除、skippedLookIds 保持空（黄金向量不变）。
        let recommended = TripFixture.plan(nights: 3)
        XCTAssertEqual(recommended.skippedLookIds, [])
        XCTAssertEqual(recommended.looks.map(\.id), ["lookC", "lookD", "lookA", "lookB"])
    }

    func testSelectedLookIdsWithTendencies() {
        // B5 × B6：自选池内按倾向选。选 C、D、F、G（G 零匹配）→ available C、D、F；主题色藏青 → C、F 的下装命中。
        let theme = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "藏青色",
                                     selectedLookIds: ["lookC", "lookD", "lookF", "lookG"])
        assertPlanInvariants(theme)
        XCTAssertEqual(theme.skippedLookIds, ["lookG"])
        XCTAssertEqual(theme.looks.map(\.id), ["lookC", "lookF"])
        XCTAssertEqual(theme.summary, PackingSummary(itemCount: 4, lookCount: 2))

        // 外部接口的候选过滤保持兼容。界面明确补入的套装走有序重建，允许不匹配色系。
        let picked = PackingEngine.plan(season: "summer", nights: 3, covers: TripFixture.covers,
                                        slots: TripFixture.slots, items: TripFixture.items, tendency: .theme,
                                        themeColors: ["军绿色"], ordered: ["lookB", "lookA", "lookG"])
        XCTAssertEqual(picked.looks.map(\.id), ["lookB", "lookA"])
        XCTAssertEqual(picked.skippedLookIds, ["lookG"])
        let empty = TripFixture.plan(nights: 3, tendency: .theme, themeColor: "军绿色",
                                     selectedLookIds: ["lookA", "lookB"])
        XCTAssertTrue(empty.themeEmpty)
        XCTAssertEqual(empty.skippedLookIds, [])
        XCTAssertEqual(empty.looks, [])
        XCTAssertEqual(empty.summary, PackingSummary(itemCount: 0, lookCount: 0))

        // 选 B、C、D、E，多面：池内 4 套、target 4；首套 C（hit3 最高）→ B（与 E 并列新增 2、hit 2，id 先）→ E（新增 2）→ D。
        let versatile = TripFixture.plan(nights: 3, tendency: .versatile,
                                         selectedLookIds: ["lookB", "lookC", "lookD", "lookE"])
        assertPlanInvariants(versatile)
        XCTAssertEqual(versatile.skippedLookIds, [])
        XCTAssertEqual(versatile.looks.map(\.id), ["lookC", "lookB", "lookE", "lookD"])
        XCTAssertEqual(versatile.summary, PackingSummary(itemCount: 7, lookCount: 4))
        XCTAssertEqual(versatile.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_black_top", "i_custom_top",
            "i_camel_bottom", "i_black_bottom", "i_navy_bottom",
        ])

        // 选 A、B、C、E，极简：池内先无缺失 A/B/C，再补 E（千万不能用到未被选的 D/F）。
        let minimal = TripFixture.plan(nights: 3, tendency: .minimal,
                                       selectedLookIds: ["lookA", "lookB", "lookC", "lookE"])
        assertPlanInvariants(minimal)
        XCTAssertEqual(minimal.looks.map(\.id), ["lookA", "lookC", "lookB", "lookE"])
        XCTAssertEqual(minimal.summary, PackingSummary(itemCount: 9, lookCount: 4))
        XCTAssertEqual(minimal.items.map(\.item.id), [
            "i_brown_coat", "i_black_top", "i_custom_top", "i_navy_top", "i_white_shirt",
            "i_black_bottom", "i_camel_bottom", "i_denim_bottom", "i_navy_bottom",
        ])

        // 选 A、D，1 晚（M=2）：池内 2 套、target 2；A hit 3 > D hit 1 → A、D。
        let two = TripFixture.plan(nights: 1, tendency: .minimal, selectedLookIds: ["lookA", "lookD"])
        assertPlanInvariants(two)
        XCTAssertEqual(two.looks.map(\.id), ["lookA", "lookD"])
        XCTAssertEqual(two.summary, PackingSummary(itemCount: 5, lookCount: 2))
        XCTAssertEqual(two.items.map(\.item.id), [
            "i_brown_coat", "i_navy_top", "i_white_shirt", "i_camel_bottom", "i_denim_bottom",
        ])
    }

    // MARK: - B6 验收 5：色系行来源（只列衣橱实际有的色系；按 orderedPalette；自定义色显示去前缀）

    func testThemeColorOptionsFromWardrobe() {
        // 外套与下装有黑、棕驼、藏青、蓝、军绿；
        // 未出现的色系（深灰/浅灰/米卡其/酒红等）不得列出。
        let fixed = TripTendencyScoring.themeColorOptions(items: TripFixture.items)
        XCTAssertEqual(fixed.map(\.group), [
            "黑色", "棕驼系", "藏青色", "蓝色系", "军绿色",
        ])
        XCTAssertEqual(fixed.map(\.colorHex), [
            "#26262a", "#b08256", "#2a3854", "#5f82aa", "#6d7150",
        ])
        XCTAssertEqual(fixed.map(\.displayName), [
            "黑色", "棕驼系", "藏青色", "蓝色系", "军绿色",
        ])
        XCTAssertEqual(fixed.last?.id, "军绿色")
        XCTAssertFalse(fixed.contains { $0.group == "酒红色" }, "衣橱里没有酒红衣服就不列")
        XCTAssertFalse(fixed.contains { $0.group == "深灰色" })

        // 色系归并 + 自定义色排在预设色系之后、按名称升序；同名自定义色只列一次、hex 取衣橱首个；
        // 预设色系 hex 取 orderedPalette 中该色系首个预设色（银色 → 浅灰色 用 #bdbcb8；米白色 → 白色系 用 #fbfaf7）。
        let mixed: [EngineItem] = [
            tendencyItem("m1", "大衣", ["outer"], "银色", "#c4c6cc", "银色"),
            tendencyItem("m2", "大衣", ["outer"], "米白色", "#ebe3d3", "米白色"),
            tendencyItem("m3", "连衣裙", ["bottom"], "酒红色", "#762f39", "酒红色"),
            tendencyItem("m4", "大衣", ["outer"], "玫粉色", "#ec4899", nil),
            tendencyItem("m5", "大衣", ["outer"], "玫粉色", "#f43f5e", nil),
            tendencyItem("m6", "大衣", ["outer"], "香芋紫", "#e879f9", nil),
        ]
        let options = TripTendencyScoring.themeColorOptions(items: mixed)
        XCTAssertEqual(options.map(\.group), [
            "浅灰色", "白色系", "酒红色", "custom:玫粉色", "custom:香芋紫",
        ])
        XCTAssertEqual(options.map(\.colorHex), [
            "#bdbcb8", "#fbfaf7", "#762f39", "#ec4899", "#e879f9",
        ])
        XCTAssertEqual(options.map(\.displayName), [
            "浅灰色", "白色系", "酒红色", "玫粉色", "香芋紫",
        ])
        XCTAssertEqual(options.map(\.id), options.map(\.group))
        XCTAssertEqual(options.last?.id, "custom:香芋紫", "传参与标识符用原值")

        // 空衣橱 → 空数组（界面据此把「主题色」置灰）。
        XCTAssertEqual(TripTendencyScoring.themeColorOptions(items: []), [])
    }

    // MARK: - 同一件只带一次

    /// 同一张毛衣照片入库两次、款式叫法不同，两套灵感各匹配到一条。
    private func twinPlan() -> PackingResult {
        PackingEngine.plan(
            season: "summer", nights: 3,
            covers: ["lookA", "lookB"].map { LookCover(id: $0, thumbImagePath: "", previewImagePath: "") },
            slots: [
                tendencySlot("a1", "lookA", "inner", "针织衫", "白色", "#fbfaf7", "白色"),
                tendencySlot("a2", "lookA", "bottom", "牛仔裤", "黑色", "#26262a", "黑色"),
                tendencySlot("b1", "lookB", "inner", "毛衣", "米白色", "#ebe3d3", "米白色"),
                tendencySlot("b2", "lookB", "bottom", "牛仔裤", "黑色", "#26262a", "黑色"),
            ],
            items: [
                tendencyItem("i_knit_1", "针织衫", ["inner"], "白色", "#fbfaf7", "白色"),
                tendencyItem("i_knit_2", "毛衣", ["inner"], "米白色", "#ebe3d3", "米白色"),
                tendencyItem("i_jeans", "牛仔裤", ["bottom"], "黑色", "#26262a", "黑色"),
            ],
            tendency: .minimal, themeColor: nil, selectedLookIds: nil)
    }

    func testSamePhotoIsPackedOnce() {
        let plan = twinPlan()
        XCTAssertEqual(plan.items.count, 3)
        let merged = PackingEngine.merging(plan) { Set([$0.id, $1.id]) == ["i_knit_1", "i_knit_2"] }
        XCTAssertEqual(merged.items.map(\.item.id), ["i_knit_1", "i_jeans"])
        XCTAssertEqual(merged.summary, PackingSummary(itemCount: 2, lookCount: 2))
        XCTAssertEqual(merged.items.map(\.lookCount), [2, 2])
        XCTAssertTrue(merged.looks.allSatisfy { Set($0.itemIds) == ["i_knit_1", "i_jeans"] && $0.itemIds.count == 2 })
        // 照片不同就是两件；照片相同但不同层（一张整身照拆出的两件）也是两件。
        XCTAssertEqual(PackingEngine.merging(plan) { _, _ in false }, plan)
        XCTAssertEqual(PackingEngine.merging(plan) { _, _ in true }.items.map(\.item.id), ["i_knit_1", "i_jeans"])
    }

    func testPackingNeverRepeatsAnItem() {
        for tendency in [TripTendency.minimal, .versatile, .theme] {
            for nights in 1...7 {
                let plan = TripFixture.plan(nights: nights, tendency: tendency, themeColor: tendency == .theme ? "藏青色" : nil)
                let merged = PackingEngine.merging(plan) { $0.styleType == $1.styleType }
                for result in [plan, merged] {
                    XCTAssertEqual(Set(result.items.map(\.item.id)).count, result.items.count)
                    XCTAssertEqual(result.summary.itemCount, result.items.count)
                    XCTAssertEqual(Set(result.looks.flatMap(\.itemIds)), Set(result.items.map(\.item.id)))
                    XCTAssertTrue(result.looks.allSatisfy { Set($0.itemIds).count == $0.itemIds.count })
                }
            }
        }
    }

    func testPhotoPrintOnlyMatchesTheSamePhoto() {
        let pixels = (0..<24 * 24 * 4).map { UInt8($0 % 200) }
        let photo = PhotoPrint(ratio: 0.75, pixels: pixels)
        XCTAssertTrue(photo.matches(PhotoPrint(ratio: 0.75, pixels: pixels.map { $0 + 1 })))
        XCTAssertFalse(photo.matches(PhotoPrint(ratio: 0.75, pixels: pixels.map { $0 + 5 })))
        XCTAssertFalse(photo.matches(PhotoPrint(ratio: 1, pixels: pixels)))
        var patch = pixels
        patch[400] += 40
        XCTAssertFalse(photo.matches(PhotoPrint(ratio: 0.75, pixels: patch)))
    }

    @MainActor
    func testStorePacksARepeatedPhotoOnce() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-trip-twin-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = MediaStore(root: root)
        try media.prepare()
        let store = try LocalStore.inMemory(media: media)
        func photo(_ inset: CGFloat, quality: CGFloat) throws -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320), format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
                UIColor.darkGray.setFill()
                context.fill(CGRect(x: inset, y: 40, width: 100, height: 200))
            }
            return try XCTUnwrap(image.jpegData(compressionQuality: quality))
        }
        func insert(_ id: String, _ style: String, _ layer: String, _ color: String, _ data: Data) throws {
            _ = try store.insertItem(tripItemDraft(id, style, [layer], color))
            try data.write(to: media.url(for: "Media/thumbs/\(id).jpg"))
        }
        try insert("w_knit_1", "针织衫", "inner", "白色", photo(20, quality: 0.9))
        try insert("w_knit_2", "毛衣", "inner", "米白色", photo(20, quality: 0.8))
        _ = try store.insertLook(tripLookDraft("lookA", "summer", [tripSlotDraft("a1", "inner", "针织衫", "白色")]))
        _ = try store.insertLook(tripLookDraft("lookB", "summer", [tripSlotDraft("b1", "inner", "毛衣", "米白色")]))
        let plan = store.packing(season: "summer", nights: 3)
        XCTAssertEqual(plan.items.map(\.item.id), ["w_knit_1"])
        XCTAssertEqual(plan.items.first?.lookCount, 2)
        XCTAssertEqual(plan.summary, PackingSummary(itemCount: 1, lookCount: 2))

        // 换成另一张照片后是两件不同的衣服。
        try photo(100, quality: 0.8).write(to: media.url(for: "Media/thumbs/w_knit_2.jpg"))
        XCTAssertEqual(store.packing(season: "summer", nights: 3).items.count, 2)
    }

    // MARK: - LocalStore.packing / Catalog.planTrip 扩参与映射（内存库集成）

    @MainActor
    func testLocalStorePackingAndCatalogPlanTripForwardParameters() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-trip-tests-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = MediaStore(root: root)
        try media.prepare()
        let store = try LocalStore.inMemory(media: media)

        // 衣橱 5 件：藏青针织衫、牛仔蓝牛仔裤、黑色休闲裤、自定义香芋紫卫衣、军绿色大衣（没有本季灵感用到它）。
        for draft in [
            tripItemDraft("w_navy_top", "针织衫", ["inner"], "藏青色"),
            tripItemDraft("w_denim_bottom", "牛仔裤", ["bottom"], "牛仔蓝"),
            tripItemDraft("w_black_bottom", "休闲裤", ["bottom"], "黑色"),
            tripItemDraft("w_custom_top", "卫衣", ["inner"], "香芋紫", "#e879f9"),
            tripItemDraft("w_olive_outer", "大衣", ["outer"], "军绿色"),
        ] {
            _ = try store.insertItem(draft)
        }
        // 自定义色落库后 mappedPresetColor 为 nil → group 是 custom:香芋紫。
        XCTAssertNil(try XCTUnwrap(store.item(id: "w_custom_top")).mappedPresetColor)

        // 本季（summer）4 套：L1 齐全 hit2、L2 齐全 hit2、L3 hit1+alt1+miss1、L4 零匹配；winter 另有 L5。
        _ = try store.insertLook(tripLookDraft("lookL1", "summer", [
            tripSlotDraft("l1s1", "inner", "针织衫", "藏青色"),
            tripSlotDraft("l1s2", "bottom", "牛仔裤", "牛仔蓝"),
        ]))
        _ = try store.insertLook(tripLookDraft("lookL2", "summer", [
            tripSlotDraft("l2s1", "inner", "卫衣", "香芋紫", "#e879f9"),
            tripSlotDraft("l2s2", "bottom", "休闲裤", "黑色"),
        ]))
        _ = try store.insertLook(tripLookDraft("lookL3", "summer", [
            tripSlotDraft("l3s1", "inner", "针织衫", "藏青色"),
            tripSlotDraft("l3s2", "bottom", "休闲裤", "藏青色"),
            tripSlotDraft("l3s3", "shoes", "运动鞋", "黑色"),
        ]))
        _ = try store.insertLook(tripLookDraft("lookL4", "summer", [
            tripSlotDraft("l4s1", "inner", "衬衫", "酒红色"),
            tripSlotDraft("l4s2", "bottom", "半身裙", "军绿色"),
        ]))
        _ = try store.insertLook(tripLookDraft("lookL5", "winter", [
            tripSlotDraft("l5s1", "inner", "针织衫", "藏青色"),
        ]))

        // 旧调用（不传新参数）仍可编译，等价于显式默认值；本季只取 summer 灵感。
        let minimal = store.packing(season: "summer", nights: 3)
        XCTAssertEqual(minimal, store.packing(season: "summer", nights: 3, tendency: .minimal))
        XCTAssertEqual(minimal.tendency, .minimal)
        XCTAssertNil(minimal.themeColor)
        XCTAssertFalse(minimal.themeEmpty)
        XCTAssertEqual(minimal.skippedLookIds, [])
        XCTAssertEqual(minimal.summary, PackingSummary(itemCount: 4, lookCount: 3))
        XCTAssertEqual(minimal.looks.map(\.id), ["lookL1", "lookL3", "lookL2"])
        XCTAssertEqual(minimal.items.map(\.item.id), [
            "w_navy_top", "w_custom_top", "w_denim_bottom", "w_black_bottom",
        ])
        XCTAssertFalse(minimal.looks.contains { $0.id == "lookL5" }, "winter 灵感不能进 summer 打包")
        XCTAssertEqual(store.lookCounts(season: "summer")["lookL3"], Look.Counts(hit: 1, alt: 1, miss: 1))
        XCTAssertEqual(store.packing(season: "winter", nights: 3).looks.map(\.id), ["lookL5"])

        // 主题色（蓝色系）：L1、L3 都配到牛仔蓝下装，候选 2 < target 4，不补齐。
        let theme = store.packing(season: "summer", nights: 3, tendency: .theme, themeColor: "蓝色系")
        XCTAssertEqual(theme.tendency, .theme)
        XCTAssertEqual(theme.themeColor, "蓝色系")
        XCTAssertFalse(theme.themeEmpty)
        XCTAssertEqual(theme.skippedLookIds, [])
        XCTAssertEqual(theme.summary, PackingSummary(itemCount: 2, lookCount: 2))
        XCTAssertEqual(theme.looks.map(\.id), ["lookL1", "lookL3"])
        XCTAssertEqual(theme.items.map(\.item.id), ["w_navy_top", "w_denim_bottom"])

        // 黑色：只有 L2。
        let black = store.packing(season: "summer", nights: 3, tendency: .theme, themeColor: "黑色")
        XCTAssertEqual(black.looks.map(\.id), ["lookL2"])
        XCTAssertEqual(black.summary, PackingSummary(itemCount: 2, lookCount: 1))
        XCTAssertEqual(black.items.map(\.item.id), ["w_custom_top", "w_black_bottom"])

        // 军绿色：衣橱里有（w_olive_outer），本季灵感里没有该色 → 0 套、themeEmpty。
        let olive = store.packing(season: "summer", nights: 3, tendency: .theme, themeColor: "军绿色")
        XCTAssertTrue(olive.themeEmpty)
        XCTAssertEqual(olive.themeColor, "军绿色")
        XCTAssertEqual(olive.summary, PackingSummary(itemCount: 0, lookCount: 0))
        XCTAssertEqual(olive.looks, [])
        XCTAssertEqual(olive.items, [])

        // 自选灵感：L4 零匹配进 skippedLookIds；target = min(available 2, 4) = 2。
        let picked = store.packing(season: "summer", nights: 3,
                                   selectedLookIds: ["lookL1", "lookL3", "lookL4"])
        XCTAssertEqual(picked.skippedLookIds, ["lookL4"])
        XCTAssertEqual(picked.summary, PackingSummary(itemCount: 2, lookCount: 2))
        XCTAssertEqual(picked.looks.map(\.id), ["lookL1", "lookL3"])
        XCTAssertEqual(picked.items.map(\.item.id), ["w_navy_top", "w_denim_bottom"])

        // 自选 + 倾向：池内 2 套，主题色蓝色系只剩 L1；跳过信息仍保留。
        let pickedTheme = store.packing(season: "summer", nights: 3,
                                        tendency: .theme, themeColor: "蓝色系",
                                        selectedLookIds: ["lookL1", "lookL2", "lookL4"])
        XCTAssertEqual(pickedTheme.skippedLookIds, ["lookL4"])
        XCTAssertEqual(pickedTheme.looks.map(\.id), ["lookL1"])
        XCTAssertEqual(pickedTheme.summary, PackingSummary(itemCount: 2, lookCount: 1))
        XCTAssertFalse(pickedTheme.themeEmpty)

        // 全选零匹配：0 套、skipped 含该套；不存在的 id 忽略。
        let onlySkipped = store.packing(season: "summer", nights: 3, selectedLookIds: ["lookL4"])
        XCTAssertEqual(onlySkipped.skippedLookIds, ["lookL4"])
        XCTAssertEqual(onlySkipped.summary, PackingSummary(itemCount: 0, lookCount: 0))
        let withStale = store.packing(season: "summer", nights: 3, selectedLookIds: ["lookL1", "lookL4", "lookMissing"])
        XCTAssertEqual(withStale.skippedLookIds, ["lookL4"])
        XCTAssertEqual(withStale.looks.map(\.id), ["lookL1"])

        // Catalog：数据源与映射。
        let book = Catalog(store: store, media: media)
        var settings = book.settings
        settings.tripSeason = "summer"
        book.updateSettings(settings)
        XCTAssertEqual(book.tripLooks().map(\.id).sorted(), ["lookL1", "lookL2", "lookL3", "lookL4"])
        XCTAssertEqual(book.tripLooks().first { $0.id == "lookL3" }?.counts, Look.Counts(hit: 1, alt: 1, miss: 1))
        // 色系行只含衣橱实际有衣服的色系，按 orderedPalette 顺序，自定义色最后且保留原值。
        XCTAssertEqual(book.tripThemeOptions.map(\.group), [
            "黑色", "蓝色系", "军绿色",
        ])
        XCTAssertEqual(book.tripThemeOptions.map(\.displayName), [
            "黑色", "蓝色系", "军绿色",
        ])
        XCTAssertEqual(book.tripThemeOptions.last?.colorHex, "#6d7150")

        // Catalog.planTrip 缺省调用：旧指纹不变，新字段带默认值。
        book.tripPlan = try await book.planTrip(season: "summer", nights: 3)
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).tendency, .minimal)
        XCTAssertNil(try XCTUnwrap(book.tripPlan).themeColor)
        XCTAssertFalse(try XCTUnwrap(book.tripPlan).themeEmpty)
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).skippedLookIds, [])
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).summary, PackingPlan.Summary(itemCount: 4, lookCount: 3))
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).looks.map(\.id), ["lookL1", "lookL3", "lookL2"])
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).items.map(\.id), [
            "w_navy_top", "w_custom_top", "w_denim_bottom", "w_black_bottom",
        ])

        // Catalog.planTrip 主题色：倾向 / 主题色 / 件数套数 / 自定义原值一路传到 PackingPlan。
        book.tripPlan = try await book.planTrip(season: "summer", nights: 3, tendency: .theme, themeColors: ["蓝色系"])
        let themed = try XCTUnwrap(book.tripPlan)
        XCTAssertEqual(themed.tendency, .theme)
        XCTAssertEqual(themed.themeColor, "蓝色系")
        XCTAssertFalse(themed.themeEmpty)
        XCTAssertEqual(themed.summary, PackingPlan.Summary(itemCount: 2, lookCount: 2))
        XCTAssertEqual(themed.looks.map(\.id), ["lookL1", "lookL3"])
        XCTAssertEqual(themed.items.map(\.id), ["w_navy_top", "w_denim_bottom"])

        book.tripPlan = try await book.planTrip(season: "summer", nights: 3, tendency: .theme, themeColors: ["军绿色"])
        let empty = try XCTUnwrap(book.tripPlan)
        XCTAssertTrue(empty.themeEmpty)
        XCTAssertEqual(empty.themeColor, "军绿色")
        XCTAssertEqual(empty.summary, PackingPlan.Summary(itemCount: 0, lookCount: 0))
        XCTAssertEqual(empty.looks, [])
        XCTAssertEqual(empty.items, [])

        book.tripPlan = try await book.planTrip(season: "summer", nights: 3, tendency: .theme, themeColors: ["custom:香芋紫"])
        let custom = try XCTUnwrap(book.tripPlan)
        XCTAssertEqual(custom.themeColor, "custom:香芋紫")
        XCTAssertEqual(custom.looks, [])
        XCTAssertTrue(custom.themeEmpty)
        XCTAssertEqual(custom.summary, PackingPlan.Summary(itemCount: 0, lookCount: 0))

        // Catalog.planTrip 自选：skippedLookIds 映射到 PackingPlan。
        book.tripPlan = try await book.planTrip(season: "summer", nights: 3, selectedLookIds: ["lookL1", "lookL3", "lookL4"])
        let pickedPlan = try XCTUnwrap(book.tripPlan)
        XCTAssertEqual(pickedPlan.tendency, .minimal)
        XCTAssertEqual(pickedPlan.skippedLookIds, ["lookL4"])
        XCTAssertEqual(pickedPlan.summary, PackingPlan.Summary(itemCount: 2, lookCount: 2))
        XCTAssertEqual(pickedPlan.looks.map(\.id), ["lookL1", "lookL3"])
        XCTAssertEqual(pickedPlan.skippedLookIds.count, 1)

        // 旧方案只有在本次读取和计算成功后才能替换。
        store.itemFetchFailureForTesting = AppFailure.storage
        do {
            book.tripPlan = try await book.planTrip(season: "summer", nights: 3)
            XCTFail("读取失败必须抛错")
        } catch {
            XCTAssertEqual(book.tripPlan, pickedPlan)
        }
        store.itemFetchFailureForTesting = nil

        // 切到 winter：tripLooks 与 planTrip 都只看 winter。
        settings.tripSeason = "winter"
        book.updateSettings(settings)
        XCTAssertEqual(book.tripLooks().map(\.id), ["lookL5"])
        book.tripPlan = try await book.planTrip(season: "winter", nights: 3)
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).looks.map(\.id), ["lookL5"])
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).items.map(\.id), ["w_navy_top"])
        XCTAssertEqual(try XCTUnwrap(book.tripPlan).tendency, .minimal)
    }
}

// MARK: - 文件内 fixture 构造工具

private func tendencyItem(_ id: String, _ styleType: String, _ layers: [String],
                          _ colorName: String, _ colorHex: String, _ mapped: String?) -> EngineItem {
    EngineItem(id: id, styleType: styleType, fit: "常规", layers: layers,
               colorName: colorName, colorHex: colorHex, mappedPresetColor: mapped,
               createdAtMs: 1_735_689_600_000)
}

private func tendencySlot(_ id: String, _ lookId: String, _ layer: String, _ styleType: String,
                          _ colorName: String, _ colorHex: String, _ mapped: String?) -> EngineSlot {
    EngineSlot(id: id, lookId: lookId, layer: layer, styleType: styleType, fit: "常规",
               colorName: colorName, colorHex: colorHex, mappedPresetColor: mapped)
}

private func tripItemDraft(_ id: String, _ styleType: String, _ layers: [String],
                           _ colorName: String, _ colorHex: String = "") -> ItemDraft {
    ItemDraft(id: id, styleType: styleType, fit: "常规", layers: layers,
              colorName: colorName, colorHex: colorHex,
              originalImagePath: "Media/originals/\(id).jpg",
              previewImagePath: "Media/previews/\(id).jpg",
              thumbImagePath: "Media/thumbs/\(id).jpg")
}

private func tripSlotDraft(_ id: String, _ layer: String, _ styleType: String,
                           _ colorName: String, _ colorHex: String = "") -> SlotDraft {
    SlotDraft(id: id, layer: layer, styleType: styleType, fit: "常规",
              colorName: colorName, colorHex: colorHex)
}

private func tripLookDraft(_ id: String, _ season: String, _ slots: [SlotDraft]) -> LookDraft {
    LookDraft(id: id, season: season,
              coverImagePath: "Media/originals/\(id).jpg",
              previewImagePath: "Media/previews/\(id).jpg",
              thumbImagePath: "Media/thumbs/\(id).jpg",
              slots: slots)
}
