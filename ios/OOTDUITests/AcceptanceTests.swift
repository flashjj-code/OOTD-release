import XCTest
import UIKit

@MainActor
final class AcceptanceTests: XCTestCase {
    private let app = XCUIApplication()
    private var path = ""
    private var step = 0
    private var captured = Set<String>()
    /// 启动时缓存一次窗口 frame，避免每次判断可点性都重新取快照（慢机上很贵）。
    private var cachedWindowFrame = CGRect.zero
    /// 真实验收测试图目录：由源文件路径推导（仓库内 ios/OOTDUITests/Fixtures）；
    /// 目录不存在时传空串，让 App 侧自动回退到条纹占位图。
    private static let fixturesDirectory: String = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let dir = root.appendingPathComponent("Fixtures", isDirectory: true).path
        return FileManager.default.fileExists(atPath: dir) ? dir : ""
    }()

    /// 每条用例的关键步骤截图预算：同一条用例最多 5 张，全量 22 × 5 = 110 张（改前约 375–600 张）。
    /// 失败诊断截图走 forceCapture，不受预算限制。
    /// 修正证据截图（失败弹框 / 末槽删除 / 风格建议 / 列表刷新 / 识别完成后的选图）走 captureEvidence：
    /// 这些画面都排在每条用例第 5 张之后，走预算会被静默丢弃——那正是上一轮验收 110 张截图出现盲区的原因。
    /// 加完 6 张证据后全量约 116 张（22 × 5 + 6），仍在 110–130 的可接受区间内。
    private let captureBudget = 5

    /// 慢机（Codemagic Mac mini M2 8GB + iOS 18.5 模拟器）上统一放宽的等待。
    /// 全部按「等条件」使用，不靠 sleep 猜时间。
    private enum Wait {
        static let toast: TimeInterval = 15
        static let value: TimeInterval = 20
        static let cards: TimeInterval = 25
        static let reveal: TimeInterval = 25
        static let gone: TimeInterval = 25
        static let ingest: TimeInterval = 30
        /// 选完照片后等「识别中」结束、表单（或失败态）出现的上限。
        static let ingestSettled: TimeInterval = 25
        static let menu: TimeInterval = 25
        static let stripe: TimeInterval = 20
        static let scale: TimeInterval = 10
        static let scrollStep: TimeInterval = 1
        static let frameChange: TimeInterval = 5
        static let foreground: TimeInterval = 5
        static let pinch: TimeInterval = 15
        static let switchValue: TimeInterval = 25
        static let dialog: TimeInterval = 10
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testS1ARetryDialogCancelAndAbandon() {
        launch("S1A", "failure")
        add()
        tap(button("识别失败"), "failure-actions")
        // 修正证据：失败弹框（重新识别 / 取消）出现、按钮可见时截图；不改任何点击与断言。
        _ = waitForDialogOption(["重新识别"])
        captureEvidence("failure-dialog")
        tap(dialogButton("取消"), "cancel-retry-dialog")
        visible(destinationButton("放进衣橱"), "destination-preserved")
        tap(button("识别失败"), "reopen-retry-dialog")
        tap(dialogButton("重新识别"), "retry")
        tap(button("识别失败"), "second-failure")
        tap(dialogButton("放弃识别"), "abandon-recognition")
        cleanLibrary()
    }

    func testS1BRetryRecognizesAndS5AConfirmsPrefill() {
        launch("S1B-S5A", "retry")
        add()
        tap(button("识别失败"), "failure-actions")
        // 修正证据：重试路径的失败弹框出现、按钮可见时截图；不改任何点击与断言。
        _ = waitForDialogOption(["重新识别"])
        captureEvidence("failure-dialog")
        tap(dialogButton("重新识别"), "retry-to-success")
        lookFields("藏青色夹克", draft: 0)
        value(field("款式"), "夹克", direction: .down)
        value(field("版型"), "宽松", direction: .down)
        value(field("色名"), "藏青色", direction: .down)
        reveal(button("外层"), direction: .up)
        XCTAssertTrue(button("外层").isSelected)
        XCTAssertTrue(save.isEnabled)
        capture("retry-prefilled-valid")
        chooseStyle("夹克", step: "look-ingest-style-options")
        tap(save, "save-after-successful-retry")
        gone(button("ingest-close"), "retry-save-dismissed")
        visible(button("look-card"), "retry-result-saved")
    }

    func testS1CSplitFailureAndRetry() {
        launch("S1C", "split-retry")
        tap(button("衣橱"), "wardrobe")
        add()
        split()
        visible(text("识别失败，请手动调整裁切框"), "split-failed")
        XCTAssertFalse(save.isEnabled)
        visible(element("crop-center"), "editable-fallback-box")
        tap(button("重试识别"), "retry-split")
        tap(element("crop-picker"), "open-recognized-pieces")
        visible(button("牛仔蓝牛仔裤"), "second-piece")
        tap(button("藏青色夹克"), "select-first-piece")
        XCTAssertTrue(save.isEnabled)
        capture("split-retry-valid")
        discard()
        cleanCloset()
    }

    func testS2ALookZoomKeepsForm() {
        launch("S2A", "look")
        add()
        lookFields("藏青色夹克", draft: 0)
        chooseFit("修身")
        tap(element("draft-0-藏青色夹克"), "collapse-edited-slot", direction: .up)
        zoom(button("draft-photo-0"), pixels: "1200x1600")
        lookFields("藏青色夹克", draft: 0)
        value(field("版型"), "修身", direction: .down)
        discard()
        cleanLibrary()
    }

    func testS2BSingleAndBatchZoomUseTheirOwnOriginals() {
        launch("S2B", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        chooseFit("修身")
        zoom(button("识别结果图片"), pixels: "1200x1600", direction: .up)
        value(field("版型"), "修身", direction: .down)
        discard()
        cleanCloset()
        add(2)
        zoom(button("draft-photo-0"), pixels: "1200x1600")
        let second = button("draft-photo-1")
        zoom(second, pixels: "1200x1500", direction: .down)
        XCTAssertTrue(save.isEnabled)
        capture("batch-save-still-enabled")
        discard()
        cleanCloset()
    }

    func testS3StyleMenusForAllSevenLayers() {
        launch("S3", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        tap(button("内搭"), "clear-prefilled-layer")
        let baseline: [(String, [String])] = [
            ("外层", ["大衣", "夹克", "风衣", "西装", "西装外套", "羽绒服", "棉服", "牛仔外套", "皮衣", "冲锋衣", "风壳", "开衫", "马甲"]),
            ("中层", ["卫衣", "针织衫", "毛衣", "衬衫", "开衫", "马甲", "背心"]),
            ("内搭", ["衬衫", "T恤", "长袖T恤", "打底衫", "吊带", "背心", "POLO衫", "针织衫"]),
            ("下装", ["休闲裤", "牛仔裤", "西裤", "半身裙", "短裤", "阔腿裤", "运动裤", "连衣裙"]),
            ("鞋", ["运动鞋", "皮鞋", "靴子", "凉鞋", "乐福鞋", "德比鞋", "短靴", "芭蕾鞋", "拖鞋", "玛丽珍鞋"]),
            ("包", ["托特包", "单肩包", "双肩包", "腰包", "斜挎包", "腋下包", "手提包", "水桶包", "帆布包"]),
            ("配饰", ["帽子", "腰带", "围巾", "丝巾", "手套", "棒球帽", "眼镜", "墨镜", "项链", "耳环", "耳钉", "手链", "手表", "袜子"]),
        ]
        let known = Set(baseline.flatMap { $0.1 })
        tap(button("款式选项"), "open-no-layer-menu")
        assertStyles(["衬衫", "开衫", "卫衣", "针织衫", "休闲裤", "半身裙", "运动鞋", "帽子", "腰带"],
                     known: known, step: "no-layer-catalog")
        // 修正证据：风格建议菜单打开时截图（走 captureEvidence，不占步骤预算）。
        captureEvidence("style-suggestions")
        tap(choice("衬衫"), "select-default-style")
        for (index, entry) in baseline.enumerated() {
            let (layer, expected) = entry
            tap(button(layer), "select-layer-\(index)", direction: .up)
            XCTAssertTrue(button(layer).isSelected)
            tap(button("款式选项"), "open-layer-\(index)", direction: .down)
            assertStyles(expected, known: known, step: "verify-catalog-\(index)")
            tap(choice(expected[0]), "choose-style-\(index)")
            value(field("款式"), expected[0])
            tap(button(layer), "clear-layer-\(index)", direction: .up)
        }
        tap(button("中层"), "select-mid")
        tap(button("内搭"), "also-select-inner")
        tap(button("款式选项"), "open-merged-menu", direction: .down)
        assertStyles(Array(Set(baseline[1].1 + baseline[2].1)), known: known, step: "deduplicated-merged-catalog")
        tap(choice("衬衫"), "select-merged-option")
        discard()
        cleanCloset()
    }

    func testS3SaveRepresentativeStylesAndOpenItemDetails() {
        launch("S3-save", "item")
        tap(button("衣橱"), "wardrobe")
        let examples = [("外层", "西装外套"), ("鞋", "乐福鞋"), ("包", "托特包"), ("配饰", "围巾")]
        for (index, entry) in examples.enumerated() {
            let (layer, style) = entry
            add()
            tap(button("内搭"), "clear-prefilled-layer")
            tap(button(layer), "select-layer-\(index)")
            tap(button("款式选项"), "open-category-options-\(index)", direction: .down)
            tap(choice(style), "select-category-style-\(index)")
            value(field("款式"), style)
            tap(save, "save-category-style-\(index)")
            gone(button("ingest-close"), "style-save-dismissed-\(index)")
            let card = cards.matching(NSPredicate(format: "label CONTAINS %@", style)).firstMatch
            // 修正证据：保存成功、衣橱列表刷新（新卡片出现）后截图；轮询等卡片，不加固定 sleep。
            _ = waitUntil(Wait.cards) { card.exists }
            captureEvidence("style-list-refreshed")
            tap(card, "inspect-saved-style-\(index)", direction: .up)
            value(field("款式"), style, direction: .down)
            reveal(button(layer), direction: .up)
            XCTAssertTrue(button(layer).isSelected)
            capture("saved-layer-verified-\(index)")
            tap(navButton("取消"), "close-style-detail-\(index)")
        }
    }

    func testS4BatchLookSaveClosesWithBothCovers() {
        launch("S4-batch-look", "look")
        add(2)
        tap(save, "save-two-looks", toast: "已存为灵感")
        gone(button("ingest-close"), "batch-look-save-dismissed")
        let looks = app.buttons.matching(identifier: "look-card")
        visible(lookCard(at: 1), "second-cover-visible")
        XCTAssertEqual(looks.count, 2)
        assertTemporaryFilesCleared()
    }

    func testS4S7LookSaveClosesAndListAndDetailShowClearImages() {
        launch("S4-S7", "look")
        add()
        visible(element("draft-0-藏青色夹克"), "recognized-slot", direction: .down)
        tap(save, "save-look", toast: "已存为灵感")
        gone(button("ingest-close"), "ingest-closed")
        let card = app.buttons["look-card"]
        reveal(card)
        XCTAssertFalse(text("本季暂无灵感").exists)
        assertStripeDetail(in: card, step: "list-rendered-reference-detail")
        tap(card, "open-saved-look")
        let detailPhoto = button("look-detail-photo")
        value(detailPhoto, "900x1200")
        assertStripeDetail(in: detailPhoto, step: "detail-rendered-reference-detail")
        XCTAssertFalse(text("原图").exists)
        visible(text("已有 0 / 2"), "both-saved-slots-counted", direction: .down)
        reveal(detailPhoto, direction: .up)
        zoom(detailPhoto, pixels: "1200x1600")
        tap(button("返回"), "return-to-library")
        visible(card, "saved-card-retained")
    }

    func testS4S5BSingleAndBatchWardrobeSaves() {
        launch("S4-S5B", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        checkShirt()
        tap(save, "save-single", toast: "已放进衣橱 · 1 件")
        gone(button("ingest-close"), "single-closed")
        assertCards(1)
        add(3)
        setSwitch(toggleSwitch("ingest-enabled-1"), to: "0", "disable-second", direction: .down)
        tap(save, "save-enabled-batch", toast: "已放进衣橱 · 2 件")
        gone(button("ingest-close"), "batch-closed")
        assertCards(3)
    }

    func testS5BManualDestinationStillRecognizes() {
        launch("S5B-manual", "manual")
        tap(button("衣橱"), "wardrobe")
        add()
        tap(destinationButton("放进衣橱"), "choose-wardrobe")
        checkShirt()
        tap(save, "save-manually-routed")
        gone(button("ingest-close"), "manual-ingest-closed")
        assertCards(1)
    }

    func testS5CS2CMultiCropControlsAndSave() {
        launch("S5C-S2C", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        let toggle = toggleSwitch("拆多件")
        tapSwitch(toggle, "ask-to-split")
        tap(cancelButton(), "cancel-split")
        value(toggle, "0")
        checkShirt()
        split()
        value(toggle, "1")
        dragCrop("crop-center", dx: 12, dy: 12)
        for corner in 0..<4 {
            dragCrop("crop-corner-\(corner)", dx: corner.isMultiple(of: 2) ? 8 : -8,
                     dy: corner < 2 ? 8 : -8)
        }
        selectSecondCrop()
        chooseFit("宽松")
        addAndRemoveCrop()
        zoom(button("放大图片"), pixels: "1200x1600", direction: .up)
        selectSecondCrop()
        value(field("版型"), "宽松")
        chooseStyle("牛仔裤", step: "split-style-options")
        tap(save, "save-cropped-pieces", toast: "已放进衣橱 · 2 件")
        gone(button("ingest-close"), "split-save-closed")
        assertCards(2)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "夹克")).count, 1)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "牛仔裤")).count, 1)
        capture("two-recognized-crops")
        add()
        split()
        tapSwitch(toggle, "ask-to-return-to-single")
        tap(cancelButton(), "cancel-return")
        value(toggle, "1")
        tapSwitch(toggle, "confirm-return-to-single")
        tap(dialogButton("关闭"), "return-to-single")
        value(toggle, "0")
        checkShirt()
        discard()
        assertCards(2)
        assertTemporaryFilesCleared()
    }

    func testD01DiscardSingleLookAfterCancelPreservesEdits() {
        launch("D01", "look")
        add()
        lookFields("藏青色夹克", draft: 0)
        chooseFit("修身")
        tap(button("ingest-close"), "ask-to-discard")
        tap(dialogButton("取消"), "cancel-discard")
        value(field("版型"), "修身")
        discard()
        cleanLibrary()
    }

    func testD02DiscardBatchLooksAfterEditingSecond() {
        launch("D02", "look")
        add(2)
        lookFields("藏青色夹克", draft: 1)
        chooseFit("修身")
        value(field("版型"), "修身")
        discard()
        cleanLibrary()
    }

    func testD03DiscardSingleItemAfterEditing() {
        launch("D03", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        chooseFit("修身")
        value(field("版型"), "修身")
        discard()
        cleanCloset()
    }

    func testD04DiscardBatchItemsWithSecondDisabled() {
        launch("D04", "item")
        tap(button("衣橱"), "wardrobe")
        add(3)
        let second = toggleSwitch("ingest-enabled-1")
        setSwitch(second, to: "0", "toggle-second-off", direction: .down)
        discard()
        cleanCloset()
    }

    func testD05DiscardSplitAfterAddingRemovingAndEditingCrop() {
        launch("D05", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        split()
        selectSecondCrop()
        chooseFit("宽松")
        addAndRemoveCrop()
        selectSecondCrop()
        value(field("版型"), "宽松")
        discard()
        cleanCloset()
    }

    func testD06CloseDisabledDuringRecognitionThenAbandonFailure() {
        launch("D06", "slow")
        // 这条用例要先抓住「识别中」窗口，所以选图后不等稳定；选图截图留到「识别失败」出现后再补拍。
        add(deferSelectCapture: true)
        // 「识别中」窗口由 fixture 的 slow 场景控制（已拉长到 8s，见 AcceptanceFixture.swift）。
        // 等「识别中 OR 已失败」任一状态出现，然后原子地等「识别中 且 关闭按钮禁用」被观察到。
        let recognizing = element("recognizing")
        let failure = button("识别失败")
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            recognizing.exists || failure.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: Wait.reveal), .completed,
                       "Recognition neither progressed nor failed in time")
        // 在同一轮观察里同时读 recognizing 与 close.isEnabled，原子地等「识别中 且 关闭按钮禁用」出现：
        // 既避免「先读到 recognizing 再读 isEnabled」的跨读取窗口假红，也绝不允许走「识别已消失」分支当通过。
        // slow 窗口 8s（AcceptanceFixture.swift），这里 10s 轮询足够覆盖；正常路径第一轮就命中。
        let close = button("ingest-close")
        var observedRecognizingDisabled = false
        var closeEnabledWhileRecognizing = false
        let settled = waitUntil(10) {
            let stillRecognizing = recognizing.exists
            let enabled = close.isEnabled
            if stillRecognizing {
                if !enabled {
                    observedRecognizingDisabled = true
                    return true
                }
                closeEnabledWhileRecognizing = true
            }
            return false
        }
        XCTAssertTrue(settled, "Recognition state did not settle in time")
        XCTAssertFalse(closeEnabledWhileRecognizing, "close enabled while recognizing")
        if observedRecognizingDisabled {
            capture("close-disabled-during-recognition")
        } else if recognizing.exists {
            XCTFail("未能观察到「识别中且关闭按钮禁用」状态（关闭按钮在识别中仍可用）")
        } else {
            XCTFail("未能观察到「识别中且关闭按钮禁用」状态（识别可能已结束）")
        }
        // 修验收盲区：等「识别失败」真的出现（recognizing 消失、关闭按钮恢复可用）再拍这张选图截图。
        // 它排在「识别中」证据之后，走 captureEvidence 不占 5 张步骤预算，否则会被静默丢弃。
        waitForIngestSettled()
        captureEvidence("select-1-synthetic-photos")
        tap(button("识别失败"), "recognition-finished-with-error")
        // 质量经理建议（非阻塞）：识别结束后关闭按钮应恢复可用；只读状态，不引入固定 sleep。
        XCTAssertTrue(button("ingest-close").isEnabled, "识别结束后关闭按钮应恢复可用")
        tap(dialogButton("重新识别"), "retry-slow-recognition")
        tap(button("识别失败"), "second-failure")
        tap(dialogButton("放弃识别"), "abandon-after-failure")
        cleanLibrary()
    }

    func testD07CancelUnknownDestination() {
        launch("D07", "manual")
        add()
        visible(destinationButton("放进衣橱"), "choose-destination")
        tap(button("ingest-destination-cancel"), "cancel-destination")
        cleanLibrary()
        add()
        visible(destinationButton("放进衣橱"), "reopen-clean-chooser")
        tap(button("ingest-destination-cancel"), "cancel-reopened-chooser")
        cleanLibrary()
    }

    func testD08CancelLookEditorAfterSeasonAndSlotChanges() {
        launch("D08", "look")
        add()
        tap(save, "seed-look-through-ingest")
        tap(button("look-card"), "open-look")
        tap(button("编辑拆解"), "edit-breakdown", direction: .down)
        tap(seasonButton("冬"), "change-season")
        XCTAssertTrue(seasonButton("冬").isSelected)
        tap(button("＋ 添加槽位"), "add-blank-slot")
        visible(element("blank-slot"), "blank-slot-added")
        lookFields("藏青色夹克")
        chooseStyle("夹克", step: "breakdown-editor-style-options")
        // 删除校验用计数法：SwiftUI 的 .sheet 不在 XCUITest 的 app.sheets 里，无法靠作用域区分
        // 编辑器里那一行与背后详情页里被遮住的同名按钮；改数「label 以 藏青色夹克 开头的按钮」总数，
        // 删除前后应正好少 1，为空不许算通过。
        let slotQuery = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "藏青色夹克"))
        let slotsBefore = slotQuery.count
        XCTAssertGreaterThanOrEqual(slotsBefore, 1, "删除前应至少有一个匹配的槽位按钮")
        tap(button("移除槽位"), "request-remove-original-slot", direction: .down)
        tap(dialogButton("确认删除"), "remove-original-slot")
        XCTAssertTrue(waitUntil(20) { slotQuery.count == slotsBefore - 1 },
                      "删除后匹配的槽位按钮没有在 20s 内正好少 1 个")
        XCTAssertEqual(slotQuery.count, slotsBefore - 1, "删除后槽位按钮应正好少 1 个")
        // 修正证据：末槽删除（计数断言 slotsBefore-1 通过后）单独截一张，走 captureEvidence 不占步骤预算。
        captureEvidence("last-slot-removed")
        capture("old-slot-removed-in-draft")
        tap(cancelButton(), "cancel-breakdown")
        tap(button("编辑拆解"), "reopen-breakdown", direction: .down)
        XCTAssertTrue(seasonButton("春秋").isSelected)
        visible(breakdownSlot("藏青色夹克"), "old-slot-restored")
        visible(breakdownSlot("白色衬衫"), "other-slot-retained")
        XCTAssertFalse(element("blank-slot").exists)
        capture("original-season-and-slots-restored")
        tap(cancelButton(), "close-editor")
        tap(button("返回"), "back-to-library")
        visible(button("look-card"), "original-season-card")
    }

    func testD09CancelWardrobeEditorRestoresLayersStyleAndColor() {
        launch("D09", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        tap(save, "seed-item-through-ingest")
        tap(button("closet-card"), "open-item")
        tap(button("中层"), "edit-layers", direction: .down)
        XCTAssertTrue(button("中层").isSelected)
        tap(button("款式选项"), "open-style-menu")
        tap(choice("针织衫"), "change-style")
        tap(button("酒红色"), "change-color", direction: .down)
        value(field("款式"), "针织衫", direction: .up)
        value(field("色名"), "酒红色", direction: .down)
        tap(cancelButton(), "cancel-item-edit")
        tap(button("closet-card"), "reopen-item")
        checkShirt()
        XCTAssertFalse(button("中层").isSelected)
        capture("original-layer-style-color")
        tap(cancelButton(), "close-item")
        assertCards(1)
    }

    func testD10CancelThreeBatchEditorsAndDeletion() {
        launch("D10", "item")
        tap(button("衣橱"), "wardrobe")
        add(2)
        tap(save, "seed-two-items-through-ingest")
        assertCards(2)
        tap(button("多选"), "start-multiselect")
        for index in 0..<2 { tap(card(at: index), "select-\(index)") }
        visible(text("2 件"), "two-selected")
        for (label, option, name) in [("功能层", "中层", "layers"), ("颜色", "酒红色", "color")] {
            tap(button(label), "open-batch-\(name)")
            tap(button(option), "edit-batch-\(name)")
            XCTAssertTrue(button("保存").isEnabled)
            capture("changed-\(name)")
            tap(navButton("取消"), "cancel-batch-\(name)")
            visible(text("2 件"), "selection-retained-\(name)")
        }
        tap(button("版型"), "open-batch-fit")
        chooseFit("修身")
        tap(navButton("取消"), "cancel-batch-fit")
        tap(button("删除所选单品"), "ask-to-delete-two")
        visible(dialogButton("确认删除"), "delete-confirmation")
        tap(dialogButton("取消"), "cancel-delete")
        visible(text("2 件"), "both-still-selected")
        tap(cancelButton(), "leave-multiselect")
        assertCards(2)
        for index in 0..<2 {
            tap(card(at: index), "inspect-original-\(index)")
            checkShirt()
            XCTAssertFalse(button("中层").isSelected)
            capture("unchanged-item-\(index)")
            tap(navButton("取消"), "close-item-\(index)")
        }
    }

    private enum ScrollDirection { case up, down }

    private var save: XCUIElement { button("ingest-save") }
    private var cards: XCUIElementQuery { app.buttons.matching(identifier: "closet-card") }

    /// 同名按钮可能同时出现在弹层背后的页面上（例如库页与编辑拆解弹层的「冬」「内搭」），
    /// 优先取真正可点的那个，找不到再退回惰性 firstMatch（随后由 reveal 滚动/等待）。
    private func button(_ label: String) -> XCUIElement {
        let matches = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", label, label))
        guard matches.count > 1 else { return matches.firstMatch }
        for candidate in matches.allElementsBoundByIndex where isPlacedAndHittable(candidate) {
            return candidate
        }
        return matches.firstMatch
    }

    /// 文本框定位：SwiftUI 的 TextField 有内容时 label 常常为空（或变成文本内容），
    /// 占位符挂在 placeholderValue 上，所以 identifier / label / placeholderValue 三种键都认；
    /// 还找不到就按「与 <key>选项 菜单同一横行」兜底。
    private func field(_ key: String) -> XCUIElement {
        let fields = app.textFields
        if let direct = fields.allElementsBoundByIndex.first(where: {
            $0.identifier == key || $0.label == key || $0.placeholderValue == key
        }) {
            return direct
        }
        let menu = button(key + "选项")
        if menu.exists {
            let row = menu.frame
            if !row.isEmpty {
                if let byRow = fields.allElementsBoundByIndex.first(where: {
                    !$0.frame.isEmpty && abs($0.frame.midY - row.midY) < max(12, row.height)
                }) {
                    return byRow
                }
            }
        }
        return fields.matching(NSPredicate(format: "identifier == %@ OR label == %@", key, key)).firstMatch
    }
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// 统一用谓词 + firstMatch 取元素：直接用 subscript 命中多个同名元素时会抛
    /// “Multiple matching elements found”，D08 / S3 的菜单与「取消」就撞过这个坑。
    private func match(_ query: XCUIElementQuery, _ key: String) -> XCUIElement {
        query.matching(NSPredicate(format: "identifier == %@ OR label == %@", key, key)).firstMatch
    }

    private func text(_ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func toggleSwitch(_ key: String) -> XCUIElement { match(app.switches, key) }

    private func choice(_ label: String) -> XCUIElement {
        let menuItem = app.menuItems.matching(NSPredicate(format: "label == %@", label)).firstMatch
        return menuItem.exists ? menuItem : button(label)
    }

    /// 菜单项在 iOS 上可能是 menuItems 也可能是 buttons：按 label 同时盯两路，避免只用一种查询空等。
    private func waitForChoice(_ label: String, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let menuItem = app.menuItems.matching(NSPredicate(format: "label == %@", label)).firstMatch
            if menuItem.exists { return menuItem }
            let plainButton = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            if plainButton.exists { return plainButton }
            poll(0.25)
        }
        return nil
    }

    /// 让测试进程的 run loop 跑一小会儿再重试查询（不用固定 sleep 猜 UI 时间）。
    private func poll(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// firstHittable 可用的作用域。
    private enum HitScope {
        case navBars, sheets, alerts, allButtons
    }

    /// 只把「当前真实存在」的父容器展开成查询：直接对 `app.sheets.buttons` 求值，
    /// 在没有任何 Sheet 时会抛 "Failed to get matching snapshot: No matches found for first query match sequence"
    /// （S5C 的取消按钮就撞过：弹层动画还没出来就查 sheets.buttons）。
    /// `allButtons` 恒可用；`.count` 在空容器上安全返回 0，不会抛错。
    private func activeQueries(_ scopes: [HitScope]) -> [XCUIElementQuery] {
        var queries = [XCUIElementQuery]()
        for scope in scopes {
            switch scope {
            case .navBars:
                if app.navigationBars.count > 0 { queries.append(app.navigationBars.buttons) }
            case .sheets:
                if app.sheets.count > 0 { queries.append(app.sheets.buttons) }
            case .alerts:
                if app.alerts.count > 0 { queries.append(app.alerts.buttons) }
            case .allButtons:
                queries.append(app.buttons)
            }
        }
        return queries
    }

    /// 在多个作用域里找第一个「存在且可点」的同名元素。
    /// 慢机上弹层按钮常见「已存在但不可点」的中间态，同名元素也可能同时出现在多处，
    /// 先挑可点的那个，避免 tap 里干等 25s 后报 not hittable。
    private func firstHittable(_ scopes: [HitScope], _ key: String) -> XCUIElement? {
        let predicate = NSPredicate(format: "identifier == %@ OR label == %@", key, key)
        for scope in activeQueries(scopes) {
            for candidate in scope.matching(predicate).allElementsBoundByIndex where isPlacedAndHittable(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// 点开关（Toggle/Switch）：直接 tap 元素中心常常只点到标签、值不变（D04/D05 实测），
    /// 所以点开关控件本身（右侧旋钮附近），再等一小会儿让 SwiftUI 处理完。
    private func tapSwitch(_ toggle: XCUIElement, _ step: String) {
        if !isPlacedAndHittable(toggle) {
            reveal(toggle)
        }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        poll(0.4)
        capture(step)
    }

    /// 季节按钮在「库/详情」和「编辑拆解弹层」里各有一个同名按钮。
    /// 直接 firstMatch 可能命中弹层背后那个（永远不可点），这里优先取可点的那个。
    private func seasonButton(_ label: String) -> XCUIElement {
        let matches = app.buttons.matching(NSPredicate(format: "label == %@", label))
        for candidate in matches.allElementsBoundByIndex where isPlacedAndHittable(candidate) {
            return candidate
        }
        return matches.firstMatch
    }

    /// 兜底：只在 app.buttons 里找（恒可用，不查可能为空的 sheets）。
    /// 能点的优先；找不到可点的就返回惰性 firstMatch，由 tap 里的 reveal 继续等 isPlacedAndHittable，
    /// 不会拿被遮住的同名按钮当通过。
    private func fallbackButton(_ label: String) -> XCUIElement {
        if let hittable = firstHittable([.allButtons], label) {
            return hittable
        }
        return app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// 确认弹层按钮：sheets → alerts → 普通按钮，优先可点的那个；最多等 Wait.menu 让弹层出现。
    /// iOS 上 confirmationDialog 有时暴露成 sheets、有时是 alerts，慢机上弹层动画也可能晚一拍。
    /// 兜底只用 app.buttons（恒可用），不再回退到可能为空的 sheets 查询。
    private func dialogButton(_ label: String) -> XCUIElement {
        let deadline = Date().addingTimeInterval(Wait.menu)
        while Date() < deadline {
            if let button = firstHittable([.sheets, .alerts, .allButtons], label) {
                return button
            }
            poll(0.25)
        }
        return fallbackButton(label)
    }

    /// 等弹框里的按钮出现（只轮询存在性，不新增断言）：修正证据「失败弹框」在按钮可见时截图用。
    /// iOS 上 confirmationDialog 的选项有时暴露成 menuItems、有时是普通 buttons，两路都看。
    @discardableResult
    private func waitForDialogOption(_ labels: [String], timeout: TimeInterval = Wait.dialog) -> Bool {
        waitUntil(timeout) {
            labels.contains { label in
                let predicate = NSPredicate(format: "label == %@", label)
                return self.app.menuItems.matching(predicate).firstMatch.exists
                    || self.app.buttons.matching(predicate).firstMatch.exists
            }
        }
    }

    /// 导航栏按钮：优先 navigationBars 里可点的那个，其次普通按钮，避免和弹层里的同名「取消」抢匹配。
    private func navButton(_ label: String) -> XCUIElement {
        let deadline = Date().addingTimeInterval(Wait.dialog)
        while Date() < deadline {
            if let button = firstHittable([.navBars, .allButtons], label) {
                return button
            }
            poll(0.25)
        }
        return fallbackButton(label)
    }

    /// 取消按钮：navigationBars → sheets → alerts → 普通按钮，优先可点的那个。
    /// 轮询等弹层/导航栏按钮出现（最多 Wait.menu），兜底只用 app.buttons，绝不查可能为空的 sheets。
    private func cancelButton() -> XCUIElement {
        let deadline = Date().addingTimeInterval(Wait.menu)
        while Date() < deadline {
            if let button = firstHittable([.navBars, .sheets, .alerts, .allButtons], "取消") {
                return button
            }
            poll(0.25)
        }
        return fallbackButton("取消")
    }

    /// 去向按钮与保存按钮文案相同（保存按钮的 identifier 是 ingest-save），按 identifier 排除后取唯一去向按钮。
    private func destinationButton(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", label, "ingest-save")).firstMatch
    }

    /// 衣橱卡片按序号取，先等数量到齐，避免元素树还没刷新就按下标取到空。
    private func card(at index: Int) -> XCUIElement {
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.cards.count > index }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: Wait.cards), .completed,
                       "Expected at least \(index + 1) wardrobe cards, got \(cards.count)")
        return cards.element(boundBy: index)
    }

    /// 灵感卡片按序号取，同样先等数量。
    private func lookCard(at index: Int) -> XCUIElement {
        let looks = app.buttons.matching(identifier: "look-card")
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in looks.count > index }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: Wait.cards), .completed,
                       "Expected at least \(index + 1) look cards, got \(looks.count)")
        return looks.element(boundBy: index)
    }

    private func launch(_ name: String, _ scenario: String) {
        path = name
        step = 0
        captured = []
        app.launchArguments = ["--ootd-ui-acceptance", scenario, "-AppleLanguages", "(zh-Hans)"]
        // 真实测试图目录缺失会回退条纹占位图（尺寸不同），这里先直接报红，避免回退后报出难懂的像素断言失败。
        XCTAssertFalse(Self.fixturesDirectory.isEmpty, "fixtures 目录缺失（ios/OOTDUITests/Fixtures），已回退条纹占位图")
        app.launchEnvironment["OOTD_ACCEPTANCE_FIXTURES"] = Self.fixturesDirectory
        app.launch()
        cachedWindowFrame = app.windows.firstMatch.frame
        visible(text("本季暂无灵感"), "isolated-launch")
        assertTemporaryFilesCleared()
    }

    /// `deferSelectCapture`：D06 需要先观察「识别中」，选图截图留到「识别失败」出现后由用例补拍
    /// （captureEvidence("select-N-synthetic-photos")），这里只点、不占步骤预算。
    private func add(_ count: Int = 1, deferSelectCapture: Bool = false) {
        let menus = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "add-photos-menu"))
        let menu = menus.firstMatch
        guard menu.waitForExistence(timeout: Wait.ingest) else {
            captureInteractionFailure(menu, reason: "add-menu-unavailable")
            XCTFail("Add Photos menu not found, matches=\(menus.count)")
            return
        }

        capture("add-menu-ready")
        let title = "测试图片 \(count)"
        // 这个 + 菜单在自定义底部栏里：SwiftUI 下 isHittable 常常是 false（被 overlay 挡住），
        // 但窗口归一化坐标点击能稳定打开它，所以直接走坐标点击，打不开再重试一次。
        tapAddMenu(menu)
        if waitForChoice(title, timeout: Wait.menu) == nil {
            tapAddMenu(menu)
        }
        guard waitForChoice(title, timeout: Wait.menu) != nil else {
            captureInteractionFailure(menu, reason: "menu-did-not-open")
            XCTFail("Add Photos menu did not show \(title)")
            return
        }
        let option = choice(title)
        visible(option, "photo-source-menu-open")
        tap(option, "select-\(count)-synthetic-photos",
            captureAfter: deferSelectCapture ? .deferred : .afterIngestSettled)
        let close = element("ingest-close")
        if !close.waitForExistence(timeout: Wait.ingest) {
            captureInteractionFailure(close, reason: "upload-did-not-open")
            XCTFail("Selecting synthetic photos did not open the upload sheet")
        }
    }

    /// 用窗口归一化坐标点 + 菜单（实测比原生 tap 可靠）；frame 不可用时退回原生 tap。
    private func tapAddMenu(_ menu: XCUIElement) {
        let window = app.windows.firstMatch
        let menuFrame = menu.frame
        let windowFrame = window.exists ? window.frame : .zero
        if !menuFrame.isEmpty, !windowFrame.isEmpty, windowFrame.contains(menuFrame) {
            let offset = CGVector(dx: (menuFrame.midX - windowFrame.minX) / windowFrame.width,
                                  dy: (menuFrame.midY - windowFrame.minY) / windowFrame.height)
            window.coordinate(withNormalizedOffset: offset).tap()
        } else if menu.exists {
            menu.tap()
        }
        poll(0.3)
    }

    /// 关键步骤截图：同一 label 只截一次，且每条用例最多 captureBudget 张。
    /// 改前每次交互（tap 前后、reveal 每次滚动尝试）都截图，慢机上截图本身就是主要耗时来源。
    private func capture(_ label: String) {
        guard !captured.contains(label), captured.count < captureBudget else { return }
        attachScreenshot(label)
    }

    /// 失败诊断截图：不受预算限制，保证 not-hittable / 断言失败时一定有现场。
    private func forceCapture(_ label: String) {
        guard !captured.contains(label) else { return }
        attachScreenshot(label)
    }

    /// 修正证据截图（失败弹框 / 末槽删除 / 风格建议 / 列表刷新 / 识别完成后的选图）：不占每条用例 5 张的步骤预算。
    /// 步骤预算只覆盖开头几步，这些证据点都排在第五条之后，走预算会被静默丢弃——上一轮验收截图正是因此整批漏拍。
    /// 走这里保证一定落盘（同一 label 仍只截一次），不改变任何断言。
    private func captureEvidence(_ label: String) {
        guard !captured.contains(label) else { return }
        attachScreenshot(label)
    }

    private func attachScreenshot(_ label: String) {
        captured.insert(label)
        step += 1
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "\(path)-\(String(format: "%03d", step))-\(label)"
        attachment.lifetime = .keepAlways
        add(attachment)
        assertAppForeground(label)
    }

    /// App 崩溃/被终止时在这里暴露：先给 5s 让 app 回到前台（系统弹层、转场等瞬态），
    /// 仍不在前台就记录 app.state 与现场，再照旧断言失败（不吞掉退出问题）。
    private func assertAppForeground(_ label: String) {
        let foreground = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.state == .runningForeground
        }, object: nil)
        let result = XCTWaiter.wait(for: [foreground], timeout: Wait.foreground)
        if result != .completed {
            let state = "app.state=\(app.state.rawValue) label=\(label)"
            let details = XCTAttachment(string: state)
            details.name = "\(path)-app-not-foreground-\(label)"
            details.lifetime = .keepAlways
            add(details)
            print("OOTD app not foreground: \(state)")
        }
        XCTAssertEqual(result, .completed,
                       "\(path) / \(label): App exited or lost foreground (state=\(app.state.rawValue))")
    }

    /// 目标元素是否「已经摆好、中心在窗口里、并且可点」。
    /// 先看 frame 再看 isHittable：元素还在滚动容器可视区外时 frame 为空或中心在窗口外，
    /// 直接读 isHittable 会让 XCUITest 抛 "Activation point invalid and no suggested hit points"（S3 的 外层 就是这样炸的）。
    private func isPlacedAndHittable(_ target: XCUIElement) -> Bool {
        guard target.exists else { return false }
        let frame = target.frame
        guard !frame.isEmpty, frame.width > 1, frame.height > 1 else { return false }
        let window = cachedWindowFrame.isEmpty ? app.windows.firstMatch.frame : cachedWindowFrame
        guard !window.isEmpty, window.intersects(frame) else { return false }
        guard window.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        return target.isHittable
    }

    /// 轮询等某个条件成立（不用固定 sleep 猜时间）。
    @discardableResult
    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            poll(0.2)
        }
        return condition()
    }

    /// 选完照片后等「识别中」真的结束、表单（或失败 / 选去向态）出现。
    /// 上一轮验收的 8 张选图截图拍在「关闭＋转圈」的识别中画面，证明不了修正，所以这里必须先等。
    /// 只轮询状态、不加新断言：25s 内没等到就照旧由调用方 capture 当时的画面，
    /// 并附一条诊断说明等到了什么状态；超时只记录、不判红，保持原有断言集合不变。
    @discardableResult
    private func waitForIngestSettled() -> Bool {
        let recognizing = element("recognizing")
        let close = button("ingest-close")
        let saveButton = button("ingest-save")
        let failure = button("识别失败")
        let chooser = destinationButton("放进衣橱")
        let splitRetry = button("重试识别")
        var consecutive = 0
        let settled = waitUntil(Wait.ingestSettled) {
            // 识别中一定不算稳定；弹层还没真正摆好（关闭按钮不可点）也不算。
            guard !recognizing.exists, close.exists, close.isEnabled,
                  self.isPlacedAndHittable(close) else {
                consecutive = 0
                return false
            }
            // 识别结束的证据：表单可提交 / 识别失败 / 手动选去向 / 拆分重试，任一出现才算稳定。
            let formReady = saveButton.exists && saveButton.isEnabled
            guard formReady || failure.exists || chooser.exists || splitRetry.exists else {
                consecutive = 0
                return false
            }
            // 连续两轮都稳定才放行：给刚出现的表单/图片一点渲染时间（仍是轮询，不是固定 sleep）。
            consecutive += 1
            return consecutive >= 2
        }
        if settled { return true }
        let state = """
        ingest 未在 \(Int(Wait.ingestSettled))s 内稳定：recognizing=\(recognizing.exists)
        close: exists=\(close.exists) enabled=\(close.isEnabled) placedHittable=\(isPlacedAndHittable(close))
        save: exists=\(saveButton.exists) enabled=\(saveButton.isEnabled)
        failure=\(failure.exists) chooser=\(chooser.exists) splitRetry=\(splitRetry.exists)
        """
        let details = XCTAttachment(string: state)
        details.name = "\(path)-ingest-not-settled"
        details.lifetime = .keepAlways
        add(details)
        print("[ACCEPTANCE-SETTLE] \(path) 超时未稳定：\(state)")
        return false
    }

    private func reveal(_ target: XCUIElement, direction: ScrollDirection? = nil) {
        if isPlacedAndHittable(target) { return }
        if let direction {
            for attempt in 0..<12 {
                // 在滚动容器自身上用系统 swipe：滑动发生在滚动视图内部，起点不会贴到屏幕边缘，
                // 既不会被系统识别成「下拉通知中心 / 上滑回主屏」，也比视图内按压拖拽更可靠。
                // 没有滚动视图时退回目标元素自身的 swipe。
                let scrollView = app.scrollViews.firstMatch
                let scroller = scrollView.exists ? scrollView : target
                XCTAssertTrue(scroller.exists, "Scrollable view missing for \(target)")
                if !scroller.exists { break }
                // 前 6 次朝目标方向滑，后 6 次反向找回（避免一次滑过头）。
                let scrollDown = (direction == .down) == (attempt < 6)
                if scrollDown {
                    scroller.swipeUp()
                } else {
                    scroller.swipeDown()
                }
                if waitUntil(Wait.scrollStep, { self.isPlacedAndHittable(target) }) { return }
            }
        }
        if waitUntil(Wait.reveal, { self.isPlacedAndHittable(target) }) { return }
        if target.exists && target.label == "外层" {
            // S3 证据：把全 App 所有「外层」按钮的 frame 打出来，判断是不是命中了未布局的同名按钮。
            let matches = app.buttons.matching(NSPredicate(format: "label == %@", "外层"))
            let frames = matches.allElementsBoundByIndex.map {
                "id=\($0.identifier) frame=\($0.frame) placedHittable=\(isPlacedAndHittable($0))"
            }
            print("[S3-OUTER-FRAMES] count=\(frames.count) :: \(frames.joined(separator: " ;; "))")
        }
        captureInteractionFailure(target, reason: "not-hittable")
        XCTFail("Not hittable: \(target)")
    }

    /// 点击后何时截图：立即拍（旧行为）/ 等「识别中」结束、表单出现再拍 / 交给用例稍后补拍。
    private enum CaptureAfterTap {
        case immediately, afterIngestSettled, deferred
    }

    private func tap(_ target: XCUIElement, _ label: String, direction: ScrollDirection? = nil,
                     toast: String? = nil, captureAfter: CaptureAfterTap = .immediately) {
        reveal(target, direction: direction)
        if !target.isEnabled {
            captureInteractionFailure(target, reason: "disabled")
            XCTFail("Disabled: \(target)")
            return
        }
        target.tap()
        switch captureAfter {
        case .immediately:
            break
        case .afterIngestSettled:
            // 修验收盲区：选图这张必须在识别结束、表单出现后再拍（旧行为是点完立刻拍，拍到的是「关闭＋转圈」）。
            waitForIngestSettled()
        case .deferred:
            break
        }
        if let toast {
            assertToast(toast)
        }
        if case .deferred = captureAfter { return }
        capture(label)
    }

    /// 完成提示（toast）：先等残留弹层收起（慢机上上一层 sheet 动画没结束会盖住 toast），
    /// 再等 15s；失败时把当前可见文案与弹层数量一起打印出来，方便从 acceptance-ui-failures.txt 里定位。
    private func assertToast(_ message: String) {
        let toast = app.staticTexts.matching(NSPredicate(format: "label == %@", message)).firstMatch
        // 提示只显示约 1.8s（Catalog.swift 的 notify 走根视图 overlay），点保存后必须立刻短间隔轮询；
        // 不能先等 `app.sheets.count == 0`（SwiftUI sheet 不计入 app.sheets，是纯白等，等回来提示已经消失）。
        let started = Date()
        var found = false
        while Date().timeIntervalSince(started) < Wait.toast {
            if toast.exists {
                found = true
                break
            }
            poll(0.2)
        }
        let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
        print("[S4-TOAST] message=\(message) elapsed=\(elapsed)s found=\(found)")
        if found { return }
        let visible = app.staticTexts.allElementsBoundByIndex.map(\.label).prefix(20).joined(separator: " | ")
        let diagnostic = "missing toast: \(message)\nsheets=\(app.sheets.count) alerts=\(app.alerts.count)\nvisible static texts: \(visible)"
        forceCapture("missing-toast")
        let details = XCTAttachment(string: diagnostic)
        details.name = "\(path)-missing-toast-diagnostic"
        details.lifetime = .keepAlways
        add(details)
        print(diagnostic)
        XCTFail("Missing completion toast: \(message)")
    }

    private func captureInteractionFailure(_ target: XCUIElement, reason: String) {
        forceCapture(reason)
        let state = target.exists
            ? "type=\(target.elementType) identifier=\(target.identifier) label=\(target.label) "
                + "frame=\(target.frame) enabled=\(target.isEnabled) placedHittable=\(isPlacedAndHittable(target))"
            : "No matching accessible element"
        // 把无障碍树直接打到 stdout：下一次 gh 日志里就能读到元素真实类型/label，不用再解析 xcresult。
        let appTree = app.debugDescription.split(separator: "\n", omittingEmptySubsequences: false)
        let appTreeExcerpt = appTree.prefix(400).joined(separator: "\n")
        let dump = """
        [ACCEPTANCE-DUMP] \(path) / \(reason)
        --- target --- \(state)
        \(target.debugDescription)
        --- app tree (first 400 lines of \(appTree.count)) ---
        \(appTreeExcerpt)
        """
        print(dump)
        let details = XCTAttachment(string: "\(state)\n\(target.debugDescription)\n\(app.debugDescription)")
        details.name = "\(path)-\(reason)-accessibility"
        details.lifetime = .keepAlways
        add(details)
    }

    private func visible(_ target: XCUIElement, _ label: String, direction: ScrollDirection? = nil) {
        reveal(target, direction: direction)
        capture(label)
    }

    private func gone(_ target: XCUIElement, _ label: String) {
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !target.exists }, object: nil)
        let result = XCTWaiter.wait(for: [dismissed], timeout: Wait.gone)
        if result != .completed {
            // 超时说明树里还有同名元素：把目标与整棵树打到 stdout/附件，方便判断是不是命中了别的层里的同名节点。
            captureInteractionFailure(target, reason: "still-present")
        }
        XCTAssertEqual(result, .completed, "Still present: \(target)")
        capture(label)
    }

    private func value(_ target: XCUIElement, _ expected: String, direction: ScrollDirection? = nil) {
        reveal(target, direction: direction)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            target.exists && (target.value as? String) == expected
        }, object: nil)
        let result = XCTWaiter.wait(for: [changed], timeout: Wait.value)
        if result != .completed {
            captureInteractionFailure(target, reason: "value-mismatch")
        }
        XCTAssertEqual(result, .completed,
                       "Expected \(expected) for \(target), got \(String(describing: target.value))")
        capture("verified-value")
    }

    private func discard() {
        tap(button("ingest-close"), "ask-to-discard")
        tap(dialogButton("放弃"), "confirm-discard")
        gone(button("ingest-close"), "ingest-dismissed")
    }

    private func assertTemporaryFilesCleared() {
        value(element("acceptance-temp-files"), "tmp:0")
    }

    private func cleanLibrary() {
        visible(text("本季暂无灵感"), "no-look-saved")
        XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 0)
        assertTemporaryFilesCleared()
    }

    private func cleanCloset() {
        visible(text("暂无单品"), "no-item-saved")
        XCTAssertEqual(cards.count, 0)
        assertTemporaryFilesCleared()
    }

    private func assertCards(_ count: Int) {
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.cards.count == count }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: Wait.cards), .completed,
                       "Expected \(count) wardrobe cards, got \(cards.count)")
        capture("verified-\(count)-cards")
    }

    /// 开关状态：点一下后按谓词等 value 变成期望值（慢机上状态刷新明显晚于点击）。
    /// 超时就把当前所有 ingest-enabled-* 的 value 打到日志/附件里，再照旧断言失败。
    private func setSwitch(_ toggle: XCUIElement, to expected: String, _ step: String, direction: ScrollDirection? = nil) {
        reveal(toggle, direction: direction)
        let before = String(describing: toggle.value)
        tapSwitch(toggle, step)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (toggle.value as? String) == expected
        }, object: nil)
        let result = XCTWaiter.wait(for: [changed], timeout: Wait.switchValue)
        let after = String(describing: toggle.value)
        // 判定实验证据：点前/点后 value 直接打到 stdout（D04 要求 before=1 after=0）。
        print("[D04-VALUE] identifier=\(toggle.identifier) before=\(before) after=\(after) expected=\(expected) changed=\(result == .completed)")
        if result == .completed {
            capture(step)
            return
        }
        let listed = ingestSwitchValues()
        let diagnostic = "switch \(toggle.identifier) expected=\(expected) "
            + "actual=\(String(describing: toggle.value))\n\(listed)"
        forceCapture("switch-state-mismatch")
        let details = XCTAttachment(string: diagnostic)
        details.name = "\(path)-switch-diagnostic"
        details.lifetime = .keepAlways
        add(details)
        print(diagnostic)
        XCTAssertEqual(toggle.value as? String, expected, "\(step): 开关值不对（\(listed)）")
    }

    private func ingestSwitchValues() -> String {
        let switches = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ingest-enabled-"))
        let listed = switches.allElementsBoundByIndex.map { "\($0.identifier)=\(String(describing: $0.value))" }
        return "ingest-enabled switches: " + (listed.isEmpty ? "(none)" : listed.joined(separator: ", "))
    }

    private func lookFields(_ title: String, draft: Int? = nil) {
        if let draft {
            tap(element("draft-\(draft)-\(title)"), "expand-look-slot", direction: .down)
        } else {
            // 拆解编辑器：DisclosureGroup 暴露出来的可点元素是 Button（label 以槽位标题开头，如「藏青色夹克, 缺失」），
            // 包在里面的同名 StaticText 永远 not hittable，所以要按 Button 找。
            tap(breakdownSlot(title), "expand-look-slot", direction: .down)
        }
    }

    /// 拆解编辑器里的槽位行：按 label 前缀匹配 DisclosureGroup 的 Button（优先可点的那个）。
    /// 注意：SwiftUI 的 .sheet 不在 `app.sheets` 里，不能靠 sheets 作用域区分编辑器与背后的详情页；
    /// 这里用全 App 查询 + 可点优先（背后的同名按钮被 sheet 遮住、不可点），删除校验改用计数法。
    private func breakdownSlot(_ title: String) -> XCUIElement {
        let matches = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title))
        for candidate in matches.allElementsBoundByIndex where isPlacedAndHittable(candidate) {
            return candidate
        }
        return matches.firstMatch
    }

    private func chooseStyle(_ name: String, step: String) {
        tap(button("款式选项"), step, direction: .down)
        tap(choice(name), "choose-style")
        value(field("款式"), name)
    }

    private func chooseFit(_ name: String) {
        tap(button("版型选项"), "open-fit-options", direction: .down)
        tap(choice(name), "select-fit")
        value(field("版型"), name)
    }

    private func checkShirt() {
        value(field("款式"), "衬衫", direction: .down)
        value(field("版型"), "常规", direction: .down)
        value(field("色名"), "白色", direction: .down)
        visible(button("内搭"), "layer-visible", direction: .up)
        XCTAssertTrue(button("内搭").isSelected)
        capture("inner-layer-prefilled")
    }

    private func split() {
        let toggle = toggleSwitch("拆多件")
        reveal(toggle)
        tapSwitch(toggle, "enable-split")
        if confirmSplitIfPossible() { return }
        // 不再点第二次：如果第一次其实已点中，第二次会把刚弹出的确认面板关掉（质量经理明确要求删掉重试）。
        let open = app.sheets.count > 0 || app.alerts.count > 0
        forceCapture("split-dialog-state")
        let details = XCTAttachment(string: "拆多件确认弹层未出现或按钮不可点：sheets=\(app.sheets.count) alerts=\(app.alerts.count)")
        details.name = "\(path)-split-dialog-diagnostic"
        details.lifetime = .keepAlways
        add(details)
        if open {
            // 弹层在但按钮不可点：按当前真实存在的弹层类型安全取元素（避免空 sheets 查询抛错），
            // 让 tap 走 25s reveal 并记录 accessibility dump。
            let scoped = app.sheets.count > 0
                ? app.sheets.buttons.matching(NSPredicate(format: "label == %@", "拆多件")).firstMatch
                : app.alerts.buttons.matching(NSPredicate(format: "label == %@", "拆多件")).firstMatch
            tap(scoped, "confirm-split")
        } else {
            XCTFail("拆多件确认弹层没有出现（sheets=\(app.sheets.count) alerts=\(app.alerts.count)）")
        }
    }

    /// 等弹层里的确认按钮真正可点（sheets/alerts 优先），最多等 25s。
    private func confirmSplitIfPossible() -> Bool {
        let deadline = Date().addingTimeInterval(Wait.menu)
        while Date() < deadline {
            if let button = firstHittable([.sheets, .alerts], "拆多件") {
                tap(button, "confirm-split")
                return true
            }
            poll(0.25)
        }
        return false
    }

    private func selectSecondCrop() {
        tap(element("crop-picker"), "open-crop-picker", direction: .up)
        tap(choice("牛仔蓝牛仔裤"), "choose-second-crop")
        value(field("款式"), "牛仔裤", direction: .down)
    }

    private func addAndRemoveCrop() {
        tap(button("添加框"), "add-blank-crop", direction: .up)
        XCTAssertFalse(save.isEnabled)
        capture("blank-crop-disables-save")
        tap(button("移除框"), "request-crop-removal")
        tap(dialogButton("确认删除"), "confirm-crop-removal")
        XCTAssertTrue(save.isEnabled)
        capture("crop-removal-restores-save")
    }

    private func dragCrop(_ id: String, dx: CGFloat, dy: CGFloat) {
        let handle = element(id)
        reveal(handle, direction: .up)
        let start = handle.frame
        let center = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // 慢机上 0.1s 按压 + 8~12pt 位移常被识别成轻点：改成 0.5s 按压 + 24pt 位移。
        let shift = CGVector(dx: dx == 0 ? 0 : (dx > 0 ? 24 : -24),
                             dy: dy == 0 ? 0 : (dy > 0 ? 24 : -24))
        center.press(forDuration: 0.5, thenDragTo: center.withOffset(shift))
        // 拖拽后 SwiftUI 状态更新是异步的：先用谓词等 frame 真的变化（5s），再断言位移与画布边界。
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(handle.frame.midX - start.midX) + abs(handle.frame.midY - start.midY) > 2
        }, object: nil)
        let result = XCTWaiter.wait(for: [moved], timeout: Wait.frameChange)
        capture("drag-\(id)")
        XCTAssertEqual(result, .completed, "Crop handle \(id) did not move after drag")
        let frame = element("crop-canvas").frame
        XCTAssertTrue(frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: handle.frame.midX, y: handle.frame.midY)))
        capture("crop-handle-moved-within-image")
    }

    private func zoom(_ source: XCUIElement, pixels: String, direction: ScrollDirection? = nil) {
        tap(source, "open-original-viewer", direction: direction)
        let image = element("zoom-image")
        value(image, pixels + "@1.00")
        capture("before-pinch")
        // 慢机上 pinch 常不生效：先确认 app 在前台、图片可点，再用更慢的速度捏合；
        // 不能再点图片（B7 起单击会直接关闭大图）。最多重试 2 次（间隔 0.5s），
        // 每次 15s 等缩放值变大；仍不生效则记录现场并判红。
        var enlarged = false
        for attempt in 0..<3 {
            assertAppForeground("pinch-\(attempt)")
            if isPlacedAndHittable(image) {
                image.pinch(withScale: 2, velocity: 0.3)
            }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let scale = (image.value as? String)?.split(separator: "@").last.flatMap { Double($0) } ?? 0
                return scale > 1.25
            }, object: nil)
            if XCTWaiter.wait(for: [changed], timeout: Wait.pinch) == .completed {
                enlarged = true
                break
            }
            poll(0.5)
        }
        if !enlarged {
            let state = "zoom-image value=\(String(describing: image.value)) hittable=\(isPlacedAndHittable(image)) "
                + "app.state=\(app.state.rawValue)"
            forceCapture("pinch-did-not-enlarge")
            let details = XCTAttachment(string: state)
            details.name = "\(path)-pinch-diagnostic"
            details.lifetime = .keepAlways
            add(details)
            print("Pinch did not enlarge the image: \(state)")
        }
        XCTAssertTrue(enlarged, "Pinch did not enlarge the image (3 attempts)")
        capture("zoom-scale-increased")
        let center = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: 34, dy: 44)))
        tap(button("关闭大图"), "close-original")
        gone(image, "original-viewer-dismissed")
    }

    private func assertStyles(_ expected: [String], known: Set<String>, step: String) {
        let predicate = NSPredicate(format: "label IN %@", Array(known))
        let menuLabels = app.menuItems.matching(predicate).allElementsBoundByIndex.map(\.label)
        let labels = menuLabels.isEmpty
            ? app.buttons.matching(predicate).allElementsBoundByIndex.map(\.label)
            : menuLabels
        XCTAssertEqual(labels.sorted(), expected.sorted(), "Missing, duplicated, or misplaced style suggestions")
        capture(step)
    }

    private func assertStripeDetail(in image: XCUIElement, step: String) {
        // 整屏截屏采样在虚拟显示上很贵：轮询 0.1s → 0.5s、超时 10s → 20s。
        let deadline = Date().addingTimeInterval(Wait.stripe)
        var detailed = false
        while Date() < deadline {
            if hasStripeDetail(in: image.frame) {
                detailed = true
                break
            }
            poll(0.5)
        }
        XCTAssertTrue(detailed, "Expected visible detail in the rendered fixture image")
        capture(step)
    }

    /// 原来的条纹占位图靠数黑/白跳变来证明「图真的渲染出来了」；换成真实测试图后没有再条纹，
    /// 改成在卡片/详情图区域采一条 16px 宽的竖带，统计亮度标准差：真实画面细节充足（标准差通常 30+），
    /// 纯色/空白/未渲染则接近 0。保留「图确实渲染且有细节」的原意，对占位条纹图同样成立。
    private func hasStripeDetail(in frame: CGRect) -> Bool {
        guard let screen = XCUIScreen.main.screenshot().image.cgImage, frame.height > 80 else { return false }
        let window = app.windows.firstMatch.frame
        guard window.width > 0 else { return false }
        let scale = CGFloat(screen.width) / window.width
        let x0 = max(0, Int(((frame.midX - 8) * scale).rounded()))
        let y0 = max(0, Int(((frame.minY + 12) * scale).rounded()))
        let bandWidth = max(1, min(Int((16 * scale).rounded()), Int(screen.width) - x0))
        let bandHeight = max(1, min(Int(((frame.height - 45) * scale).rounded()), Int(screen.height) - y0))
        guard bandWidth > 0, bandHeight > 0 else { return false }
        let strip = CGRect(x: x0, y: y0, width: bandWidth, height: bandHeight)
        guard let stripe = screen.cropping(to: strip) else { return false }
        var samples = [UInt8](repeating: 0, count: bandWidth * bandHeight)
        return samples.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: bandWidth, height: bandHeight,
                                          bitsPerComponent: 8, bytesPerRow: bandWidth,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(stripe, in: CGRect(x: 0, y: 0, width: bandWidth, height: bandHeight))
            let pixels = buffer.bindMemory(to: UInt8.self)
            var sum = 0.0
            var sumSquares = 0.0
            for index in 0..<pixels.count {
                let value = Double(pixels[index])
                sum += value
                sumSquares += value * value
            }
            let count = Double(max(1, pixels.count))
            let mean = sum / count
            let variance = max(0, sumSquares / count - mean * mean)
            return variance.squareRoot() >= 12
        }
    }
}
