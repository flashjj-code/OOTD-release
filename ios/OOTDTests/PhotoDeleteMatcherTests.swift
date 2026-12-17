import XCTest
import Foundation
@testable import OOTD

/// 拍合照删多件匹配（B3）：层兼容 + 同色系入围；款式名相同/相近、版型相同依次加分；
/// 得分并列即并列候选（全部列出、默认不勾），唯一最高分才默认勾选。
final class PhotoDeleteMatcherTests: XCTestCase {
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

        // 黑大衣：A/B 并列候选、默认不勾（款名不相近、版型也不相同 → 同为 40 分）。
        XCTAssertEqual(matches[0].candidates.map(\.itemId), ["seed_black_coat_a", "seed_black_coat_b"])
        XCTAssertEqual(matches[0].topCandidates.map(\.itemId), ["seed_black_coat_a", "seed_black_coat_b"])
        XCTAssertTrue(matches[0].isTied)
        XCTAssertNil(matches[0].defaultItemId)
        XCTAssertEqual(matches[0].topScore, PhotoDeleteMatcher.colorScore)
        XCTAssertTrue(matches[0].topCandidates.allSatisfy(\.isTop))

        // 酒红上装：唯一命中（针织衫 + 常规 + 酒红色），默认勾选。
        XCTAssertEqual(matches[1].candidates.map(\.itemId), ["seed_wine_top"])
        XCTAssertFalse(matches[1].isTied)
        XCTAssertEqual(matches[1].defaultItemId, "seed_wine_top")
        XCTAssertEqual(matches[1].topScore,
                       PhotoDeleteMatcher.colorScore + PhotoDeleteMatcher.exactStyleScore + PhotoDeleteMatcher.fitScore)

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
        XCTAssertEqual(match.candidates.map(\.itemId), ["wine"])
        XCTAssertFalse(match.isTied)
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
        // 白衬衫（内搭/白色）、酒红上装、驼色下装都被层或色门槛排除。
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

    func testCrossLayerAndCrossColorDoNotMatch() {
        let items = [
            item("bottom_black", style: "西裤", layers: ["bottom"], colorName: "黑色", colorHex: "#26262a"),
            item("outer_beige", style: "大衣", layers: ["outer"], colorName: "驼色", colorHex: "#b08256"),
        ]
        // 跨层（outer vs bottom 黑）与跨色（outer 黑 vs outer 驼）都不入围。
        let match = PhotoDeleteMatcher.match(piece: piece("立领双排扣", fit: "常规"), items: items)
        XCTAssertTrue(match.candidates.isEmpty)
        XCTAssertNil(match.defaultItemId)
        XCTAssertFalse(match.hasCandidates)
    }

    // MARK: - 加分与排序

    func testExactStyleScoresHigherThanCloseStyle() {
        let items = [
            item("close", style: "立领双排扣大衣", fit: "常规", layers: ["outer"]),
            item("exact", style: "双排扣大衣", fit: "常规", layers: ["outer"]),
        ]
        // 识别件款名「双排扣大衣」：exact=80；「立领双排扣大衣」包含它 → close=70。
        let match = PhotoDeleteMatcher.match(piece: piece("双排扣大衣", fit: "常规"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["exact", "close"])
        XCTAssertEqual(match.candidates[0].score, 80)
        XCTAssertEqual(match.candidates[1].score, 70)
        XCTAssertEqual(match.candidates.map(\.styleRelation), [.exact, .close])
        XCTAssertEqual(match.defaultItemId, "exact")
        XCTAssertFalse(match.isTied)
    }

    func testFitBreaksTieWhenStyleAndColorAreSame() {
        let items = [
            item("regular", style: "针织衫", fit: "常规", layers: ["outer"]),
            item("loose", style: "针织衫", fit: "宽松", layers: ["outer"]),
        ]
        let match = PhotoDeleteMatcher.match(piece: piece("针织衫", fit: "宽松"), items: items)
        XCTAssertEqual(match.candidates.map(\.itemId), ["loose", "regular"])
        XCTAssertEqual(match.candidates[0].score, 80)
        XCTAssertEqual(match.candidates[1].score, 70)
        XCTAssertEqual(match.defaultItemId, "loose")
        XCTAssertFalse(match.isTied)
    }

    func testSameScoreOrderIsDeterministicByItemId() {
        let items = [
            item("c", style: "风衣", fit: "宽松", layers: ["outer"]),
            item("b", style: "单排扣大衣", fit: "常规", layers: ["outer"]),
            item("a", style: "双排扣大衣", fit: "常规", layers: ["outer"]),
        ]
        let match = PhotoDeleteMatcher.match(piece: piece("立领双排扣", fit: "常规"), items: items)
        // a/b 同为「款式相近 + 版型相同」= 70，同分按衣橱单品 id 升序（不依赖抓取顺序）；c 仅入围 = 40。
        XCTAssertEqual(match.candidates.map(\.itemId), ["a", "b", "c"])
        XCTAssertEqual(match.candidates.map(\.score), [70, 70, 40])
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
        // 只共享「大衣」时的近义边界：与「大衣」无共同 2 字片段 → none（A/B 同为 40 分并列）。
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
        // 唯一最高分默认勾选；并列最高分默认不勾。
        XCTAssertEqual(rows.map(\.defaultSelection), [nil, "seed_wine_top", "seed_camel_bottom"])
        XCTAssertTrue(rows[0].isTied)
        XCTAssertFalse(rows[1].isTied)
        XCTAssertFalse(rows[2].isTied)

        var selection = DeleteSelectionModel(rows: rows)
        XCTAssertEqual(selection.count, 2)
        XCTAssertEqual(selection.selectedIds, ["seed_wine_top", "seed_camel_bottom"])
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertFalse(selection.allSelected)

        // 点黑大衣行 A chip → 勾选该件，件数 3；改成 B → 改选不增件；再点 B → 取消该件。
        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_a")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_a")
        XCTAssertEqual(selection.count, 3)
        XCTAssertTrue(selection.allSelected)

        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_b")
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_b")
        XCTAssertEqual(selection.count, 3)

        selection.toggle(rowID: "piece-0", itemID: "seed_black_coat_b")
        XCTAssertNil(selection.selectedItem(rowID: "piece-0"))
        XCTAssertEqual(selection.count, 2)
        XCTAssertFalse(selection.allSelected)

        // 全选给并列行勾第一个候选；取消全选清空。
        selection.selectAll()
        XCTAssertEqual(selection.selectedItem(rowID: "piece-0"), "seed_black_coat_a")
        XCTAssertEqual(selection.count, 3)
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
}
