import XCTest
import Foundation
@testable import OOTD

/// 相似款判定（B3）：层有交集（配饰按 accessoryGroup 细分）+ 同色系；款名/版型只排序不判定。
final class SimilarityTests: XCTestCase {
    private func subject(_ id: String,
                         style: String,
                         fit: String = "常规",
                         layers: [String],
                         colorName: String,
                         colorHex: String) -> SimilaritySubject {
        SimilaritySubject(id: id, styleType: style, fit: fit, layers: layers,
                          colorName: colorName, colorHex: colorHex)
    }

    func testSameLayerAndColorGroupIsSimilarRegardlessOfStyleName() {
        // 相似款素材里的两块黑色大衣：双排扣立领 vs 单排扣翻领——款名不同仍应判相似。
        let a = subject("a", style: "双排扣大衣", fit: "宽松", layers: ["outer"],
                        colorName: "黑色", colorHex: "#26262a")
        let b = subject("b", style: "单排扣大衣", fit: "直筒", layers: ["outer"],
                        colorName: "黑色", colorHex: "#26262a")
        XCTAssertEqual(a.colorGroup, "黑色")
        XCTAssertTrue(SimilarityEngine.isSimilar(a, b))
        // 同组不同色名也算同色系（黑色 vs 深灰色各自成组，不相似；黑色 vs 黑色同组）。
        let grey = subject("g", style: "大衣", layers: ["outer"], colorName: "深灰色", colorHex: "#5b5c61")
        XCTAssertFalse(SimilarityEngine.isSimilar(a, grey))
    }

    func testDifferentLayerNotSimilar() {
        let coat = subject("coat", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a")
        let pants = subject("pants", style: "长裤", layers: ["bottom"], colorName: "黑色", colorHex: "#26262a")
        XCTAssertFalse(SimilarityEngine.isSimilar(coat, pants))
    }

    func testDifferentColorGroupNotSimilar() {
        let black = subject("black", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a")
        let brown = subject("brown", style: "大衣", layers: ["outer"], colorName: "深棕色", colorHex: "#5c4031")
        XCTAssertFalse(SimilarityEngine.isSimilar(black, brown))
    }

    func testAccessoryRequiresSameAccessoryGroup() {
        let watch = subject("watch", style: "手表", layers: ["accessory"], colorName: "黑色", colorHex: "#26262a")
        let belt = subject("belt", style: "皮带", layers: ["accessory"], colorName: "黑色", colorHex: "#26262a")
        let watchAlt = subject("watch2", style: "腕表", layers: ["accessory"], colorName: "黑色", colorHex: "#26262a")
        let coat = subject("coat", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a")
        XCTAssertFalse(SimilarityEngine.isSimilar(watch, belt))
        XCTAssertTrue(SimilarityEngine.isSimilar(watch, watchAlt))
        XCTAssertFalse(SimilarityEngine.isSimilar(watch, coat))
    }

    func testMultiLayerIntersectionCounts() {
        let a = subject("a", style: "衬衫", layers: ["inner", "mid"], colorName: "白色", colorHex: "#fbfaf7")
        let b = subject("b", style: "衬衫", layers: ["mid", "outer"], colorName: "白色", colorHex: "#fbfaf7")
        XCTAssertTrue(SimilarityEngine.isSimilar(a, b))
    }

    func testCustomColorsMatchOnlySameCustomName() {
        let pink = ColorValue(colorName: "品红", colorHex: "#ff00ff", mappedPresetColor: nil)
        let pink2 = ColorValue(colorName: "品红", colorHex: "#ee00ee", mappedPresetColor: nil)
        let other = ColorValue(colorName: "荧光绿", colorHex: "#00ff00", mappedPresetColor: nil)
        let a = SimilaritySubject(id: "a", styleType: "T恤", fit: "常规", layers: ["inner"], color: pink)
        let b = SimilaritySubject(id: "b", styleType: "T恤", fit: "常规", layers: ["inner"], color: pink2)
        let c = SimilaritySubject(id: "c", styleType: "T恤", fit: "常规", layers: ["inner"], color: other)
        XCTAssertEqual(a.colorGroup, "custom:品红")
        XCTAssertTrue(SimilarityEngine.isSimilar(a, b))
        XCTAssertFalse(SimilarityEngine.isSimilar(a, c))
    }

    func testCrossGroupZeroFalseMatches() {
        // 三组相似款素材各取一张：黑大衣(outer) / 白T恤(inner) / 蓝牛仔裤(bottom) → 互不相似。
        let coat = subject("coat", style: "大衣", layers: ["outer"], colorName: "黑色", colorHex: "#26262a")
        let tee = subject("tee", style: "T恤", layers: ["inner"], colorName: "白色", colorHex: "#fbfaf7")
        let jeans = subject("jeans", style: "牛仔裤", layers: ["bottom"], colorName: "牛仔蓝", colorHex: "#5f82aa")
        XCTAssertFalse(SimilarityEngine.isSimilar(coat, tee))
        XCTAssertFalse(SimilarityEngine.isSimilar(coat, jeans))
        XCTAssertFalse(SimilarityEngine.isSimilar(tee, jeans))
    }

    func testSimilarListExcludesSelfAndSortsStyleFitFirst() {
        let target = subject("target", style: "双排扣大衣", fit: "宽松", layers: ["outer"],
                             colorName: "黑色", colorHex: "#26262a")
        let sameStyleFit = subject("b", style: "双排扣大衣", fit: "宽松", layers: ["outer"],
                                   colorName: "黑色", colorHex: "#26262a")
        let sameStyle = subject("c", style: "双排扣大衣", fit: "直筒", layers: ["outer"],
                                colorName: "黑色", colorHex: "#26262a")
        let otherStyle = subject("d", style: "风衣", fit: "直筒", layers: ["outer"],
                                 colorName: "黑色", colorHex: "#26262a")
        let unrelated = subject("e", style: "T恤", layers: ["inner"], colorName: "白色", colorHex: "#fbfaf7")
        let result = SimilarityEngine.similar(to: target, in: [unrelated, otherStyle, sameStyle, sameStyleFit, target])
        XCTAssertEqual(result.map(\.id), ["b", "c", "d"])
    }

    func testRecognizedGarmentBuildsSubject() throws {
        let garment = RecognizedGarment(styleType: "牛仔裤", fit: "直筒", colorName: "牛仔蓝",
                                        colorHex: "#5f82aa", layers: ["bottom"])
        let subject = SimilaritySubject(recognized: garment, id: "g1")
        XCTAssertEqual(subject.id, "g1")
        XCTAssertEqual(subject.layers, ["bottom"])
        XCTAssertEqual(subject.colorGroup, "蓝色系")
        let jacket = SimilaritySubject(recognized: RecognizedGarment(styleType: "夹克", fit: "宽松",
                                                                     colorName: "藏青色", colorHex: "#2a3854",
                                                                     layers: ["outer"]), id: "g2")
        XCTAssertFalse(SimilarityEngine.isSimilar(subject, jacket))
    }
}
