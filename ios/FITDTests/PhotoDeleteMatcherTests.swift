import XCTest
import Foundation
@testable import OOTD

/// 拍合照删多件匹配（B3）：层兼容为必须；同色系优先加分（异色低置信不得默认勾选）；款式名相同/相近、版型相同依次加分；
/// 得分并列即并列候选（全部列出、默认不勾、必须明确点选），唯一同色最高分才默认勾选。
final class PhotoDeleteMatcherTests: XCTestCase {
    func testManualCandidatesCrossUpperLayersAndRankWithoutColor() {
        let items = [item("a", style: "牛仔裤", layers: ["bottom"]),
                     item("b", style: "风衣"), item("c", style: "开衫", layers: ["mid"])]
        for query in [piece("开衫"), piece("开衫", colorName: "", colorHex: "")] {
            XCTAssertEqual(PhotoCandidateRanking.rank(query, items: items).map { $0.item.id }, ["c", "b", "a"])
        }
        XCTAssertTrue(PhotoCandidateRanking.rank(piece("", colorName: "", colorHex: ""), items: items).isEmpty)
        XCTAssertTrue(PhotoCandidateRanking.rank(piece("开衫", layers: []), items: items).isEmpty)
        XCTAssertEqual(PhotoDeleteMatcher.match(piece: piece("开衫"), items: items).defaultItemId, "b")
    }

    func testManualRankingMatchesOnePieceAcrossLayersAndSeparatesShoes() {
        let items = [item("dress",style:"衬衫裙",layers:["bottom"]),item("shoe",style:"短靴",layers:["shoes"]),
                     item("bag",style:"草编托特包",layers:["bag"])]
        XCTAssertEqual(PhotoCandidateRanking.rank(piece("连衣裙",layers:[]),items:items).first?.item.id,"dress")
        let clothing = items + [item("suit",style:"连身裤",layers:["bottom"]),item("hat",style:"草帽",layers:["accessory"])]
        for style in ["长款格子衬衫","背心","长裤"] {
            XCTAssertEqual(Set(PhotoCandidateRanking.rank(piece(style,layers:["inner"]),items:clothing).map { $0.item.id }),["dress","suit"])
        }
        XCTAssertEqual(PhotoCandidateRanking.rank(piece("手提包",layers:["shoes","bag"]),items:items).map { $0.item.id },["bag"])
    }

    func testManualCandidatesPreferCloserNamesThenRecentAdditions() {
        var recent = item("z", style: "圆领毛衣")
        recent.createdAt = Date(timeIntervalSince1970: 100)
        let older = item("a", style: "圆领毛衣")
        let distant = item("b", style: "宽松毛衣")
        let order = PhotoCandidateRanking.rank(piece("圆领短款毛衣"), items: [older, distant, recent])
        XCTAssertEqual(order.map { $0.item.id }, ["z", "a", "b"])
    }

    func testManualColorHintsAreLocalToRanking() {
        XCTAssertEqual(PhotoCandidateRanking.colorGroups("浅米色"), ["米卡其系"])
        XCTAssertEqual(PhotoCandidateRanking.colorGroups("浅粉色"), PhotoCandidateRanking.colorGroups("粉色", hex: "#ffb6c1"))
        XCTAssertEqual(PhotoCandidateRanking.colorGroups("蓝白条纹"), ["蓝色系", "白色系"])
        XCTAssertEqual(PhotoCandidateRanking.colorGroups("黑白格纹"), ["黑色", "白色系"])
        XCTAssertTrue(PhotoCandidateRanking.colorGroups("未知").isEmpty)
        XCTAssertNil(ColorEngine.presetName("浅粉色"))
    }

    func testUnnamedIsManualEvenWhenSameColorUnique() throws {
        let items = [item("a", style: "大衣")]
        let blank = piece(" ")
        let match = PhotoDeleteMatcher.match(piece: blank, items: items)
        XCTAssertNil(match.defaultItemId)
        let rows = DeleteConfirmBuilder.photo(pieces: [blank, piece("大衣")], items: items)
        XCTAssertEqual(rows.first?.candidateIds, ["a"])
        var state = DeleteSelectionModel(rows: rows)
        XCTAssertNil(state.selectedItem(for: rows[0]))
        XCTAssertEqual(state.selectedItem(for: rows[1]), "a")
        state.selectAll()
        XCTAssertNil(state.selectedItem(for: rows[0]))
        state.toggle(rowID: rows[0].id, itemID: "a")
        XCTAssertEqual(state.selectedItem(for: rows[0]), "a")
        XCTAssertNil(PhotoDeleteMatcher.match(piece: piece("", colorName: "", colorHex: ""), items: items).defaultItemId)
    }

    func testPhotoConfirmationDoesNotReviveLegacyDefaults() {
        let items = [item("a", style: "大衣"), item("b", style: "夹克")]
        let coat = piece("大衣")
        let rows = PhotoConfirmation.rows(pieces: [coat, coat], items: items, confirmed: [0: "b"])
        var state = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(state.selectedIds, ["b"])
        state.selectAll()
        XCTAssertNil(state.selectedItem(for: rows[1]))
        state.toggle(rowID: rows[1].id, itemID: "a")
        XCTAssertEqual(state.selectedIds, ["b", "a"])
        for reply in [[:], [0: "a", 1: "a"], [0: "foreign"]] {
            let retry = PhotoConfirmation.rows(pieces: [coat, coat], items: items, confirmed: reply)
            var fresh = DeleteSelectionModel(rows: retry)
            fresh.selectAll()
            XCTAssertTrue(fresh.selectedIds.isEmpty)
            XCTAssertTrue(retry[0].candidateIds.contains("a"))
        }
        XCTAssertTrue(PhotoConfirmation.shortlist(coat, items: items + items, count: 1).isEmpty)
        XCTAssertTrue(PhotoConfirmation.shortlist(piece(" "), items: items, count: 1).isEmpty)
        let unlocated = RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "常规",
                                        colorName: "黑色", colorHex: "#26262a", bbox: [])
        XCTAssertTrue(PhotoConfirmation.shortlist(unlocated, items: items, count: 2).isEmpty)
    }

    func testUncertainLayerCannotAddAutomaticChoices() throws {
        let items = [item("jean", style: "牛仔裤", layers: ["bottom"])]
        let row: [String: Any] = ["style": "牛仔裤", "color": "黑色", "layers": ["inner", "mid", "outer"]]
        var jeans = try XCTUnwrap(sanitizePieces(["pieces": [row]])?.first)
        XCTAssertEqual(jeans.layers, ["bottom"])
        jeans.needsLayerConfirmation = false  // 批删界面隐藏提示，仍须限制默认勾选。
        XCTAssertEqual(PhotoConfirmation.shortlist(jeans, items: items, count: 1), ["jean"])
        let result = PhotoConfirmation.rows(pieces: [jeans], items: items, confirmed: [0: "jean"])
        var selection = DeleteSelectionModel(rows: result)
        selection.selectAll()
        XCTAssertTrue(selection.selectedIds.isEmpty)
        XCTAssertTrue(result[0].candidateIds.contains("jean"))
        selection.toggle(rowID: result[0].id, itemID: "jean")
        XCTAssertEqual(selection.selectedIds, ["jean"])
    }

    func testPriorCandidateGuardAlsoAppliesWithoutLayerHint() throws {
        let items = [item("cardigan", style: "针织开衫", layers: ["mid"]),
                     item("jeans", style: "牛仔裤", layers: ["bottom"])]
        let row = ["style": "背带裤", "layer": "mid", "color": "黑色"]
        let piece = try XCTUnwrap(sanitizePieces(["pieces": [row]])?.first)
        XCTAssertTrue(!piece.needsLayerConfirmation)
        XCTAssertEqual(piece.layers, ["mid"])
        XCTAssertEqual(piece.priorMatch?.layers, ["bottom"])
        let result = PhotoConfirmation.rows(pieces: [piece], items: items, confirmed: [0: "cardigan"])
        XCTAssertTrue(result[0].candidateIds.contains("cardigan"))
        XCTAssertTrue(DeleteSelectionModel(rows: result).selectedIds.isEmpty)
        let translated = ["style": "vest", "layer": "inner", "color": "黑色"]
        let vest = try XCTUnwrap(sanitizePieces(["pieces": [translated]])?.first)
        XCTAssertEqual(vest.styleType, "背心")
        XCTAssertEqual(vest.priorMatch?.style, "vest")
    }

    func testCompatibleUncertainLayerStillAllowsConfirmedChoice() throws {
        let items = [item("shirt", style: "衬衫", layers: ["inner", "outer"])]
        let row = ["style": "衬衫", "color": "黑色", "layer": "outer"]
        let pieces = try XCTUnwrap(sanitizePieces(["pieces": [row]]))
        XCTAssertTrue(pieces[0].needsLayerConfirmation)
        let result = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: [0: "shirt"])
        XCTAssertEqual(DeleteSelectionModel(rows: result).selectedIds, ["shirt"])
    }

    func testIncompleteRowsRemainManual() throws {
        let items = [item("c", style: "大衣")]
        let parsed = try XCTUnwrap(CloudVisionClient.parseModelObject(
            #"[{"style":"大衣"},{"style":"未知","layer":"outer"},{"layer":"outer","color":"黑色"},{"style":"","layer":"outer"}]"#))
        let pieces = try XCTUnwrap(sanitizePieces(parsed))
        let rows = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: [0:"c"])
        XCTAssertEqual(rows.count, 4)
        var selection = DeleteSelectionModel(rows: rows)
        selection.selectAll()
        XCTAssertTrue(selection.selectedIds.isEmpty)
        for row in rows { XCTAssertEqual(row.candidateIds, ["c"]) }
        selection.toggle(rowID: rows[0].id, itemID: "c")
        XCTAssertEqual(selection.selectedIds, ["c"])
    }

    func testLegacyOnlySelectsLocatedGarmentsWithValidLayer() throws {
        let items = [item("j", style: "牛仔裤", layers: ["bottom"]), item("c", style: "大衣")]
        let jeans: [String: Any] = ["style":"牛仔裤","layer":"bottom","color":"黑色","bbox":[0.5,0,0.5,1]]
        for (layer, box) in [("outer",[0.0,0,400,1000]), ("上衣",[0.0,0,0.4,1])] {
            let coat: [String: Any] = ["style":"大衣","layer":layer,"color":"黑色","bbox":box]
            let pieces = try XCTUnwrap(sanitizePieces(["pieces":[coat, jeans]], keepPartial: false))
            let rows = DeleteConfirmBuilder.photo(pieces: pieces, items: items)
            XCTAssertEqual(DeleteSelectionModel(rows: rows).selectedIds, ["j"])
        }
    }

    func testOriginalCountSurvivesFilteringAndWrapping() throws {
        let jeans = #"{"style":"牛仔裤","layer":"bottom","color":"黑色","bbox":[500,0,900,1000]}"#
        let items = [item("j", style: "牛仔裤", layers: ["bottom"])]
        for first in [#"{"style":"","layer":"outer"}"#, "{}", "null", #"{"note":"说明"}"#] {
            let array = "[\(first),\(jeans)]"
            for text in [array, "{\"items\":\(array)}", "[{\"garments\":\(array)}]"] {
                let parsed = try XCTUnwrap(CloudVisionClient.parseModelObject(text))
                let pieces = try XCTUnwrap(sanitizePieces(parsed))
                XCTAssertEqual(pieces.count, first.contains("outer") ? 2 : 1)
                let last = try XCTUnwrap(pieces.last)
                XCTAssertTrue(last.sourceCount >= 2)
                XCTAssertTrue(PhotoConfirmation.shortlist(last, items: items, count: pieces.count).isEmpty)
                let rows = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: [pieces.count-1:"j"])
                XCTAssertTrue(DeleteSelectionModel(rows: rows).selectedIds.isEmpty)
            }
        }
        let truncated = "说明：[\(jeans),{\"bbox\":[0,0,1,1]"
        let first = try XCTUnwrap(CloudVisionClient.parseModelObject(truncated).flatMap(sanitizePieces)?.first)
        XCTAssertEqual(first.sourceCount, 2)
        XCTAssertTrue(PhotoConfirmation.shortlist(first, items: items, count: 1).isEmpty)
        let lone = try XCTUnwrap(CloudVisionClient.parseModelObject("[\(jeans)]").flatMap(sanitizePieces)?.first)
        XCTAssertEqual(PhotoConfirmation.shortlist(lone, items: items, count: 1), ["j"])
    }

    func testIdenticalBareGarmentsAreNotRepeatedContainers() throws {
        let jeans = #"{"style_type":"牛仔裤","layer":"bottom","color":"黑色","bbox":[500,0,900,1000]}"#
        let items = [item("jean", style: "牛仔裤", layers: ["bottom"])]
        for text in ["第一件：\(jeans) 第二件：\(jeans)", jeans + jeans] {
            let pieces = try XCTUnwrap(CloudVisionClient.parseModelObject(text).flatMap(sanitizePieces))
            XCTAssertEqual(pieces.map(\.styleType), ["牛仔裤","牛仔裤"])
            XCTAssertEqual(pieces.map(\.sourceCount), [2,2])
            for p in pieces {
                XCTAssertTrue(PhotoConfirmation.shortlist(p, items: items, count: 1).isEmpty)
            }
            let rows = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: [0:"jean"])
            XCTAssertTrue(DeleteSelectionModel(rows: rows).selectedIds.isEmpty)
        }
        let missing = #"{"style_type":"牛仔裤","layer":"bottom","color":"黑色"}"#
        for row in [missing, jeans] {
            for container in ["[\(row)]", "{\"pieces\":[\(row)]}", "{\"items\":[\(row)]}"] {
                let raw = try XCTUnwrap(CloudVisionClient.parseModelObject("第一件：\(container) 第二件：\(container)"))
                let pieces = try XCTUnwrap(sanitizePieces(raw))
                XCTAssertEqual(pieces.map(\.sourceCount), [2,2])
                for (index, piece) in pieces.enumerated() {
                    XCTAssertTrue(PhotoConfirmation.shortlist(piece, items: items, count: 1).isEmpty)
                    let rows = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: [index:"jean"])
                    XCTAssertTrue(DeleteSelectionModel(rows: rows).selectedIds.isEmpty)
                }
            }
        }
    }

    func testRepeatedStyleAliasesGuardUnlocatedConfirmation() throws {
        let items = [item("jean", style: "牛仔裤", layers: ["bottom"])]
        for key in ["style_type","styleType","style","type","款式","STYLE-TYPE","style type",#"\u6b3e\u5f0f"#] {
            let row = #"{"\#(key)":"牛仔裤","\#(key)":"牛仔裤","layer":"bottom","color":"黑色"}"#
            let text = #"{"items":[\#(row)]}"#
            let pieces = try XCTUnwrap(CloudVisionClient.parseModelObject(text).flatMap(sanitizePieces))
            XCTAssertEqual(pieces.map(\.sourceCount), [2], key)
            XCTAssertTrue(PhotoConfirmation.shortlist(pieces[0], items: items, count: 1).isEmpty)
            let rows = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: [0:"jean"])
            XCTAssertTrue(DeleteSelectionModel(rows: rows).selectedIds.isEmpty)
        }
    }

    func testEveryBlockProtectsUnlocatedRowsAndDuplicateKeys() throws {
        let jeans = #"{"style_type":"牛仔裤","layer":"bottom","color":"黑色","bbox":[500,0,900,1000]}"#
        let coat = #"{"style_type":"大衣","color":"黑色","bbox":[0,0,0.4,1]}"#
        let items = [item("j", style: "牛仔裤", layers: ["bottom"])]
        let duplicate = #"{"style_type":"牛仔裤","style_type":"牛仔裤","layer":"bottom","color":"黑色","bbox":[500,0,900,1000]}"#
        let emptyFirst = #"{"style_type":""}"# + jeans
        for text in [jeans+coat, "\(jeans) 第二件：\(coat)", "[\(jeans)]\n[\(coat)]",
                     "{\"pieces\":[\(jeans)]}{\"pieces\":[\(coat)]}", duplicate, emptyFirst] {
            let result = try XCTUnwrap(CloudVisionClient.parseModelObject(text).flatMap(sanitizePieces))
            XCTAssertEqual(result.map(\.styleType), [duplicate, emptyFirst].contains(text) ? ["牛仔裤"] : ["牛仔裤","大衣"])
            XCTAssertEqual(result[0].sourceCount, 2)
            XCTAssertTrue(PhotoConfirmation.shortlist(result[0], items: items, count: result.count).isEmpty)
            let rows = PhotoConfirmation.rows(pieces: result, items: items, confirmed: [0:"j"])
            XCTAssertTrue(DeleteSelectionModel(rows: rows).selectedIds.isEmpty)
        }
    }

    @MainActor
    func testDeadlineDiscardsBothDuplicatesAndRejectsLateResult() async {
        let pieces = Array(repeating: piece("大衣"), count: 5)
        let items = [item("a",style:"大衣"), item("b",style:"大衣")]
        var sent = 0
        let accepted = await PhotoConfirmationRun.run(pieces: pieces, items: items, budget: .milliseconds(120)) { _, _ in
            Data([1])
        } confirm: { _, _, _ in
            sent += 1
            if sent <= 2 { return "a" }
            if sent == 3 { return "b" }
            try? await Task.sleep(for: .seconds(2))
            return "b"
        }
        XCTAssertEqual(sent, 4)
        XCTAssertEqual(accepted, [2:"b"])
        let rows = PhotoConfirmation.rows(pieces: pieces, items: items, confirmed: accepted)
        XCTAssertNil(rows[0].defaultSelection)
        XCTAssertNil(rows[1].defaultSelection)
        XCTAssertEqual(rows[2].defaultSelection, "b")
        XCTAssertNil(rows[3].defaultSelection)
    }

    @MainActor
    func testSharedDeadlineMissingImageAndCancellation() async throws {
        let pieces = [piece("大衣"), piece("夹克"), piece("风衣")]
        let items = [item("a", style: "大衣"), item("b", style: "夹克")]
        var prepared = 0
        var sent = 0
        let result = await PhotoConfirmationRun.run(pieces: pieces, items: items, budget: .milliseconds(80)) { _, _ in
            prepared += 1
            return Data([1])
        } confirm: { _, _, _ in
            sent += 1
            if sent == 1 { return "a" }
            try? await Task.sleep(for: .seconds(1))
            return "b"
        }
        XCTAssertEqual(result, [0:"a"])
        XCTAssertEqual(prepared, 2)
        let missing = await PhotoConfirmationRun.run(pieces: pieces, items: items) { _, _ in nil }
            confirm: { _, _, _ in sent += 1; return "a" }
        XCTAssertTrue(missing.isEmpty)
        XCTAssertEqual(sent, 2)
        let expired = await PhotoConfirmationRun.run(pieces: pieces, items: items, budget: .milliseconds(30)) { _, _ in
            try? await Task.sleep(for: .seconds(1))
            return Data([1])
        } confirm: { _, _, _ in sent += 1; return "a" }
        XCTAssertTrue(expired.isEmpty)
        XCTAssertEqual(sent, 2)
        let old = Task { @MainActor in
            await PhotoConfirmationRun.run(pieces: pieces, items: items) { _, _ in
                try? await Task.sleep(for: .seconds(1))
                return Data([1])
            } confirm: { _, _, _ in sent += 1; return "a" }
        }
        await Task.yield()
        old.cancel()
        let cancelled = await old.value
        XCTAssertTrue(cancelled.isEmpty)
        let retry = await PhotoConfirmationRun.run(pieces: [pieces[0]], items: items) { _, _ in Data([1]) }
            confirm: { _, _, _ in "b" }
        XCTAssertEqual(retry, [0:"b"])
        XCTAssertEqual(sent, 2)
    }

    private func item(_ id: String,
                      style: String,
                      fit: String = "常规",
                      layers: [String] = ["outer"],
                      colorName: String = "黑色",
                      colorHex: String = "#26262a") -> WardrobeItem {
        let color = try? ColorEngine.color(name: colorName, hex: colorHex)
        return WardrobeItem(id: id,
                            styleType: style,
                            colorName: colorName,
                            colorHex: colorHex,
                            mappedPresetColor: color?.mappedPresetColor,
                            fit: fit,
                            layers: layers,
                            originalImagePath: "Media/originals/\(id).jpg",
                            previewImagePath: "Media/previews/\(id).jpg",
                            thumbImagePath: "Media/thumbs/\(id).jpg",
                            cutoutImagePath: nil,
                            cutoutStatus: "done",
                            createdAt: Date(timeIntervalSince1970: 0),
                            updatedAt: Date(timeIntervalSince1970: 0))
    }

    private func piece(_ style: String,
                       fit: String = "常规",
                       layers: [String] = ["outer"],
                       colorName: String = "黑色",
                       colorHex: String = "#26262a") -> RecognizedPiece {
        RecognizedPiece(layers: layers,
                        styleType: style,
                        fit: fit,
                        colorName: colorName,
                        colorHex: colorHex,
                        bbox: [0.1, 0.1, 0.5, 0.5])
    }

    /// 与 `AcceptanceFixture` 的 `multi-delete`/`trash-seed` 固定衣橱一致：
    /// 黑大衣 A、黑大衣 B（相似款）、酒红上装、驼色下装、白衬衫（fit 均为「常规」）。
    private func seedWardrobe() -> [WardrobeItem] {
        [
            item("seed_black_coat_a", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a"),
            item("seed_black_coat_b", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a"),
            item("seed_wine_top", style: "针织衫", fit: "常规", layers: ["inner"], colorName: "酒红色", colorHex: "#762f39"),
            item("seed_camel_bottom", style: "休闲裤", fit: "常规", layers: ["bottom"], colorName: "驼色", colorHex: "#b08256"),
            item("seed_white_shirt", style: "衬衫", fit: "常规", layers: ["inner"], colorName: "白色", colorHex: "#fbfaf7"),
        ]
    }

    /// `delete_01` 的 3 个识别件（与 P3 的 `multi-delete` 夹具同字段）。
    private func delete01Pieces() -> [RecognizedPiece] {
        [
            RecognizedPiece(layers: ["outer"], styleType: "立领双排扣", fit: "宽松",
                            colorName: "黑色", colorHex: "#26262a", bbox: [0.06, 0.06, 0.40, 0.42]),
            RecognizedPiece(layers: ["inner"], styleType: "针织衫", fit: "常规",
                            colorName: "酒红色", colorHex: "#762f39", bbox: [0.52, 0.08, 0.36, 0.36]),
            RecognizedPiece(layers: ["bottom"], styleType: "休闲裤", fit: "常规",
                            colorName: "驼色", colorHex: "#b08256", bbox: [0.22, 0.54, 0.50, 0.38]),
        ]
    }

    // MARK: - delete_01 三件 → 种子衣橱

    func testDelete01PiecesAgainstSeedWardrobe() {
        let matches = PhotoDeleteMatcher.match(pieces: delete01Pieces(), items: seedWardrobe())
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(matches.map(\.pieceIndex), [0, 1, 2])

        // 黑大衣：A/B 并列候选、默认不勾（同色 60 分；款名不相近、版型也不相同）。
        XCTAssertEqual(matches[0].candidates.map(\.itemId), ["seed_black_coat_a", "seed_black_coat_b"])
        XCTAssertEqual(matches[0].topCandidates.map(\.itemId), ["seed_black_coat_a", "seed_black_coat_b"])
        XCTAssertTrue(matches[0].isTied)
        XCTAssertFalse(matches[0].isLowConfidence)
        XCTAssertNil(matches[0].defaultItemId)
        XCTAssertEqual(matches[0].topScore, PhotoDeleteMatcher.colorScore)
        XCTAssertTrue(matches[0].topCandidates.allSatisfy(\.isTop))
        XCTAssertTrue(matches[0].topCandidates.allSatisfy(\.colorMatched))

        // 酒红上装：唯一同色最高分（针织衫+常规+酒红色），默认勾选；白衬衫是同层异色低置信候选，不进 top。
        XCTAssertEqual(matches[1].topCandidates.map(\.itemId), ["seed_wine_top"])
        XCTAssertEqual(matches[1].candidates.map(\.itemId), ["seed_wine_top", "seed_white_shirt"])
        XCTAssertEqual(matches[1].candidates.map(\.colorMatched), [true, false])
        XCTAssertFalse(matches[1].isTied)
        XCTAssertFalse(matches[1].isLowConfidence)
        XCTAssertEqual(matches[1].defaultItemId, "seed_wine_top")
        XCTAssertEqual(matches[1].topScore,
                       PhotoDeleteMatcher.colorScore + PhotoDeleteMatcher.exactStyleScore)

        // 驼色下装：唯一命中（休闲裤 + 常规 + 驼色），默认勾选。
        XCTAssertEqual(matches[2].candidates.map(\.itemId), ["seed_camel_bottom"])
        XCTAssertFalse(matches[2].isTied)
        XCTAssertEqual(matches[2].defaultItemId, "seed_camel_bottom")
    }

    // MARK: - 唯一 / 并列 / 无候选

    func testUniqueMatch() {
        let items = [
            item("wine", style: "针织衫", layers: ["inner"], colorName: "酒红色", colorHex: "#762f39"),
            item("white", style: "衬衫", layers: ["inner"], colorName: "白色", colorHex: "#fbfaf7"),
        ]
        let match = PhotoDeleteMatcher.match(
            piece: piece("针织衫", fit: "常规", layers: ["inner"], colorName: "酒红色", colorHex: "#762f39"),
            items: items)
        // 同色唯一最高分 wine 默认勾选；白衬衫同层但异色 → 低置信候选，不参与 top/默认。
        XCTAssertEqual(match.topCandidates.map(\.itemId), ["wine"])
        XCTAssertEqual(match.candidates.map(\.itemId), ["wine", "white"])
        XCTAssertEqual(match.candidates.map(\.colorMatched), [true, false])
        XCTAssertFalse(match.isTied)
        XCTAssertFalse(match.isLowConfidence)
        XCTAssertEqual(match.defaultItemId, "wine")
        XCTAssertEqual(match.topCandidates.count, 1)
    }

    func testTiedTopHasNoDefaultAndListsAllTiedCandidates() {
        let items = seedWardrobe()
        let match = PhotoDeleteMatcher.match(piece: delete01Pieces()[0], items: items)
        XCTAssertEqual(match.topCandidates.count, 2)
        XCTAssertTrue(match.isTied)
        XCTAssertNil(match.defaultItemId)
        XCTAssertEqual(Set(match.topCandidates.map(\.itemId)), ["seed_black_coat_a", "seed_black_coat_b"])
        // 白衬衫/酒红上装/驼下装分别是内搭/下装：层不兼容被排除；没有异色外层候选 → 只有 A/B 同色并列。
        XCTAssertEqual(match.candidates.count, 2)
    }

    func testNoCandidatesForUnrelatedPiece() {
        let match = PhotoDeleteMatcher.match(
            piece: piece("运动鞋", fit: "常规", layers: ["shoes"], colorName: "军绿色", colorHex: "#6d7150"),
            items: seedWardrobe())
        XCTAssertFalse(match.hasCandidates)
        XCTAssertTrue(match.candidates.isEmpty)
        XCTAssertNil(match.defaultItemId)
        XCTAssertFalse(match.isTied)
        XCTAssertNil(match.topScore)
    }

    func testCrossLayerDoesNotMatch() {
        let items = [
            item("bottom_black", style: "西裤", layers: ["bottom"], colorName: "黑色", colorHex: "#26262a"),
            item("outer_black", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a"),
        ]
        // 跨层（outer 识别件 vs bottom 黑）不兼容：只有层兼容的同色 outer 入围。
        let match = PhotoDeleteMatcher.match(piece: piece("立领双排扣", fit: "常规"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["outer_black"])
        XCTAssertEqual(match.defaultItemId, "outer_black")
    }

    /// 异色低置信：仍作为层兼容候选列出（可明确点选），但不得默认勾选、不得被全选选中。
    func testCrossColorCandidateIsLowConfidenceAndNeverDefault() {
        let items = [
            item("bottom_black", style: "西裤", layers: ["bottom"], colorName: "黑色", colorHex: "#26262a"),
            item("outer_beige", style: "大衣", layers: ["outer"], colorName: "驼色", colorHex: "#b08256"),
        ]
        // 跨层被排除；跨色 outer 驼保留为低置信候选。
        let match = PhotoDeleteMatcher.match(piece: piece("立领双排扣", fit: "常规"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["outer_beige"])
        XCTAssertEqual(match.candidates.map(\.colorMatched), [false])
        XCTAssertTrue(match.hasCandidates)
        XCTAssertTrue(match.isLowConfidence)
        XCTAssertNil(match.defaultItemId)
        XCTAssertFalse(match.isTied)

        // 清单行：异色低置信默认不勾、不是并列（单个候选）；点整行不勾、必须明确点选 chip。
        let rows = DeleteConfirmBuilder.photo(
            pieces: [piece("立领双排扣", fit: "常规")],
            items: items)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].candidateIds, ["outer_beige"])
        XCTAssertNil(rows[0].defaultSelection)
        XCTAssertTrue(rows[0].isLowConfidence)
        XCTAssertFalse(rows[0].isTied)
        var selection = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(selection.count, 0)
        // 全选跳过异色低置信未决行。
        selection.selectAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        // 点整行不默认勾选；明确点 chip 才勾选。
        selection.toggleRow(rows[0])
        XCTAssertEqual(selection.count, 0)
        selection.toggle(rowID: "piece-0", itemID: "outer_beige")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "outer_beige")
        XCTAssertEqual(selection.count, 1)
    }

    /// 同色系优先：同色基础分（60）高于异色候选最高分（款名相近 20 + 版型相同 10 = 30）；
    /// 即使异色候选款名完全相同+版型相同（40）也排在任意同色候选之后，且不参与最高分。
    func testSameColorOutranksCrossColorEvenWithExactStyleAndFit() {
        let items = [
            item("same_color_base", style: "风衣", fit: "宽松", layers: ["outer"], colorName: "黑色", colorHex: "#26262a"),
            item("cross_color_exact", style: "针织衫", fit: "常规", layers: ["outer"], colorName: "驼色", colorHex: "#b08256"),
        ]
        let match = PhotoDeleteMatcher.match(piece: piece("针织衫", fit: "常规"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["same_color_base", "cross_color_exact"])
        XCTAssertEqual(match.candidates.map(\.score),
                       [PhotoDeleteMatcher.colorScore,
                        PhotoDeleteMatcher.exactStyleScore])
        XCTAssertEqual(match.candidates.map(\.colorMatched), [true, false])
        XCTAssertEqual(match.topCandidates.map(\.itemId), ["same_color_base"])
        XCTAssertEqual(match.defaultItemId, "same_color_base")
        XCTAssertFalse(match.isTied)
        XCTAssertFalse(match.isLowConfidence)
    }

    /// 异色候选同为最高分时：并列但低置信，全部列出、默认不勾。
    func testCrossColorTieIsLowConfidenceAndNoDefault() {
        let items = [
            item("beige_a", style: "双排扣大衣", fit: "常规", layers: ["outer"], colorName: "驼色", colorHex: "#b08256"),
            item("beige_b", style: "单排扣大衣", fit: "常规", layers: ["outer"], colorName: "驼色", colorHex: "#b08256"),
        ]
        let match = PhotoDeleteMatcher.match(piece: piece("立领双排扣", fit: "常规"), items: items)
        XCTAssertEqual(match.topCandidates.map(\.itemId), ["beige_a", "beige_b"])
        XCTAssertTrue(match.isTied)
        XCTAssertTrue(match.isLowConfidence)
        XCTAssertNil(match.defaultItemId)
        XCTAssertTrue(match.topCandidates.allSatisfy { !$0.colorMatched })
    }

    // MARK: - 加分与排序

    func testExactStyleScoresHigherThanCloseStyle() {
        let items = [
            item("close", style: "立领双排扣大衣", fit: "常规", layers: ["outer"]),
            item("exact", style: "双排扣大衣", fit: "常规", layers: ["outer"]),
        ]
        // 同色 60：识别件款名「双排扣大衣」→ exact=60+30+10=100；「立领双排扣大衣」包含它 → close=60+20+10=90。
        let match = PhotoDeleteMatcher.match(piece: piece("双排扣大衣", fit: "常规"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["exact", "close"])
        XCTAssertEqual(match.candidates.map(\.score), [90, 80])
        XCTAssertEqual(match.candidates.map(\.styleRelation), [.exact, .close])
        XCTAssertEqual(match.defaultItemId, "exact")
        XCTAssertFalse(match.isTied)
    }

    func testSameStyleAndColorTieIgnoresFit() {
        let items = [
            item("regular", style: "针织衫", fit: "常规", layers: ["outer"]),
            item("loose", style: "针织衫", fit: "宽松", layers: ["outer"]),
        ]
        let match = PhotoDeleteMatcher.match(piece: piece("针织衫", fit: "宽松"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["loose", "regular"])
        XCTAssertEqual(match.candidates.map(\.score), [90, 90])
        XCTAssertNil(match.defaultItemId)
        XCTAssertTrue(match.isTied)
    }

    func testSameScoreOrderIsDeterministicByItemId() {
        let items = [
            item("c", style: "风衣", fit: "宽松", layers: ["outer"]),
            item("b", style: "单排扣大衣", fit: "常规", layers: ["outer"]),
            item("a", style: "双排扣大衣", fit: "常规", layers: ["outer"]),
        ]
        let match = PhotoDeleteMatcher.match(piece: piece("立领双排扣", fit: "常规"), items: items)
        // a/b 同为「同色 + 款式相近 + 版型相同」= 60+20+10=90，同分按衣橱单品 id 升序；c 同色基础 = 60。
        XCTAssertEqual(match.candidates.map(\.itemId), ["a", "b", "c"])
        XCTAssertEqual(match.candidates.map(\.score), [80, 80, 60])
        XCTAssertEqual(match.topCandidates.map(\.itemId), ["a", "b"])
        XCTAssertTrue(match.isTied)
        XCTAssertNil(match.defaultItemId)

        // 反过来输入 → 结果顺序不变（同分按 id 升序，确定性）。
        let reversed = PhotoDeleteMatcher.match(
            piece: piece("立领双排扣", fit: "常规"),
            items: [items[0], items[2], items[1]])
        XCTAssertEqual(reversed.candidates.map(\.itemId), ["a", "b", "c"])
        XCTAssertEqual(reversed.topCandidates.map(\.itemId), ["a", "b"])
        XCTAssertNil(reversed.defaultItemId)
    }

    func testStyleRelation() {
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("针织衫", "针织衫"), .exact)
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation(" 针织衫 ", "针织衫"), .exact)
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("立领双排扣", "双排扣大衣"), .close)
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("立领双排扣", "单排扣大衣"), .close)
        // 只共享「大衣」时的近义边界：与「大衣」无共同 2 字片段 → none（A/B 同为同色 60 分并列）。
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("立领双排扣", "大衣"), .none)
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("针织衫", "衬衫"), .none)
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("", "大衣"), .none)
        XCTAssertEqual(PhotoDeleteMatcher.styleRelation("大衣", ""), .none)
    }

    func testAccessoryLayerRequiresSameAccessoryGroup() {
        let items = [
            item("belt", style: "皮带", fit: "常规", layers: ["accessory"], colorName: "黑色", colorHex: "#26262a"),
            item("watch", style: "腕表", fit: "常规", layers: ["accessory"], colorName: "黑色", colorHex: "#26262a"),
        ]
        let match = PhotoDeleteMatcher.match(
            piece: piece("手表", fit: "常规", layers: ["accessory"], colorName: "黑色", colorHex: "#26262a"),
            items: items)
        // 同为配饰层但部位不同（手表 vs 皮带）不算层兼容；腕表同为 watch 部位 → 候选。
        XCTAssertEqual(match.candidates.map(\.itemId), ["watch"])
        XCTAssertEqual(match.defaultItemId, "watch")
    }

    // MARK: - 确认清单行模型与选择逻辑（不依赖 UI）

    func testMultiSelectRowsDefaultAllSelectedAndToggle() {
        let rows = DeleteConfirmBuilder.multiSelect(ids: ["seed_black_coat_a", "seed_white_shirt"],
                                                    items: seedWardrobe())
        XCTAssertEqual(rows.map(\.id), ["seed_black_coat_a", "seed_white_shirt"])
        XCTAssertTrue(rows.allSatisfy { $0.kind == .multiSelect })
        XCTAssertEqual(rows.map(\.candidateIds), [["seed_black_coat_a"], ["seed_white_shirt"]])
        XCTAssertEqual(rows.map(\.defaultSelection), ["seed_black_coat_a", "seed_white_shirt"])

        var selection = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(selection.count, 2)
        XCTAssertEqual(selection.selectedIds, ["seed_black_coat_a", "seed_white_shirt"])
        XCTAssertTrue(selection.allSelected)

        selection.toggle(rowID: "seed_black_coat_a", itemID: "seed_black_coat_a")
        XCTAssertEqual(selection.count, 1)
        XCTAssertEqual(selection.selectedIds, ["seed_white_shirt"])
        XCTAssertFalse(selection.allSelected)
        XCTAssertTrue(selection.isSelected(rowID: "seed_white_shirt", itemID: "seed_white_shirt"))

        selection.toggleAll()
        XCTAssertEqual(selection.count, 2)
        XCTAssertTrue(selection.allSelected)
        selection.toggleAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertFalse(selection.allSelected)
        XCTAssertTrue(selection.selectedIds.isEmpty)
    }

    func testPhotoRowsForDelete01PlacementAndChipsSelection() {
        let rows = DeleteConfirmBuilder.photo(pieces: delete01Pieces(), items: seedWardrobe())
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.id), ["piece-0", "piece-1", "piece-2"])
        XCTAssertTrue(rows.allSatisfy { $0.kind == .photo })
        XCTAssertEqual(rows.map(\.candidateIds), [
            ["seed_black_coat_a", "seed_black_coat_b"],
            ["seed_wine_top"],
            ["seed_camel_bottom"],
        ])
        // 唯一同色最高分默认勾选；并列最高分默认不勾、低置信标记为 false。
        XCTAssertEqual(rows.map(\.defaultSelection), [nil, "seed_wine_top", "seed_camel_bottom"])
        XCTAssertEqual(rows.map(\.isLowConfidence), [false, false, false])
        XCTAssertTrue(rows[0].isTied)
        XCTAssertFalse(rows[1].isTied)
        XCTAssertFalse(rows[2].isTied)

        var selection = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(selection.count, 2)
        XCTAssertEqual(selection.selectedIds, ["seed_wine_top", "seed_camel_bottom"])
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertFalse(selection.allSelected)

        // ① 并列候选必须明确点选：点黑大衣整行不勾（跳过未决，不默认选第一个 chip）。
        selection.toggleRow(rows[0])
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertEqual(selection.count, 2)
        XCTAssertFalse(selection.allSelected)

        // 点黑大衣行 A chip → 勾选该件，件数 3；改成 B → 改选不增件；再点 B → 取消该件。
        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_a")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_a")
        XCTAssertEqual(selection.count, 3)
        XCTAssertTrue(selection.allSelected)

        // 已选中的行再点整行 → 取消该行。
        selection.toggleRow(rows[0])
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertEqual(selection.count, 2)
        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_a")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_a")

        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_b")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_b")
        XCTAssertEqual(selection.count, 3)
        XCTAssertTrue(selection.allSelected) // 显式改选后仍是 3 件全选

        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_b")
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertEqual(selection.count, 2)
        XCTAssertFalse(selection.allSelected)

        // ① 全选跳过未决（并列候选）：已有默认项保持选中，并列行仍为空，不能默认全选第一个候选。
        selection.selectAll()
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertEqual(selection.count, 2)
        XCTAssertFalse(selection.allSelected)

        // 取消全选清空；多选入口的全选/取消全选语义不受影响（见上一条用例）。
        selection.clearAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertTrue(selection.selectedIds.isEmpty)
    }

    func testPhotoRowWithoutCandidatesCannotBeSelected() {
        let piece = RecognizedPiece(layers: ["shoes"], styleType: "运动鞋", fit: "常规",
                                    colorName: "军绿色", colorHex: "#6d7150", bbox: [0.1, 0.1, 0.5, 0.5])
        let rows = DeleteConfirmBuilder.photo(pieces: [piece], items: seedWardrobe())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "piece-0")
        XCTAssertTrue(rows[0].candidateIds.isEmpty)
        XCTAssertNil(rows[0].defaultSelection)
        XCTAssertFalse(rows[0].hasCandidates)

        var selection = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(selection.count, 0)
        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_a")
        XCTAssertEqual(selection.count, 0)
        selection.toggleRow(rows[0])
        XCTAssertEqual(selection.count, 0)
        selection.selectAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertFalse(selection.allSelected)
    }

    func testSelectedIdsDeduplicateWhenTwoRowsPickSameItem() {
        let row1 = DeleteConfirmRow(id: "piece-0", kind: .photo, itemId: nil, pieceIndex: 0, piece: nil,
                                    candidateIds: ["same", "other"], defaultSelection: "same")
        let row2 = DeleteConfirmRow(id: "piece-1", kind: .photo, itemId: nil, pieceIndex: 1, piece: nil,
                                    candidateIds: ["same"], defaultSelection: "same")
        let selection = DeleteSelectionModel(rows: [row1, row2])
        XCTAssertEqual(selection.selectedIds, ["same"])
        XCTAssertEqual(selection.count, 1)
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "same")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-1"), "same")
    }

    func testSimilarItemsUsesSimilarityEngine() {
        let items = seedWardrobe()
        XCTAssertEqual(DeleteSimilarity.similarItems(to: "seed_black_coat_a", in: items).map(\.id),
                       ["seed_black_coat_b"])
        XCTAssertEqual(DeleteSimilarity.similarItems(to: "seed_black_coat_b", in: items).map(\.id),
                       ["seed_black_coat_a"])
        XCTAssertTrue(DeleteSimilarity.similarItems(to: "seed_wine_top", in: items).isEmpty)
        XCTAssertTrue(DeleteSimilarity.similarItems(to: "seed_camel_bottom", in: items).isEmpty)
        XCTAssertTrue(DeleteSimilarity.similarItems(to: "seed_white_shirt", in: items).isEmpty)
        XCTAssertTrue(DeleteSimilarity.similarItems(to: "missing", in: items).isEmpty)
    }

    func testSimilarCountMatchesCheckedItems() {
        let rows = DeleteConfirmBuilder.multiSelect(ids: ["seed_black_coat_a", "seed_white_shirt"],
                                                    items: seedWardrobe())
        var selection = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(selection.count, 2)
        let items = seedWardrobe()
        let selectedSimilar = selection.selectedIds.filter { !DeleteSimilarity.similarItems(to: $0, in: items).isEmpty }
        XCTAssertEqual(selectedSimilar, ["seed_black_coat_a"])

        // 取消黑大衣后没有勾选单品带相似款；再勾回又出现。
        selection.toggle(rowID: "seed_black_coat_a", itemID: "seed_black_coat_a")
        XCTAssertTrue(selection.selectedIds.filter { !DeleteSimilarity.similarItems(to: $0, in: items).isEmpty }.isEmpty)
        selection.selectAll()
        XCTAssertEqual(selection.selectedIds.filter { !DeleteSimilarity.similarItems(to: $0, in: items).isEmpty },
                       ["seed_black_coat_a"])
    }

    // MARK: - ① 全选/取消全选只作用于可操作项（A/B 并列 + C/D 唯一）

    func testToggleAllOnlyAffectsActionableRowsAndPreservesExplicitTiePick() {
        // delete_01 = A/B 并列未决 + 酒红/驼色唯一可操作项（C/D）
        let rows = DeleteConfirmBuilder.photo(pieces: delete01Pieces(), items: seedWardrobe())
        var selection = DeleteSelectionModel(rows: rows)

        // 可操作项只有 C/D；A/B 并列未决不算可操作（默认不勾）。
        XCTAssertEqual(selection.actionableRows.map(\.id), ["piece-1", "piece-2"])
        XCTAssertTrue(selection.hasActionableRows)
        XCTAssertTrue(selection.allActionableSelected)
        XCTAssertFalse(selection.allSelected, "A/B 未选，全部可移出行未全选")
        XCTAssertEqual(selection.count, 2)
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))

        // 全部可操作项已选时再点 = 取消全选：只取消 C/D，A/B 仍不勾。
        selection.toggleAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertNil(selection.selectedItem(rowID: "piece-1"))
        XCTAssertNil(selection.selectedItem(rowID: "piece-2"))
        XCTAssertFalse(selection.allActionableSelected)

        // 未选时点全选 → 只勾 C/D（A/B 仍不勾）；再点 → C/D 取消（A/B 仍不勾）。
        selection.toggleAll()
        XCTAssertEqual(selection.selectedIds, ["seed_wine_top", "seed_camel_bottom"])
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertTrue(selection.allActionableSelected)
        XCTAssertFalse(selection.allSelected)
        selection.toggleAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        // 连点两次（全选 ↔ 取消全选）稳定，绝不选中 A/B。
        selection.toggleAll()
        XCTAssertEqual(selection.count, 2)
        selection.toggleAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))

        // 用户显式点选 A：A 是显式选择，全选/取消全选都不改它。
        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_a")
        XCTAssertEqual(selection.selectedIds, ["seed_black_coat_a"])
        selection.toggleAll() // 可操作项未选 → 全选 C/D，A 保留
        XCTAssertEqual(selection.count, 3)
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_a")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-1"), "seed_wine_top")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-2"), "seed_camel_bottom")
        selection.toggleAll() // 全部可操作项已选 → 取消 C/D，A 保留
        XCTAssertEqual(selection.selectedIds, ["seed_black_coat_a"])
        XCTAssertNil(selection.selectedItem(rowID: "piece-1"))
        XCTAssertNil(selection.selectedItem(rowID: "piece-2"))
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_a")

        // 取消全选（clearAll 同语义）也只清可操作项，保留显式 A；resetAll 才彻底清空。
        selection.toggleAll()
        XCTAssertEqual(selection.count, 3)
        selection.clearAll()
        XCTAssertEqual(selection.selectedIds, ["seed_black_coat_a"])
        selection.resetAll()
        XCTAssertEqual(selection.count, 0)
        XCTAssertTrue(selection.selectedIds.isEmpty)
    }

    func testSelectAllDisabledAndNoOpWhenNoActionableRows() {
        let tieRow = DeleteConfirmRow(id: "piece-0", kind: .photo, itemId: nil, pieceIndex: 0, piece: nil,
                                      candidateIds: ["A", "B"], defaultSelection: nil)
        let missingRow = DeleteConfirmRow(id: "piece-1", kind: .photo, itemId: nil, pieceIndex: 1, piece: nil,
                                          candidateIds: [], defaultSelection: nil)
        var selection = DeleteSelectionModel(rows: [tieRow, missingRow])
        XCTAssertTrue(selection.actionableRows.isEmpty)
        XCTAssertFalse(selection.hasActionableRows)
        XCTAssertFalse(selection.allActionableSelected)
        selection.toggleAll()
        XCTAssertEqual(selection.count, 0)
        selection.selectAll()
        XCTAssertEqual(selection.count, 0)

        // 显式点 chip 不算可操作项（按钮仍禁用/不动作），但显式选择保留。
        selection.toggle(rowID: "piece-0", itemID: "A")
        XCTAssertEqual(selection.selectedIds, ["A"])
        XCTAssertFalse(selection.hasActionableRows)
        selection.toggleAll()
        XCTAssertEqual(selection.selectedIds, ["A"])
        selection.clearAll()
        XCTAssertEqual(selection.selectedIds, ["A"], "取消全选只作用于可操作项，无则保留显式选择")
        selection.resetAll()
        XCTAssertEqual(selection.count, 0)
    }

    func testDeleteListNoticesDistinguishReadFailureNoMatchNoCandidateAndSingleDeleteZero() {
        XCTAssertEqual(DeleteListNotice.readFailure, "衣橱清单读取失败，请重试")
        XCTAssertEqual(DeleteListNotice.noSelectionMatch, "所选单品已不在衣橱")
        XCTAssertEqual(DeleteListNotice.noCandidate, "衣橱里没找到这件")
        XCTAssertEqual(DeleteListNotice.singleDeleteGone, "该单品已不在衣橱")
        XCTAssertNotEqual(DeleteListNotice.readFailure, DeleteListNotice.noSelectionMatch)
        XCTAssertNotEqual(DeleteListNotice.readFailure, DeleteListNotice.noCandidate)
        XCTAssertNotEqual(DeleteListNotice.noSelectionMatch, DeleteListNotice.noCandidate)
        XCTAssertNotEqual(DeleteListNotice.singleDeleteGone, DeleteListNotice.readFailure)

        // 单删 0 件：不得当作成功（返回准确失败提示）；移出 ≥1 件才成功。
        XCTAssertNil(DeleteListNotice.singleDeleteFailure(removed: 1))
        XCTAssertEqual(DeleteListNotice.singleDeleteFailure(removed: 0), DeleteListNotice.singleDeleteGone)
        XCTAssertEqual(DeleteListNotice.singleDeleteFailure(removed: -1), DeleteListNotice.singleDeleteGone)

        // 无匹配：多选清单空行；无候选：拍合照识别件仍 1 行、行内无候选（两者不混）。
        let items = seedWardrobe()
        XCTAssertTrue(DeleteConfirmBuilder.multiSelect(ids: ["missing-a", "missing-b"], items: items).isEmpty)
        let rows = DeleteConfirmBuilder.photo(
            pieces: [piece("运动鞋", fit: "常规", layers: ["shoes"], colorName: "军绿色", colorHex: "#6d7150")],
            items: items)
        XCTAssertEqual(rows.count, 1, "拍合照 1 个识别件恒为 1 行")
        XCTAssertTrue(rows[0].candidateIds.isEmpty, "无匹配 → 行内无候选")
        XCTAssertFalse(rows[0].hasCandidates)
        XCTAssertFalse(rows[0].isLowConfidence)
    }

    // MARK: - ② 实际提交计数 / 复核提示 / ③ 角标「未知」

    func testSubmitOutcomeUsesActualRemovedCountAndPromptsReviewOnMismatch() {
        let ok = DeleteSubmitOutcome(removed: 2, checked: 2)
        XCTAssertFalse(ok.isMismatch)
        XCTAssertEqual(ok.missingCount, 0)
        XCTAssertEqual(ok.toastText, "已移出衣橱 · 2 件")
        XCTAssertNil(ok.reviewMessage)

        let partial = DeleteSubmitOutcome(removed: 1, checked: 2)
        XCTAssertTrue(partial.isMismatch)
        XCTAssertEqual(partial.missingCount, 1)
        XCTAssertEqual(partial.toastText, "已移出衣橱 · 1 件（勾选 2 件，1 件已不在衣橱，请复核）")
        XCTAssertTrue(partial.toastText.contains("请复核"))
        XCTAssertEqual(partial.reviewMessage, "实际移出 1 件，勾选 2 件，有 1 件已不在衣橱，请复核")

        let none = DeleteSubmitOutcome(removed: 0, checked: 2)
        XCTAssertTrue(none.isMismatch)
        XCTAssertEqual(none.toastText, "清单已变化：勾选的 2 件已不在衣橱，请复核")
        XCTAssertEqual(none.reviewMessage, "清单已变化：勾选的 2 件已不在衣橱，请复核")

        // 负值钳到 0（防御）。
        let clamped = DeleteSubmitOutcome(removed: -1, checked: -2)
        XCTAssertEqual(clamped.removed, 0)
        XCTAssertEqual(clamped.checked, 0)
        XCTAssertFalse(clamped.isMismatch)
    }

    func testTrashBadgeShowsUnknownOnReadFailureInsteadOfZero() {
        XCTAssertEqual(TrashBadge.count(0).title, "最近删除")
        XCTAssertEqual(TrashBadge.count(0).accessibilityValue, "0")
        XCTAssertEqual(TrashBadge.count(2).title, "最近删除 2")
        XCTAssertEqual(TrashBadge.count(2).accessibilityValue, "2")
        XCTAssertEqual(TrashBadge.unknown.title, "最近删除 未知")
        XCTAssertEqual(TrashBadge.unknown.accessibilityValue, "未知")
        XCTAssertNotEqual(TrashBadge.unknown.title, TrashBadge.count(0).title)
    }
}
