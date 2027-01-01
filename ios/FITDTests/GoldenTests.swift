import XCTest
@testable import OOTD

/// 跨语言黄金向量对拍：fixture 由 `server/scripts/golden-vectors.mjs` 用真实 JS 后端服务生成，
/// Swift 侧引擎必须逐字段、逐数组顺序完全一致；CIEDE2000 误差要求 `< 1e-9`。
final class GoldenTests: XCTestCase {
    private struct Fixture: Decodable {
        var schemaVersion: Int
        var palette: [PaletteEntry]
        var colorDeltaE: [DeltaECase]
        var presetNameCases: [PresetNameCase]
        var colorCases: [ColorCase]
        var statusCases: [StatusCase]
        var matchCases: [MatchCase]
        var needsCases: [NeedsCase]
        var packingCases: [PackingCase]
        var declutterCases: [DeclutterCase]
    }

    private struct PaletteEntry: Decodable {
        var name: String
        var hex: String
    }

    private struct DeltaECase: Decodable {
        var a: String
        var b: String
        var expected: Double
    }

    private struct PresetNameCase: Decodable {
        var input: String
        var expected: String?
    }

    private struct ColorCase: Decodable {
        var name: String
        var hex: String?
        var expected: ColorValue?
        var expectedError: Bool?
    }

    private struct StatusCase: Decodable {
        var a: ColorValue
        var b: ColorValue
        var expected: String
    }

    private struct MatchCase: Decodable {
        var name: String
        var slots: [EngineSlot]
        var items: [EngineItem]
        var expected: [MatchRow]
    }

    private struct NeedsCase: Decodable {
        var name: String
        var slots: [EngineSlot]
        var items: [EngineItem]
        var expected: [NeedRow]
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

    private struct DeclutterCase: Decodable {
        var name: String
        var totalLooks: Int
        var nowMs: Int64
        var slots: [EngineSlot]
        var items: [EngineItem]
        var expected: DeclutterOutcome
    }

    private func load() throws -> Fixture {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: "golden", withExtension: "json"),
                                "golden.json 未打进 FITDTests Bundle")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(Fixture.self, from: data)
    }

    func testFixtureVersionAndPalette() throws {
        let fixture = try load()
        XCTAssertEqual(fixture.schemaVersion, 1)
        XCTAssertEqual(fixture.palette.count, ColorEngine.orderedPalette.count)
        for (index, entry) in fixture.palette.enumerated() {
            XCTAssertEqual(entry.name, ColorEngine.orderedPalette[index].name)
            XCTAssertEqual(entry.hex, ColorEngine.orderedPalette[index].hex)
        }
    }

    func testCiede2000MatchesCulori() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.colorDeltaE.count, 30)
        for item in fixture.colorDeltaE {
            let actual = ColorEngine.ciede2000(item.a, item.b)
            XCTAssertLessThan(abs(actual - item.expected), 1e-9,
                              "deltaE \(item.a) ↔ \(item.b) 期望 \(item.expected) 实际 \(actual)")
        }
    }

    func testPresetName() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.presetNameCases.count, 10)
        for item in fixture.presetNameCases {
            XCTAssertEqual(ColorEngine.presetName(item.input), item.expected, "presetName \(item.input)")
        }
    }

    func testColor() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.colorCases.count, 6)
        for item in fixture.colorCases {
            if item.expectedError == true {
                XCTAssertThrowsError(try ColorEngine.color(name: item.name, hex: item.hex), "color \(item.name)")
            } else {
                XCTAssertEqual(try ColorEngine.color(name: item.name, hex: item.hex), item.expected, "color \(item.name)")
            }
        }
    }

    func testStatus() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.statusCases.count, 6)
        for item in fixture.statusCases {
            XCTAssertEqual(ColorEngine.status(item.a, item.b), item.expected,
                           "status \(item.a.colorName) ↔ \(item.b.colorName)")
        }
    }

    func testMatchCases() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.matchCases.count, 6)
        for item in fixture.matchCases {
            let actual = MatcherEngine.match(slots: item.slots, items: item.items)
            XCTAssertEqual(actual, item.expected, "match \(item.name)")
        }
    }

    func testNeedsCases() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.needsCases.count, 3)
        for item in fixture.needsCases {
            XCTAssertEqual(NeedsEngine.scan(slots: item.slots, items: item.items), item.expected, "needs \(item.name)")
        }
    }

    func testPackingCases() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.packingCases.count, 4)
        for item in fixture.packingCases {
            let actual = PackingEngine.plan(season: item.season,
                                            nights: item.nights,
                                            covers: item.covers,
                                            slots: item.slots,
                                            items: item.items)
            XCTAssertEqual(actual, item.expected, "packing \(item.name)")
        }
    }

    func testDeclutterRepeatedSlotsPreserveManualAndAccessoryRules() {
        let old = (0..<500).map { EngineItem(id: "i\($0)", styleType: "衬衫", layers: ["inner"],
                                             colorName: "雪白", colorHex: "#fbfaf7") }
        var slots = (0..<1000).map { EngineSlot(id: "s\($0)", lookId: "l\($0)", layer: "inner",
                                                styleType: "衬衫", colorName: "墨黑", colorHex: "#26262a") }
        slots[0].override = .manual("i0")
        slots[1].override = .manual("i1")
        slots[2].override = .missing
        for (index, style) in ["围巾", "手表"].enumerated() {
            slots.append(EngineSlot(id: "a\(index)", lookId: "l0", layer: "accessory",
                                    styleType: style, colorName: "雪白", colorHex: "#fbfaf7"))
        }
        let watch = EngineItem(id: "watch", styleType: "手表", layers: ["accessory"],
                               colorName: "雪白", colorHex: "#fbfaf7")
        let result = DeclutterEngine.evaluate(totalLooks: 1000, slots: slots, items: old + [watch])
        XCTAssertEqual(result.items, Array(old.dropFirst(2)))
    }

    func testDeclutterCases() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.declutterCases.count, 4)
        for item in fixture.declutterCases {
            let actual = DeclutterEngine.evaluate(totalLooks: item.totalLooks,
                                                  slots: item.slots,
                                                  items: item.items,
                                                  nowMs: item.nowMs)
            XCTAssertEqual(actual, item.expected, "declutter \(item.name)")
        }
    }
}
