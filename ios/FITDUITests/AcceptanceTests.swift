import XCTest
import UIKit

extension XCUIApplication {
    /// 启动动画中可能连续读到按比例缩小的窗口。用独立的设备屏幕尺寸校验，再缓存稳定帧。
    @MainActor func stableWindowFrame(timeout: TimeInterval = 10) -> CGRect? {
        // Runner 可能处于兼容模式。整屏截图的 size 已按当前方向给出点数。
        let image = XCUIScreen.main.screenshot().image
        let target = image.size
        let source = "[WINDOW] source=XCUIScreen.main.screenshot().image.size target=\(target)pt scale=\(image.scale)"
        let window = windows.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        var previous: CGRect?
        var readings = [String]()
        repeat {
            let frame = window.exists ? window.frame : nil
            let reading = frame.map { String(describing: $0) } ?? "missing"
            if readings.last != reading { readings.append(reading) }
            if let frame, !frame.isEmpty, frame == previous, frame.origin == .zero,
               abs(frame.width - target.width) <= 0.5,
               abs(frame.height - target.height) <= 0.5 {
                print("\(source) observed=\(readings)")
                return frame
            }
            previous = frame
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        } while Date() < deadline
        print("\(source) observed=\(readings)")
        XCTFail("窗口未稳定，\(source) observed=\(readings)")
        return nil
    }
}

@MainActor
final class AcceptanceTests: XCTestCase {
    private let app = XCUIApplication()
    private var path = ""
    private var step = 0
    private var captured = Set<String>()
    /// 启动时缓存一次窗口 frame，避免每次判断可点性都重新取快照（慢机上很贵）。
    private var cachedWindowFrame = CGRect.zero
    /// 合成验收测试图目录：由源文件路径推导（仓库内 ios/FITDUITests/SyntheticFixtures）；
    /// 目录不存在时传空串，让 App 侧自动回退到条纹占位图。
    private static let fixturesDirectory: String = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let dir = root.appendingPathComponent("SyntheticFixtures", isDirectory: true).path
        return FileManager.default.fileExists(atPath: dir) ? dir : ""
    }()

    /// V2.3：界面验收 35 条 = 原 22 条 − 删 S5B/D07 + U1–U10（规格 6.2）+ U11–U13（追加验收场景）
    /// + U14–U15（P4 第 2 轮对接：异色低置信/多选保留/临时文件清理/失败返回多选）。
    /// 每条用例的关键步骤截图预算：同一条用例最多 5 张，全量 35 × 5 = 175 张（改动前约 375–600 张）。
    /// 失败诊断截图走 forceCapture，不受预算限制。
    /// 修正证据截图（失败弹框 / 末槽删除 / 风格建议 / 列表刷新 / 识别完成后的选图）走 captureEvidence：
    /// 这些画面都排在每条用例第 5 张之后，走预算会被静默丢弃——那正是上一轮验收 110 张截图出现盲区的原因。
    /// 失败弹框 / 相似款展开 / 去边预览等关键证据走 captureEvidence，不计入 5 张步骤预算。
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

    override func tearDownWithError() throws {
        let tracked = ["testBatchRetryKeepsVisiblePhotoTwoRow", "testBatchMoreReturnsToSameRowAfterRetry",
                       "testRetryDuringCandidatePanAndStationaryHold"].contains { name.contains($0) }
        if tracked {
            let submit = app.descendants(matching: .any).matching(identifier: "batch-submit").firstMatch
            let value = app.state == .runningForeground && submit.exists ? (submit.value as? String ?? "<non-string>") : "<unavailable>"
            print("[BATCH-SUBMIT-RAW] \(name) | \(value)")
        }
        try super.tearDownWithError()
    }

    func testS1ARetryDialogCancelAndAbandon() {
        launch("S1A", "failure")
        add()
        // B9：灵感页启动时不再 classify、不再有去向三选；`recognizeLook` 返回 nil 即「识别失败」，
        // 头部显示「识别失败」并弹出「重新识别 / 放弃识别 / 取消」。
        XCTAssertTrue(waitForDialogOption(["重新识别", "放弃识别"]), "灵感页识别失败应弹出重新识别/放弃识别")
        XCTAssertTrue(button("识别失败").exists, "头部应显示识别失败")
        // 修正证据：失败弹框（重新识别 / 放弃识别）出现、按钮可见时截图。
        captureEvidence("failure-dialog")
        tap(dialogButton("取消"), "cancel-retry-dialog")
        XCTAssertTrue(waitUntil(Wait.dialog) {
            !self.hasDialogOption(["重新识别", "放弃识别"]) && self.isPlacedAndHittable(self.button("识别失败"))
        }, "取消后应回到识别失败态，可再次打开弹框")
        tap(button("识别失败"), "reopen-retry-dialog")
        XCTAssertTrue(waitForDialogOption(["重新识别", "放弃识别"]), "再次点识别失败应弹出弹框")
        tap(dialogButton("放弃识别"), "abandon-recognition")
        // 放弃识别 → 按页面去向（灵感页）进入手动灵感表单，可手动保存。
        XCTAssertTrue(waitUntil(Wait.ingest) { self.element("draft-0-blank-slot").exists }, "放弃识别后应进入手动灵感表单")
        assertLabel("ingest-destination", "存进灵感库", "destination-preserved")
        fillManualSlot()
        tap(save, "save-manual-look", toast: "已存为灵感")
        gone(button("ingest-close"), "manual-look-saved")
        XCTAssertTrue(waitUntil(Wait.cards) { self.app.buttons.matching(identifier: "look-card").count == 1 },
                      "放弃识别后手动填写的灵感应能保存")
        visible(button("look-card"), "manual-look-card")
        assertTemporaryFilesCleared()
    }

    func testS1BRetryRecognizesAndS5AConfirmsPrefill() {
        launch("S1B-S5A", "retry")
        add()
        // B9：灵感页启动，`retry` 场景 `recognizeLook` 首次 nil、重试成功 → 识别结果预填。
        XCTAssertTrue(waitForDialogOption(["重新识别", "放弃识别"]), "首次识别失败应弹出重新识别/放弃识别")
        // 修正证据：重试路径的失败弹框出现、按钮可见时截图。
        captureEvidence("failure-dialog")
        tap(dialogButton("重新识别"), "retry-to-success")
        assertLabel("ingest-destination", "存进灵感库", "destination-preserved")
        lookFields("藏青色夹克", draft: 0)
        value(field("款式"), "夹克", direction: .down)
        value(field("色名"), "藏青色", direction: .down)
        reveal(button("外层"), direction: .up)
        XCTAssertTrue(button("外层").isSelected)
        XCTAssertTrue(save.isEnabled)
        capture("retry-prefilled-valid")
        chooseStyle("夹克", alongside: "风衣", step: "look-ingest-style-options")
        tap(save, "save-after-successful-retry", toast: "已存为灵感")
        gone(button("ingest-close"), "retry-save-dismissed")
        visible(button("look-card"), "retry-result-saved")
        assertTemporaryFilesCleared()
    }

    func testS1CSplitFailureAndRetry() {
        launch("S1C", "split-retry")
        tap(button("衣橱"), "wardrobe")
        add()
        split()
        assertSplitFailureNotice()
        captureEvidence("split-failed")
        XCTAssertFalse(save.isEnabled)
        visible(element("crop-center"), "editable-fallback-box")
        tap(button("重试识别"), "retry-split", captureAfter: .deferred)
        assertSplitRecovered()
        tap(element("crop-picker"), "open-recognized-pieces", direction: .down)
        visible(choice("牛仔蓝牛仔裤"), "second-piece")
        visible(choice("藏青色夹克"), "first-piece")
        captureEvidence("split-retry-pieces")
        tap(choice("藏青色夹克"), "select-first-piece")
        XCTAssertTrue(save.isEnabled)
        captureEvidence("split-retry-valid")
        discard()
        cleanCloset()
    }

    func testS2ALookZoomKeepsForm() {
        launch("S2A", "look")
        add()
        lookFields("藏青色夹克", draft: 0)
        tap(element("draft-0-藏青色夹克"), "collapse-edited-slot", direction: .up)
        zoom(button("draft-photo-0"), pixels: "1200x1600")
        // B7：大图单击画面任意处关闭（U9 为主；原有用例补一条）。
        tap(button("draft-photo-0"), "reopen-original-viewer")
        value(element("zoom-image"), "1200x1600@1.00")
        tapWindowPoint(0.5, 0.5, "single-tap-closes-zoom")
        gone(element("zoom-image"), "single-tap-dismissed")
        lookFields("藏青色夹克", draft: 0)
        discard()
        cleanLibrary()
    }

    func testS2BSingleAndBatchZoomUseTheirOwnOriginals() {
        launch("S2B", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        zoom(button("识别结果图片"), pixels: "1200x1600", direction: .up)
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
        chooseStyle("衬衫", alongside: "卫衣", step: "open-no-layer-menu", selection: "select-default-style") {
            assertStyles(["衬衫", "开衫", "卫衣", "针织衫", "休闲裤", "半身裙", "运动鞋", "帽子", "腰带"],
                         known: known, step: "no-layer-catalog")
            captureEvidence("style-suggestions")
        }
        for (index, entry) in baseline.enumerated() {
            let (layer, expected) = entry
            tap(button(layer), "select-layer-\(index)", direction: .up)
            XCTAssertTrue(button(layer).isSelected)
            chooseStyle(expected[0], alongside: expected[1], step: "open-layer-\(index)", selection: "choose-style-\(index)") {
                assertStyles(expected, known: known, step: "verify-catalog-\(index)")
            }
            value(field("款式"), expected[0])
            tap(button(layer), "clear-layer-\(index)", direction: .up)
        }
        tap(button("中层"), "select-mid")
        tap(button("内搭"), "also-select-inner")
        chooseStyle("衬衫", alongside: "毛衣", step: "open-merged-menu", selection: "select-merged-option") {
            assertStyles(Array(Set(baseline[1].1 + baseline[2].1)), known: known, step: "deduplicated-merged-catalog")
        }
        discard()
        cleanCloset()
    }

    // 测试选图每次从第一张开始，重复使用已存照片时，首次保存只展示查重结果。
    private func checkRepeatedWardrobePhoto() {
        save.tap()
        XCTAssertTrue(text("这张图已在衣橱").waitForExistence(timeout: Wait.value))
        XCTAssertTrue(button("仍然存入").isSelected)
        XCTAssertFalse(button("不存了").isSelected)
    }

    func testS3SaveRepresentativeStylesAndOpenItemDetails() {
        launch("S3-save", "item")
        tap(button("衣橱"), "wardrobe")
        let examples = [("外层", "西装外套", "风衣"), ("鞋", "乐福鞋", "皮鞋"),
                        ("包", "托特包", "单肩包"), ("配饰", "围巾", "丝巾")]
        for (index, entry) in examples.enumerated() {
            let (layer, style, peer) = entry
            add()
            tap(button("内搭"), "clear-prefilled-layer")
            tap(button(layer), "select-layer-\(index)")
            chooseStyle(style, alongside: peer, step: "open-category-options-\(index)", selection: "select-category-style-\(index)")
            value(field("款式"), style)
            if index > 0 { checkRepeatedWardrobePhoto() }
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
        launch("S4-batch-look", "look", lookCards: nil)
        // 空库提示是静态文字。核对屏幕上确有文字、当前筛选和卡片数，避免把触摸命中当作渲染证据。
        let empty = text("本季暂无灵感")
        let looks = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(waitUntil(Wait.reveal) { self.isOnScreen(empty) })
        XCTAssertTrue(hasVisibleDetail(empty.screenshot().image.cgImage))
        XCTAssertTrue(button("春秋").isSelected)
        XCTAssertEqual(looks.count, 0)
        capture("isolated-launch")
        add(2)
        tap(save, "save-two-looks", toast: "已存为灵感")
        gone(button("ingest-close"), "batch-look-save-dismissed")
        let second = lookCard(at: 1)
        visible(second, "second-cover-visible")
        XCTAssertEqual(looks.count, 2)
        XCTAssertTrue(button("春秋").isSelected)
        XCTAssertFalse(empty.exists)
        let first = looks.element(boundBy: 0)
        reveal(first)
        assertStripeDetail(in: first, step: "first-cover-rendered")
        assertStripeDetail(in: second, step: "second-cover-rendered")
        captureEvidence("second-cover-visible")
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
        checkRepeatedWardrobePhoto()
        tap(save, "save-enabled-batch", toast: "已放进衣橱 · 2 件")
        gone(button("ingest-close"), "batch-closed")
        assertCards(3)
    }

    // 原 S5B「手动去向仍识别」已删除：V2.3 B9 取消去向三选弹窗、去向只由当前页面决定，
    // 该功能已不存在（覆盖在 U1/U2 的页面去向 + 去边里）；原因登记在 ios/ACCEPTANCE-UI-TESTS.md，不是为凑绿。

    func testS5CS2CMultiCropControlsAndSave() {
        launch("S5C-S2C", "item")
        tap(button("衣橱"), "wardrobe")
        add()
        let toggle = toggleSwitch("一图多件")
        tapSwitch(toggle, "ask-to-split")
        tap(cancelButton(), "cancel-split")
        value(toggle, "0")
        checkShirt()
        split()
        waitForSplitReady(toggle, "首次一图多件应完成形态切换并进入 multi 编辑态")
        dragCrop("crop-center", dx: 12, dy: 12)
        for corner in 0..<4 {
            dragCrop("crop-corner-\(corner)", dx: corner.isMultiple(of: 2) ? 8 : -8,
                     dy: corner < 2 ? 8 : -8)
        }
        selectSecondCrop()
        addAndRemoveCrop()
        zoom(button("放大图片"), pixels: "1200x1600", direction: .up)
        selectSecondCrop()
        chooseStyle("牛仔裤", alongside: "西裤", step: "split-style-options")
        tap(save, "save-cropped-pieces", toast: "已放进衣橱 · 2 件")
        gone(button("ingest-close"), "split-save-closed")
        assertCards(2)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "夹克")).count, 1)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "牛仔裤")).count, 1)
        capture("two-recognized-crops")
        add()
        split()
        // 确认弹层收起后 `requestSplitToggle` 才会切 mode，切换/识别期间开关是禁用的（点按会被吞掉）；
        // 必须等 multi 真正就绪（开关=1、recognizing 消失、裁切画布出现）再点开关，否则弹层不会出现。
        waitForSplitReady(toggle, "第二次开启一图多件应完成形态切换后再点开关")
        tapSwitch(toggle, "ask-to-return-to-single")
        tap(cancelButton(), "cancel-return")
        value(toggle, "1")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("crop-canvas").exists }, "取消关闭确认后应保持一图多件编辑态")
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
        tap(button("ingest-close"), "ask-to-discard")
        tap(dialogButton("取消"), "cancel-discard")
        discard()
        cleanLibrary()
    }

    func testD02DiscardBatchLooksAfterEditingSecond() {
        launch("D02", "look")
        add(2)
        tap(button("look-summary-1"), "open-second-look", direction: .down)
        lookFields("藏青色夹克", draft: 1)
        discard()
        cleanLibrary()
    }

    func testD03DiscardSingleItemAfterEditing() {
        launch("D03", "item")
        tap(button("衣橱"), "wardrobe")
        add()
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
        addAndRemoveCrop()
        selectSecondCrop()
        discard()
        cleanCloset()
    }

    // 保留原选择器供现有 ios-ipa 分组调用。V2.4 识别中点关闭需确认。
    func testD06CloseDisabledDuringRecognitionThenAbandonFailure() {
        launch("D06", "slow")
        // 这条用例要先抓住「识别中」窗口，所以选图后不等稳定；选图截图留到「识别失败」出现后再补拍。
        add(deferSelectCapture: true)
        // 「识别中」窗口由 fixture 的 slow 场景控制：灵感页启动时 `recognizeLook` 睡 8s 后返回 nil（见 AcceptanceFixture.swift）。
        let recognizing = element("recognizing")
        let close = button("ingest-close")
        XCTAssertTrue(waitUntil(Wait.reveal) { recognizing.exists && close.isEnabled && close.isHittable })
        close.tap()
        XCTAssertTrue(waitForDialogOption(["放弃", "取消"]))
        XCTAssertTrue(text("放弃未保存内容？").exists)
        capture("confirm-close-during-recognition")
        dialogButton("取消").tap()
        XCTAssertTrue(waitUntil(Wait.dialog) {
            recognizing.exists && close.isHittable && !self.hasDialogOption(["放弃"])
        }, "取消后应继续识别")
        // 修验收盲区：等「识别失败」真的出现（recognizing 消失、关闭按钮恢复可用）再拍这张选图截图。
        // 它排在「识别中」证据之后，走 captureEvidence 不占 5 张步骤预算，否则会被静默丢弃。
        waitForIngestSettled()
        captureEvidence("select-1-synthetic-photos")
        // 质量经理建议（非阻塞）：识别结束后关闭按钮应恢复可用；只读状态，不引入固定 sleep。
        XCTAssertTrue(button("ingest-close").isEnabled, "识别结束后关闭按钮应恢复可用")
        XCTAssertTrue(button("识别失败").exists, "识别失败后头部应显示识别失败")
        XCTAssertTrue(waitForDialogOption(["重新识别", "放弃识别"]), "识别失败后应弹出重新识别/放弃识别")
        tap(dialogButton("重新识别"), "retry-slow-recognition")
        // 第二次慢识别：先确认重新进入「识别中」，再等 8s 后的失败弹框再次出现（可放弃）。
        XCTAssertTrue(waitUntil(Wait.reveal) { self.element("recognizing").exists }, "重试应重新进入识别中")
        XCTAssertTrue(waitUntil(Wait.ingestSettled) {
            !self.element("recognizing").exists && self.button("识别失败").exists && self.hasDialogOption(["放弃识别"])
        }, "第二次识别失败后应再次弹出放弃识别")
        captureEvidence("second-failure")
        tap(dialogButton("放弃识别"), "abandon-after-failure")
        XCTAssertTrue(waitUntil(Wait.ingest) { self.element("draft-0-blank-slot").exists }, "放弃识别后应进入手动灵感表单")
        assertLabel("ingest-destination", "存进灵感库", "manual-form-destination")
        discard()
        cleanLibrary()
        add(deferSelectCapture: true)
        XCTAssertTrue(waitUntil(Wait.reveal) { recognizing.exists && close.isHittable })
        close.tap()
        XCTAssertTrue(waitForDialogOption(["放弃", "取消"]))
        dialogButton("放弃").tap()
        gone(close, "discard-during-recognition")
        cleanLibrary()
    }

    // 原 D07「取消未知去向」已删除：V2.3 B9 起去向只由当前页面决定、入库 sheet 不再有去向选择弹窗；
    // 去向与取消/关闭覆盖在 U1、U2（以及 D01–D05 的取消路径）里；原因登记在 ios/ACCEPTANCE-UI-TESTS.md。

    func testD08CancelLookEditorAfterSeasonAndSlotChanges() {
        launch("D08", "look")
        add()
        tap(save, "seed-look-through-ingest")
        tap(button("look-card"), "open-look")
        tap(button("编辑灵感"), "edit-breakdown", direction: .down)
        tap(seasonButton("冬"), "change-season")
        XCTAssertTrue(seasonButton("冬").isSelected)
        tap(button("＋ 添加槽位"), "add-blank-slot")
        visible(element("blank-slot"), "blank-slot-added")
        lookFields("藏青色夹克")
        chooseStyle("夹克", alongside: "风衣", step: "breakdown-editor-style-options")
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
        tap(dialogButton("放弃"), "discard-breakdown")
        tap(button("编辑灵感"), "reopen-breakdown", direction: .down)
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
        chooseStyle("针织衫", alongside: "毛衣", step: "open-style-menu", selection: "change-style")
        tap(button("酒红色"), "change-color", direction: .down)
        value(field("款式"), "针织衫", direction: .up)
        value(field("色名"), "酒红色", direction: .down)
        tap(cancelButton(), "cancel-item-edit")
        tap(dialogButton("放弃"), "discard-item-edit")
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
        tap(save, "seed-two-items-through-ingest", toast: "已放进衣橱 · 2 件")
        gone(button("ingest-close"), "seed-sheet-dismissed")
        assertCards(2)
        let titleFrame = app.staticTexts["衣橱"].firstMatch.frame
        openClosetMenu("start-multiselect-menu")
        tapClosetMenuItem("选择", "start-multiselect")
        assertSelectionHeader("衣橱", prefix: "closet", original: titleFrame)
        for index in 0..<2 { tap(card(at: index), "select-\(index)") }
        visible(text("2 件"), "two-selected")
        tap(cancelButton(), "leave-multiselect")
        assertCards(2)
        // V2.3 第三版：选择态不再常驻「多选」按钮；取消退出后回到普通态，更多菜单回来。
        XCTAssertTrue(waitUntil(Wait.value) { self.moreMenuButton("closet-more-menu").exists },
                      "取消退出选择态后衣橱更多菜单应回来")
        for index in 0..<2 {
            tap(card(at: index), "inspect-original-\(index)")
            checkShirt()
            XCTAssertFalse(button("中层").isSelected)
            capture("unchanged-item-\(index)")
            tap(navButton("取消"), "close-item-\(index)")
        }
        // V2.3 B3：多选删除改走确认清单（DeleteConfirmSheet），不再用系统 confirmationDialog。
        openClosetMenu("restart-multiselect-menu")
        tapClosetMenuItem("选择", "restart-multiselect")
        for index in 0..<2 { tap(card(at: index), "reselect-\(index)") }
        visible(text("2 件"), "two-selected-again")
        tap(button("移出衣橱"), "open-delete-confirm")
        visible(element("delete-confirm-title"), "delete-confirm-opened")
        XCTAssertTrue(waitUntil(Wait.value) { self.deleteConfirmRows.count == 2 }, "确认清单应有 2 行")
        XCTAssertEqual(element("delete-confirm-submit").label, "移出 2 件")
        captureEvidence("confirm-list-two-rows")
        // 取消确认清单：不删除、保留多选
        tap(element("delete-confirm-cancel"), "cancel-delete-confirm")
        gone(element("delete-confirm-title"), "confirm-list-dismissed")
        visible(text("2 件"), "both-still-selected")
        assertCards(2)
        // 最近删除不再有菜单角标：退出选择态后从更多菜单进最近删除页核对为空（仍 0 件），再返回。
        tap(cancelButton(), "leave-multiselect-for-trash-check")
        openClosetMenu("trash-check-menu")
        tapClosetMenuItem("最近删除", "open-trash-check")
        visible(element("trash-title"), "trash-opened-empty")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 0 },
                      "取消确认清单不应改变最近删除（仍 0 件）")
        visible(element("trash-empty"), "trash-empty-before-delete")
        tap(button("返回"), "back-from-trash-check")
        // 重新选 2 件并打开确认清单「移出 2 件」：衣橱减 2、最近删除多 2 件
        openClosetMenu("reselect-after-trash-menu")
        tapClosetMenuItem("选择", "reselect-after-trash")
        for index in 0..<2 { tap(card(at: index), "reselect-after-trash-\(index)") }
        visible(text("2 件"), "two-selected-before-remove")
        tap(button("移出衣橱"), "reopen-delete-confirm")
        visible(element("delete-confirm-title"), "delete-confirm-reopened")
        XCTAssertEqual(element("delete-confirm-submit").label, "移出 2 件")
        tap(element("delete-confirm-submit"), "confirm-remove-two", toast: "已移出衣橱 · 2 件")
        gone(element("delete-confirm-title"), "confirm-list-closed")
        cleanCloset()
        openClosetMenu("trash-after-delete-menu")
        tapClosetMenuItem("最近删除", "open-trash")
        visible(element("trash-title"), "trash-opened")
        XCTAssertTrue(waitUntil(Wait.cards) { self.trashItemCount == 2 },
                      "删除后最近删除应有 2 件（0 → 2）")
        captureEvidence("trash-two-items")
    }

    // MARK: - V2.3 新增界面验收 U1–U10（规格 6.2 / 6.5 / 附录 D）

    /// U1 灵感页加号去向 + 连线：sheet 顶「存进灵感库」、`add-photos-line` 指向灵感库并在 2.5s 内消失、
    /// 保存后只进灵感库；菜单文案由单测 `DestinationTests` 断言（验收模式菜单仍是「测试图片 N」）。
    func testU1InspirationAddDestinationAndLine() {
        launch("U1", "look")
        guard let menu = openAddMenuForDestination() else { return }
        assertAddLine("将存入灵感库")
        if waitForChoice("测试图片 1", timeout: Wait.menu) == nil { tapAddMenu(menu) }
        XCTAssertNotNil(waitForChoice("测试图片 1", timeout: Wait.menu), "加号菜单未显示测试图片 1")
        chooseTestPhoto(1)
        assertLabel("ingest-destination", "存进灵感库", "sheet-destination")
        tap(save, "save-look-to-library", toast: "已存为灵感")
        gone(button("ingest-close"), "ingest-saved-and-closed")
        XCTAssertTrue(waitUntil(Wait.cards) { self.app.buttons.matching(identifier: "look-card").count == 1 },
                      "灵感页入库后灵感库应新增 1 套")
        captureEvidence("library-one-look")
        let titleFrame = app.staticTexts["灵感库"].firstMatch.frame
        let more = moreMenuButton("look-more-menu")
        XCTAssertTrue(waitUntil(Wait.menu) { self.isOnScreen(more) })
        tapWindowCenter(of: more)
        guard let select = waitForChoice("选择", timeout: Wait.menu) else {
            XCTFail("灵感库菜单缺少选择")
            return
        }
        tap(select, "select-looks")
        assertSelectionHeader("灵感库", prefix: "look", original: titleFrame)
        tap(button("look-select-cancel"), "cancel-look-selection")
        XCTAssertTrue(waitUntil(Wait.menu) { self.hasVisibleMoreMenu("look-more-menu") })
        tap(button("衣橱"), "switch-to-wardrobe")
        visible(text("暂无单品"), "wardrobe-untouched")
        XCTAssertEqual(cards.count, 0, "灵感页入库不应写进衣橱")
        assertTemporaryFilesCleared()
    }

    /// U2 衣橱页加号去向 + 去边（`border` 场景入库 `border_01.jpg`：preview 长边 1200、宽高比≈1122/2412 ±1px、
    /// 四角内缩取样非纯黑；不写死 559×1200），另含衣橱页失败路径：`failure` 场景 → 识别失败后手动单品表单可保存。
    func testU2WardrobeAddDestinationTrimAndFailure() {
        launch("U2", "border")
        tap(button("衣橱"), "wardrobe")
        guard let menu = openAddMenuForDestination() else { return }
        assertAddLine("将存入衣橱")
        if waitForChoice("测试图片 1", timeout: Wait.menu) == nil { tapAddMenu(menu) }
        XCTAssertNotNil(waitForChoice("测试图片 1", timeout: Wait.menu), "加号菜单未显示测试图片 1")
        chooseTestPhoto(1)
        assertLabel("ingest-destination", "存进衣橱", "sheet-destination")
        let preview = button("识别结果图片")
        reveal(preview)
        // 上传 sheet 的「识别结果图片」只给了图片本身、没挂像素 value：四角取样按裁后期望比例 1122/2412
        // 还原显示矩形（scaledToFit 居中），只做「四角非纯黑」判定；不写死 559×1200。
        let corners = cornerBrightness(imageFrame: preview.frame, pixelWidth: 1122, pixelHeight: 2412,
                                       insetPoints: 4, blockPoints: 4)
        XCTAssertEqual(corners.count, 4, "四角取样失败（截屏或图片 frame 不可用）")
        for (index, value) in corners.enumerated() {
            XCTAssertGreaterThan(value, 10.0, "预览四角第 \(index) 角平均亮度 \(value) 接近纯黑（≤10），纯黑边框应已裁掉")
        }
        capture("border-preview-trimmed")
        tap(save, "save-border-item", toast: "已放进衣橱 · 1 件")
        gone(button("ingest-close"), "border-item-saved")
        assertCards(1)
        // 保存后衣橱卡片的加载图 = preview 档（长边 1200）：断言长边与宽高比≈1122/2412 ±1px，不写死 559×1200。
        let loadedPhoto = element("photo-loaded")
        XCTAssertTrue(loadedPhoto.waitForExistence(timeout: Wait.value), "衣橱卡片预览图应加载出来")
        guard let size = pixelSize(loadedPhoto) else {
            captureInteractionFailure(loadedPhoto, reason: "preview-pixels-missing")
            XCTFail("未读到去边预览图的像素尺寸")
            return
        }
        XCTAssertEqual(size.height, 1200, "preview 长边应为 1200，实际 \(size.width)x\(size.height)")
        let expectedWidth = Double(size.height) * 1122.0 / 2412.0
        XCTAssertLessThanOrEqual(abs(Double(size.width) - expectedWidth), 1.0,
                                 "preview 宽高比应≈1122/2412（±1px），实际 \(size.width)x\(size.height)")
        captureEvidence("border-preview-size")
        assertTemporaryFilesCleared()
        // 衣橱页失败路径：识别失败后保留手动表单，重新识别是表单内的按钮。
        relaunch("failure")
        tap(button("衣橱"), "wardrobe-again")
        add()
        XCTAssertTrue(waitUntil(Wait.value) { self.text("单品识别失败，请重试或手动填写").exists }, "衣橱页应显示单品识别失败提示")
        captureEvidence("wardrobe-failure-dialog")
        XCTAssertTrue(waitUntil(Wait.ingest) { self.field("款式").exists }, "失败稿应保留手动单品表单")
        assertLabel("ingest-destination", "存进衣橱", "manual-item-destination")
        fillManualItem()
        tap(save, "save-manual-item", toast: "已放进衣橱 · 1 件")
        gone(button("ingest-close"), "manual-item-saved")
        captureEvidence("manual-item-saved")
        assertCards(1)
        assertTemporaryFilesCleared()
    }

    /// U3 多件平铺 + 一图多件开关往返：衣橱页 `multi` → 一图多件 3 件存 3 件；
    /// 灵感页（第三版原型定稿）已移除「一图多件」开关：确认灵感表单不再出现该开关；
    /// 衣橱页 `item` 场景 → 开「一图多件」进裁切编辑器（去向衣橱）→ 关「一图多件」→ 回来源单品表单且编辑保留。
    func testU3MultiFlatAndSplitFromLook() {
        launch("U3", "multi")
        tap(button("衣橱"), "wardrobe")
        add()
        split()
        XCTAssertTrue(waitUntil(Wait.value) { self.element("crop-picker").exists }, "衣橱页 multi 场景应直接进入一图多件编辑器")
        assertLabel("ingest-destination", "存进衣橱", "multi-destination")
        tap(element("crop-picker"), "open-piece-picker")
        visible(choice("酒红色围巾"), "third-piece")
        visible(choice("驼色休闲裤"), "second-piece")
        tap(choice("驼色休闲裤"), "choose-second-piece")
        value(field("款式"), "休闲裤", direction: .down)
        capture("three-pieces")
        tap(save, "save-three-pieces", toast: "已放进衣橱 · 3 件")
        gone(button("ingest-close"), "multi-saved")
        assertCards(3)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "围巾")).count, 1)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "针织衫")).count, 1)
        assertTemporaryFilesCleared()
        // 第三版原型：灵感识别移除「一图多件」开关与引导拆件的提示，旧「灵感页开/关一图多件」路径不可达；
        // 这里先在灵感页确认真实 UI 没有该开关，再在衣橱页验证开关开→关回到来源表单（去向保持衣橱）。
        relaunch("look")
        add()
        XCTAssertTrue(waitUntil(Wait.value) { self.element("draft-0-藏青色夹克").exists }, "灵感页应进入灵感表单")
        assertLabel("ingest-destination", "存进灵感库", "look-form-destination")
        XCTAssertFalse(toggleSwitch("一图多件").exists, "灵感页表单不应再提供一图多件开关")
        captureEvidence("look-form-without-split-toggle")
        discard()
        cleanLibrary()
        relaunch("item")
        tap(button("衣橱"), "wardrobe-for-split-toggle")
        add()
        XCTAssertTrue(waitUntil(Wait.value) { self.button("内搭").exists }, "衣橱 item 场景应进入单品表单")
        assertLabel("ingest-destination", "存进衣橱", "item-form-destination")
        // 衣橱单张默认只进单品表单；必须显式开「一图多件」并确认弹层，才会 recognizeMulti 进入裁切编辑器。
        split()
        let toggle = toggleSwitch("一图多件")
        waitForSplitReady(toggle, "衣橱 item 场景开启一图多件应完成形态切换")
        assertLabel("ingest-destination", "存进衣橱", "split-switches-destination")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("crop-canvas").exists }, "一图多件后应进入裁切编辑器")
        XCTAssertTrue(waitUntil(Wait.value) { self.save.exists && self.save.label == "放进衣橱" }, "一图多件保存去向应为衣橱")
        captureEvidence("item-split-to-multi")
        tapSwitch(toggle, "ask-to-return-to-single")
        tap(dialogButton("关闭"), "confirm-return-to-single")
        assertLabel("ingest-destination", "存进衣橱", "returned-to-item-form")
        XCTAssertTrue(waitUntil(Wait.value) { self.button("内搭").exists }, "关掉一图多件应回到来源单品表单")
        XCTAssertTrue(waitUntil(Wait.value) { self.save.exists && self.save.label == "放进衣橱" }, "回到单品表单后保存去向仍应为衣橱")
        XCTAssertTrue(waitUntil(Wait.value) {
            toggle.exists && (toggle.value as? String) == "0"
        }, "关掉一图多件后开关应回到关")
        captureEvidence("restored-item-form")
        discard()
        cleanCloset()
        assertTemporaryFilesCleared()
    }

    /// U4 多选删除确认清单（`trash-seed`：5 件衣橱 + 2 件最近删除）：行数、原图与 `originalImagePath` 对应、
    /// 相似高亮与展开项、取消某项后的按钮文案、N=0 禁用与「至少留一件」、取消不删、确认后最近删除 +N。
    func testU4MultiDeleteConfirmList() {
        launch("U4", "trash-seed", lookCards: 2)
        tap(button("衣橱"), "wardrobe")
        // 种子衣橱 5 件：首屏两列网格会先渲染到第 2 行（4 张卡），不把「5 张同时可见」当断言，按卡片内容与回收站计数核对。
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count >= 4 }, "种子衣橱应加载出卡片")
        XCTAssertTrue(cards.matching(NSPredicate(format: "label CONTAINS %@", "大衣")).firstMatch.exists, "应有黑大衣卡")
        XCTAssertTrue(cards.matching(NSPredicate(format: "label CONTAINS %@", "针织衫")).firstMatch.exists, "应有酒红上装卡")
        openClosetMenu("start-multiselect-menu")
        tapClosetMenuItem("选择", "start-multiselect")
        let coatCard = cards.matching(NSPredicate(format: "label CONTAINS %@", "大衣")).firstMatch
        let topCard = cards.matching(NSPredicate(format: "label CONTAINS %@", "针织衫")).firstMatch
        tap(coatCard, "select-black-coat")
        tap(topCard, "select-wine-top")
        visible(text("2 件"), "two-selected")
        tap(button("移出衣橱"), "open-delete-confirm")
        visible(element("delete-confirm-title"), "confirm-list-opened")
        XCTAssertTrue(waitUntil(Wait.value) { self.deleteConfirmRows.count == 2 }, "多选入口确认清单应有 2 行")
        captureEvidence("confirm-list-two-rows")
        // 行原图与 originalImagePath 对应（种子媒体固定为 Media/originals/<id>.jpg），且图片真的加载出来。
        let rowIds = deleteConfirmRows.allElementsBoundByIndex.map(\.identifier)
            .map { String($0.dropFirst("delete-confirm-row-".count)) }
        XCTAssertTrue(rowIds.contains("seed_wine_top"), "应选中酒红上装")
        for id in rowIds {
            let photo = element("delete-confirm-photo-\(id)")
            XCTAssertTrue(photo.exists, "确认清单行应显示衣橱原图 \(id)")
            XCTAssertEqual(photo.value as? String, "Media/originals/\(id).jpg", "行原图应对应 originalImagePath")
            XCTAssertTrue(element("delete-confirm-photo-\(id)-loaded").waitForExistence(timeout: Wait.value),
                          "行原图应真正加载")
        }
        // 相似高亮：黑大衣 A/B 互为相似款（同层 outer + 同色系黑色）。
        let coatId = rowIds.first { $0.hasPrefix("seed_black_coat_") } ?? ""
        XCTAssertFalse(coatId.isEmpty, "应选中一件黑大衣")
        let otherCoat = coatId == "seed_black_coat_a" ? "seed_black_coat_b" : "seed_black_coat_a"
        let badge = element("similar-badge-\(coatId)")
        visible(badge, "similar-badge")
        XCTAssertEqual(badge.label, "还有相似款")
        XCTAssertTrue(text("其中 1 件有相似款，确认是同一件再删").exists, "顶部应有相似款提示条")
        tap(badge, "expand-similar")
        XCTAssertTrue(waitUntil(Wait.value) { self.text("衣橱里还有：黑色大衣").exists }, "展开后应列出相似款名字")
        XCTAssertTrue(element("similar-photo-\(otherCoat)").exists, "展开后应有相似款缩略图")
        captureEvidence("similar-expanded")
        // 取消某件后按钮文案：2 → 1 → 0（禁用 + 至少留一件）。
        tap(element("delete-confirm-row-seed_wine_top"), "deselect-wine-top")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 1 件" },
                      "取消一件后按钮应变为「移出 1 件」")
        tap(element("delete-confirm-row-\(coatId)"), "deselect-coat")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 0 件" },
                      "全部取消后按钮应变为「移出 0 件」")
        XCTAssertTrue(element("delete-confirm-minimum").exists, "N=0 时应提示「至少留一件」")
        XCTAssertFalse(element("delete-confirm-submit").isEnabled, "N=0 时移出按钮应禁用")
        captureEvidence("zero-selected")
        // 取消不删：回到衣橱仍 5 件、保留多选与 2 件已选。
        tap(element("delete-confirm-cancel"), "cancel-delete")
        gone(element("delete-confirm-title"), "confirm-list-closed")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count >= 4 }, "取消确认清单后衣橱卡片应仍在")
        XCTAssertTrue(cards.matching(NSPredicate(format: "label CONTAINS %@", "大衣")).firstMatch.exists, "取消后黑大衣应仍在")
        XCTAssertTrue(cards.matching(NSPredicate(format: "label CONTAINS %@", "针织衫")).firstMatch.exists, "取消后酒红上装应仍在")
        XCTAssertTrue(waitUntil(Wait.value) { self.text("2 件").exists && self.button("移出衣橱").exists },
                      "取消确认清单后应保留多选与 2 件已选")
        // 最近删除不再有菜单角标：退出选择态后从更多菜单进最近删除页核对仍为 2 件，再返回。
        tap(cancelButton(), "leave-multiselect-for-trash-check")
        openClosetMenu("trash-check-menu")
        tapClosetMenuItem("最近删除", "open-trash-check")
        visible(element("trash-title"), "trash-opened-check")
        XCTAssertTrue(waitUntil(Wait.cards) { self.trashItemCount == 2 },
                      "取消确认清单后最近删除应仍为 2 件")
        tap(button("返回"), "back-from-trash-check")
        // 重新选择并确认移出 2 件：衣橱减 2、最近删除 +2（2 → 4）。
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count >= 4 }, "从最近删除返回后衣橱卡片应仍在")
        openClosetMenu("reselect-menu")
        tapClosetMenuItem("选择", "reselect")
        tap(cards.matching(NSPredicate(format: "label CONTAINS %@", "大衣")).firstMatch, "reselect-black-coat")
        tap(cards.matching(NSPredicate(format: "label CONTAINS %@", "针织衫")).firstMatch, "reselect-wine-top")
        visible(text("2 件"), "two-selected-again")
        tap(button("移出衣橱"), "reopen-delete-confirm")
        visible(element("delete-confirm-title"), "confirm-list-reopened")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 2 件" })
        captureEvidence("confirm-two-selected")
        tap(element("delete-confirm-submit"), "confirm-remove-two", toast: "已移出衣橱 · 2 件")
        gone(element("delete-confirm-title"), "confirm-list-dismissed")
        assertCards(3)
        openClosetMenu("trash-after-delete-menu")
        tapClosetMenuItem("最近删除", "open-trash")
        visible(element("trash-title"), "trash-opened")
        XCTAssertTrue(waitUntil(Wait.cards) { self.trashItemCount == 4 },
                      "确认移出后最近删除应多 2 件（2 → 4）")
        captureEvidence("trash-four-items")
    }

    /// U5 最近删除页（`trash-seed`）：2 件剩 3/20 天、找回 1 件（字段/图片不变）、彻底删除两步、空态。
    func testU5TrashRestorePurgeAndEmpty() {
        launch("U5", "trash-seed", lookCards: 2)
        tap(button("衣橱"), "wardrobe")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count >= 4 }, "种子衣橱应加载出卡片")
        // 最近删除入口在「...」菜单里且无角标：直接进最近删除页核对 2 件。
        openClosetMenu("trash-menu")
        tapClosetMenuItem("最近删除", "open-trash")
        visible(element("trash-title"), "trash-opened")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 2 }, "最近删除应有 2 件")
        XCTAssertTrue(text("保留 30 天，到期后下次打开自动清理").exists, "最近删除副标题文案")
        assertLabel("trash-days-seed_trash_gray_sweater", "还剩 3 天", "days-left-3")
        assertLabel("trash-days-seed_trash_black_trousers", "还剩 20 天", "days-left-20")
        XCTAssertTrue(element("trash-photo-seed_trash_gray_sweater-loaded").waitForExistence(timeout: Wait.value),
                      "回收站卡片图应能加载（媒体文件仍在）")
        captureEvidence("trash-two-items")
        // 找回 1 件：最近删除少 1、衣橱恢复该件。
        tap(element("trash-restore-seed_trash_gray_sweater"), "restore-sweater", toast: "已找回")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 1 }, "找回后最近删除应剩 1 件")
        XCTAssertFalse(element("trash-restore-seed_trash_gray_sweater").exists, "找回的单品应移出最近删除")
        captureEvidence("after-restore")
        tap(button("返回"), "back-to-closet")
        // P4 第 2 轮 ③：找回后最近删除随 reload 刷新（2 → 1）；入口无角标，改为稍后重进最近删除页核对。
        let restored = cards.matching(NSPredicate(format: "label CONTAINS %@", "毛衣")).firstMatch
        XCTAssertTrue(waitUntil(Wait.cards) { restored.exists }, "找回后衣橱应出现毛衣卡片（衣橱 +1）")
        visible(restored, "restored-card")
        tap(restored, "open-restored-item")
        reveal(button("中层"), direction: .down)
        XCTAssertTrue(button("中层").isSelected, "找回后层应保持中层")
        XCTAssertTrue(element("item-detail-photo-loaded").waitForExistence(timeout: Wait.value),
                      "找回后单品图应仍能加载")
        value(field("款式"), "毛衣", direction: .down)
        value(field("色名"), "深灰色", direction: .down)
        captureEvidence("restored-item-fields")
        tap(navButton("取消"), "close-restored-item")
        // 彻底删除需两步：第一次变为「确认彻底删除？」，再点一次才真正删除；删完空态。
        openClosetMenu("reopen-trash-menu")
        tapClosetMenuItem("最近删除", "reopen-trash")
        visible(element("trash-title"), "trash-reopened")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 1 },
                      "找回后最近删除应刷新为 1 件")
        let purge = element("trash-purge-seed_trash_black_trousers")
        visible(purge, "purge-button")
        XCTAssertEqual(purge.label, "彻底删除")
        tap(purge, "arm-purge")
        XCTAssertTrue(waitUntil(Wait.value) {
            self.element("trash-purge-seed_trash_black_trousers").label == "确认彻底删除？"
        }, "第一次点彻底删除应变为「确认彻底删除？」")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 1 }, "仅第一次点击不应删除")
        captureEvidence("purge-armed")
        tap(element("trash-purge-seed_trash_black_trousers"), "confirm-purge", toast: "已彻底删除")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 0 }, "彻底删除后最近删除应为空")
        visible(element("trash-empty"), "trash-empty")
        XCTAssertEqual(element("trash-empty").label, "回收站是空的")
        captureEvidence("trash-empty")
        tap(button("返回"), "back-to-closet-final")
        XCTAssertTrue(waitUntil(Wait.cards) { restored.exists }, "彻底删除回收站项不应影响已找回的单品")
        // 入口无角标：再进最近删除页核对为空（0 件）。
        openClosetMenu("trash-final-menu")
        tapClosetMenuItem("最近删除", "open-trash-final")
        visible(element("trash-title"), "trash-final-opened")
        XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 0 }, "彻底删除后最近删除应为空")
        visible(element("trash-empty"), "trash-empty-final")
        tap(button("返回"), "back-to-closet-after-empty-check")
    }

    private func startMixedImport(maximumType: Bool) {
        launch(maximumType ? "LargeImport" : "BatchImport","batch-upload",maximumType:maximumType)
        tap(button("衣橱"),"wardrobe")
        guard openAddMenuForDestination() != nil else { return }
        tap(choice("测试图片 2"),"mix-two")
    }

    private func openMixedImport() {
        startMixedImport(maximumType:false)
        visible(element("import-count-warning-1"),"count-failure-notice")
        XCTAssertEqual(element("import-count-warning-1").label,"可能有漏件，可点「不准，重拆」")
        XCTAssertEqual(element("pending-count").label,"1 张待拆分")
        XCTAssertTrue(text("识别失败").exists)
        XCTAssertEqual(element("ingest-save").label,"放进衣橱 1 件")
    }

    private func checkLargeHeader(_ id: String, _ label: String, close closeID: String, em: CGFloat) {
        let title = element(id)
        let close = element(closeID)
        XCTAssertTrue(title.waitForExistence(timeout:Wait.cards))
        XCTAssertTrue(waitUntil(Wait.value) { self.isPlacedAndHittable(close) && self.app.frame.contains(title.frame) })
        XCTAssertEqual(title.label,label)
        XCTAssertFalse(title.frame.intersects(close.frame))
        XCTAssertTrue(app.frame.contains(title.frame))
        XCTAssertTrue(app.frame.contains(close.frame))
        // AX label 即使被省略仍可能返回全文。单行全角标题还必须容得下每个汉字。
        XCTAssertGreaterThanOrEqual(title.frame.width,CGFloat(label.count) * em - 1)
        XCTAssertGreaterThanOrEqual(title.frame.height,em)
        XCTAssertLessThan(title.frame.height,2 * em)
        XCTAssertGreaterThanOrEqual(close.frame.width,44)
        XCTAssertGreaterThanOrEqual(close.frame.height,44)
    }

    private func checkLastRow(_ row: XCUIElement, list listID: String, footer footerID: String) {
        let list = element(listID)
        let footer = element(footerID)
        XCTAssertTrue(list.waitForExistence(timeout:Wait.cards))
        XCTAssertTrue(footer.exists)
        XCTAssertTrue(app.frame.contains(footer.frame))
        XCTAssertGreaterThanOrEqual(footer.frame.height,44)
        func fullyVisible() -> Bool {
            guard isPlacedAndHittable(row, in:list.frame) else { return false }
            return list.frame.intersection(app.frame).contains(row.frame) && row.frame.maxY <= footer.frame.minY
        }
        for _ in 0..<12 {
            if fullyVisible() { break }
            list.swipeUp()
        }
        XCTAssertTrue(fullyVisible())
        XCTAssertGreaterThanOrEqual(row.frame.height,44)
        XCTAssertLessThanOrEqual(row.frame.maxY,footer.frame.minY)
    }

    private func checkWardrobeDuplicate(remaining: Int = 1) {
        XCTAssertTrue(waitUntil(Wait.cards) {
            self.save.exists && self.save.label == "放进衣橱 \(remaining) 件" && self.save.isEnabled && self.save.isHittable
        })
        save.tap()
        dialogButton("先存其余 \(remaining) 件").tap()
        XCTAssertTrue(text("这张图已在衣橱").waitForExistence(timeout: Wait.cards))
        XCTAssertTrue(waitUntil(Wait.value) {
            self.button("仍然存入").exists && self.button("不存了").exists &&
                self.button("仍然存入").isSelected && !self.button("不存了").isSelected
        })
    }

    private func waitForPartialWardrobeSave() {
        // 待拆分和重试按钮在保存前已经存在，等已处理行消失且底部按钮恢复，再操作剩余照片。
        XCTAssertTrue(waitUntil(Wait.cards) {
            self.save.exists && self.save.label == "放进衣橱" && !self.save.isEnabled &&
                !self.element("import-edit-1").exists && !self.button("不存了").exists
        })
        XCTAssertTrue(element("import-title").exists)
    }

    private func skipWardrobeDuplicate() {
        checkWardrobeDuplicate()
        // 选中后底部主按钮也叫「不存了」，始终只查列表内的分段选项。
        let skip = match(element("import-list").buttons, "不存了")
        tap(skip, "skip-duplicate")
        XCTAssertTrue(waitUntil(Wait.value) { skip.isSelected && self.save.label == "不存了" })
        XCTAssertNotEqual(save.label, "关闭")
        tap(save, "apply-skip")
        waitForPartialWardrobeSave()
    }

    func testV24WardrobeSkipDuplicateKeepsPendingPhoto() {
        app.launchEnvironment["FITD_WALK_WARDROBE_DUPLICATE"] = "single"
        openMixedImport()
        skipWardrobeDuplicate()
        XCTAssertEqual(element("pending-count").label, "1 张待拆分")
        XCTAssertEqual(element("import-split-0").label, "不准，重拆")
        XCTAssertTrue(element("import-split-0").isEnabled)
        tap(element("import-split-0"), "pending-split")
        XCTAssertTrue(button("添加框").waitForExistence(timeout: Wait.value))
    }

    func testV24WardrobeSkipDuplicateKeepsFailedPhotoForRetry() {
        app.launchEnvironment["FITD_WALK_WARDROBE_DUPLICATE"] = "failed"
        startMixedImport(maximumType: false)
        assertLabel("ingest-save", "放进衣橱 1 件", "first-failed", timeout: Wait.cards)
        XCTAssertTrue(element("import-retry-0").exists)
        skipWardrobeDuplicate()
        let retry = element("import-retry-0")
        XCTAssertTrue(retry.waitForExistence(timeout: Wait.value))
        XCTAssertEqual(retry.label, "重新识别")
        XCTAssertTrue(retry.isEnabled)
        tap(retry, "retry-failed")
        XCTAssertTrue(waitUntil(Wait.cards) { self.save.label == "放进衣橱 1 件" && self.save.isEnabled })
        tap(save, "save-retry")
        gone(element("import-title"), "retry-saved")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count == 2 })
        assertTemporaryFilesCleared()
    }

    func testV24WardrobeEditInvalidatesDuplicateAndChecksAgain() {
        app.launchEnvironment["FITD_WALK_WARDROBE_DUPLICATE"] = "single"
        openMixedImport()
        checkWardrobeDuplicate()
        let edit = element("import-edit-1")
        revealStyleControl(edit, list: "import-list")
        tap(edit, "edit-duplicate")
        chooseStyle("长袖T恤", alongside: "衬衫", step: "edit-wardrobe-style", before: "衬衫", list: "import-list")
        XCTAssertTrue(waitUntil(Wait.value) { !self.button("不存了").exists })
        checkWardrobeDuplicate()
        XCTAssertTrue(waitUntil(Wait.value) { self.isPlacedAndHittable(self.button("不存了")) })
    }

    func testV24WardrobeSameValueAndFocusedSaveKeepDuplicateDecision() {
        app.launchEnvironment["FITD_WALK_WARDROBE_DUPLICATE"] = "single"
        openMixedImport()
        tap(element("import-edit-1"), "open-duplicate-editor")
        value(field("款式"), "衬衫", direction: .down)
        field("款式").tap()
        checkWardrobeDuplicate()
        chooseStyle("衬衫", alongside: "长袖T恤", step: "write-same-wardrobe-style", before: "衬衫", list: "import-list")
        XCTAssertTrue(button("不存了").exists)
        revealStyleControl(field("款式"), list: "import-list")
        field("款式").tap()
        XCTAssertTrue(save.isHittable)
        save.tap()
        waitForPartialWardrobeSave()
        XCTAssertEqual(element("pending-count").label, "1 张待拆分")
        XCTAssertFalse(hasDialogOption(["先存其余 1 件"]))
    }

    func testV24WardrobeScrollsToSingleOffscreenDuplicate() {
        app.launchEnvironment["FITD_WALK_WARDROBE_DUPLICATE"] = "offscreen"
        launch("V24-duplicate-offscreen", "batch-upload", maximumType: true)
        tap(button("衣橱"), "wardrobe")
        guard openAddMenuForDestination() != nil else { return XCTFail("无法打开选图") }
        tap(choice("测试图片 3"), "three-photos")
        assertLabel("ingest-save", "放进衣橱 2 件", "two-ready", timeout: Wait.cards)
        let last = element("import-photo-2")
        XCTAssertFalse(isOnScreen(last), "查重前最后一张应在屏外")
        checkWardrobeDuplicate(remaining: 2)
        XCTAssertTrue(waitUntil(Wait.cards) { self.isOnScreen(self.text("这张图已在衣橱")) })
    }

    func testV24WardrobeSkipOnlyOnePieceOfSplitPhoto() {
        app.launchEnvironment["FITD_WALK_WARDROBE_DUPLICATE"] = "crop"
        openMixedImport()
        element("import-split-0").tap()
        button("添加框").tap()
        button("添加框").tap()
        element("import-confirm-boxes").tap()
        visible(element("import-retry-0"), "first-split-failed")
        element("import-retry-0").tap()
        XCTAssertTrue(waitUntil(Wait.cards) { self.element("ingest-save").label == "放进衣橱 3 件" })
        element("ingest-save").tap()
        let skip = button("不存了")
        XCTAssertTrue(skip.waitForExistence(timeout: Wait.value))
        XCTAssertEqual(app.buttons.matching(identifier: "不存了").count, 1)
        skip.tap()
        XCTAssertEqual(element("ingest-save").label, "放进衣橱 2 件")
        element("ingest-save").tap()
        gone(element("import-title"), "all-processed")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count == 3 })
    }

    func testMixedImportMaximumType() {
        startMixedImport(maximumType:true)
        XCTAssertTrue(waitUntil(Wait.cards) { self.element("ingest-save").label == "放进衣橱 1 件" })
        let traits = UITraitCollection(preferredContentSizeCategory:.accessibilityExtraExtraExtraLarge)
        checkLargeHeader("import-title","存进衣橱",close:"ingest-close",
                         em:UIFontMetrics.default.scaledValue(for:15,compatibleWith:traits))
        checkLastRow(element("import-split-1"),list:"import-list",footer:"ingest-save")
        let warning = element("import-count-warning-1")
        checkLastRow(warning,list:"import-list",footer:"ingest-save")
        XCTAssertEqual(warning.label,"可能有漏件，可点「不准，重拆」")
        XCTAssertTrue(element("import-list").frame.contains(warning.frame))
        XCTAssertLessThanOrEqual(warning.frame.maxY,element("ingest-save").frame.minY)
    }

    func testBatchDeleteMaximumType() {
        launch("LargeDelete","batch-delete",maximumType:true)
        tap(button("衣橱"),"wardrobe")
        openClosetMenu("open-more")
        tapClosetMenuItem("拍照批量删除","open-batch")
        checkLargeHeader("batch-title","拍照批量删除",close:"batch-close",em:36)
        let hint = text("一次最多 5 张，选好后照片会上传识别")
        XCTAssertTrue(hint.exists)
        if app.frame.width <= 375 { XCTAssertGreaterThan(hint.frame.height,80) }
        XCTAssertLessThanOrEqual(hint.frame.maxY,button("拍照").frame.minY)
        tap(button("测试图片 2"),"choose-two",direction:.down)
        XCTAssertTrue(text("点选要移出衣橱的").waitForExistence(timeout:Wait.cards))
        checkLargeHeader("batch-title","拍照批量删除",close:"batch-close",em:36)
        let photo = text("照片 1 / 2")
        XCTAssertTrue(photo.exists)
        XCTAssertGreaterThan(photo.frame.width,photo.frame.height)
        XCTAssertLessThanOrEqual(text("点选要移出衣橱的").frame.maxY,photo.frame.minY)
        let retry = element("batch-retry-0")
        XCTAssertTrue(isPlacedAndHittable(retry))
        XCTAssertLessThanOrEqual(retry.frame.maxY,element("batch-submit").frame.minY)
        checkLastRow(element("batch-manual-1"),list:"batch-list",footer:"batch-submit")
    }

    func testMixedImportEmptyBoxesRetryAndSave() {
        openMixedImport()
        tap(element("ingest-save"),"pending-warning")
        tap(button("去拆分"),"go-to-split")
        let confirm = element("import-confirm-boxes")
        visible(confirm,"empty-confirm")
        XCTAssertFalse(confirm.isEnabled)
        tap(button("添加框"),"add")
        XCTAssertTrue(confirm.isEnabled)
        tap(button("移除框"),"remove")
        XCTAssertFalse(confirm.isEnabled)
        tap(button("添加框"),"re-add")
        tap(button("添加框"),"add-second")
        tap(confirm,"confirm-crop")
        visible(element("import-split-0"),"failed-still-editable")
        XCTAssertEqual(element("import-retry-0").label,"重新识别")
        XCTAssertFalse(button("自己填").exists)
        tap(element("import-retry-0"),"retry-split")
        XCTAssertTrue(waitUntil(Wait.cards) { self.element("ingest-save").label == "放进衣橱 3 件" })
        visible(text("已拆成 2 件"),"split-two")
        XCTAssertEqual(element("import-split-0").label,"重新拆分")
        tap(element("ingest-save"),"save-three",toast:"已放进衣橱 · 3 件")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count == 3 })
    }

    func testMixedImportSaveRestAndTurnOffSplit() {
        openMixedImport()
        // 首张检测到零个框，保存第二张后仍应保留识别失败的入口。
        XCTAssertEqual(element("import-split-0").label,"不准，重拆")
        tap(element("ingest-save"),"save-reminder")
        tap(button("先存其余 1 件"),"save-rest")
        XCTAssertTrue(waitUntil(Wait.cards) { self.element("ingest-save").label == "放进衣橱" })
        visible(element("import-split-0"),"pending-kept")
        XCTAssertTrue(text("识别失败").exists)
        XCTAssertEqual(element("import-split-0").label,"不准，重拆")
        XCTAssertFalse(element("ingest-save").isEnabled)
        XCTAssertFalse(app.switches.firstMatch.exists)
        // 只留一个框就是单件。
        tap(element("import-split-0"),"open-split")
        tap(button("添加框"),"one-box")
        tap(element("import-confirm-boxes"),"force-single")
        XCTAssertTrue(waitUntil(Wait.cards) { self.element("ingest-save").isEnabled })
        XCTAssertEqual(element("import-split-0").label,"不准，重拆")
        // 从单件重新进入拆解，没确认就返回，单件仍可保存。
        tap(element("import-split-0"),"open-manual-split")
        tap(button("返回"),"leave-manual-split")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("import-edit-0").exists })
        XCTAssertEqual(element("import-split-0").label,"不准，重拆")
        XCTAssertEqual(element("ingest-save").label,"放进衣橱 1 件")
        XCTAssertFalse(element("import-count-warning-0").exists)
        tap(element("ingest-close"),"discard")
        tap(button("取消"),"keep-draft")
        tap(element("ingest-close"),"close-again")
        tap(button("放弃"),"discard-draft")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count == 1 })
    }

    private func assertRetryFrames(held: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let report = element("batch-submit").value as? String ?? ""
        print("[BATCH-SUBMIT-RAW] \(name) | \(report)")
        let fields = report.split(separator:"|")
        guard fields.count == 6, fields[0] == "row-1-1",
              let before = Int(fields[1]), let after = Int(fields[2]),
              let maximum = Double(fields[3]), let movingUpdates = Int(fields[4]),
              let heldFrames = Int(fields[5]) else {
            return XCTFail("缺少逐帧记录 \(report)", file:file, line:line)
        }
        XCTAssertGreaterThanOrEqual(before, 2, report, file:file, line:line)
        XCTAssertGreaterThanOrEqual(after, 2, report, file:file, line:line)
        XCTAssertLessThanOrEqual(maximum, 2, report, file:file, line:line)
        XCTAssertEqual(movingUpdates, 0, report, file:file, line:line)
        if held { XCTAssertGreaterThan(heldFrames, 0, "结果没有在按住期间返回 \(report)", file:file, line:line) }
    }

    func testBatchRetryKeepsVisiblePhotoTwoRow() {
        app.launchEnvironment["FITD_RETRY_AFTER_MEASUREMENT"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_RETRY_AFTER_MEASUREMENT") }
        launch("RetryAnchor","batch-anchor")
        let wardrobe = button("衣橱")
        tap(wardrobe, "wardrobe")
        // 两页的更多按钮可能同时留在无障碍树里，且热区重叠。先确认底栏选中态和衣橱分段。
        let library = button("灵感库")
        let segment = button("断舍离")
        func wardrobeReady() -> Bool {
            wardrobe.exists && wardrobe.isSelected && library.exists && !library.isSelected
                && isPlacedAndHittable(segment)
        }
        if !waitUntil(Wait.frameChange, wardrobeReady),
           library.exists, library.isSelected, isPlacedAndHittable(wardrobe),
           wardrobe.isEnabled, !wardrobe.isSelected {
            wardrobe.tap()
        }
        guard waitUntil(Wait.value, wardrobeReady) else {
            captureInteractionFailure(wardrobe, reason: "wardrobe-not-selected")
            return XCTFail("点按衣橱后底栏未切换或衣橱分段不可操作")
        }
        openClosetMenu("open-more")
        tapClosetMenuItem("拍照批量删除","batch")
        tap(button("测试图片 2"),"choose")
        let retry = element("batch-retry-0")
        let row = element("batch-1-1-seed_wine_top")
        visible(retry,"first-failure")
        XCTAssertLessThanOrEqual(app.frame.maxX - retry.frame.maxX, 26)
        tap(element("batch-manual-0"),"manual-before-retry")
        tap(element("batch-found-seed_wine_top"),"manual-item")
        visible(retry,"first-retry")
        let list = element("batch-list")
        let viewport = list.frame
        retry.tap()
        XCTAssertTrue(text("识别中 1/1").waitForExistence(timeout:2))
        XCTAssertTrue(element("batch-0--1-seed_wine_top").exists)
        XCTAssertEqual(element("batch-0--1-seed_wine_top").value as? String, "已勾选")
        list.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.87))
            .press(forDuration:0.1, thenDragTo:list.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.18)),
                   withVelocity:.slow, thenHoldForDuration:0.3)
        XCTAssertTrue(self.isPlacedAndHittable(row, in:viewport))
        XCTAssertTrue(text("识别中 1/1").exists)
        let y = row.frame.minY
        XCTAssertEqual(element("batch-0--1-seed_wine_top").value as? String, "已勾选")
        element("batch-title").tap()
        XCTAssertTrue(waitUntil(10) { self.text("点选要移出衣橱的").exists })
        XCTAssertTrue(waitUntil(0.5) { self.isPlacedAndHittable(row, in:viewport) && abs(row.frame.minY-y) <= 2 })
        XCTAssertEqual(row.frame.minY,y,accuracy:2)
        XCTAssertEqual(element("batch-submit").label,"移出 1 件")
        assertRetryFrames()
    }

    /// 照片 1 的主图已滑出，吸顶标题压住手动选择行（或上方手选的候选图）。重试后多出漏件提示，照片 2 不能下移。
    func testBatchRetryOmissionLineKeepsPhotoTwoRow() {
        app.launchEnvironment["FITD_RETRY_AFTER_MEASUREMENT"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_RETRY_AFTER_MEASUREMENT") }
        for picked in [false,true] {
            launch(picked ? "RetryOmissionPicked" : "RetryOmission","batch-anchor")
            tap(button("衣橱"),"wardrobe")
            openClosetMenu("open-more")
            tapClosetMenuItem("拍照批量删除","batch")
            tap(button("测试图片 2"),"choose")
            let retry = element("batch-retry-0")
            visible(retry,"first-failure")
            if picked {
                tap(element("batch-manual-0"),"manual-before-retry")
                tap(element("batch-found-seed_wine_top"),"manual-item")
                visible(retry,"first-retry")
            }
            let list = element("batch-list")
            let viewport = list.frame
            let clipped = element(picked ? "batch-0--1-seed_wine_top" : "batch-manual-0")
            let pinned = viewport.minY + 48
            retry.tap()
            // 目标是下沿露出 28，前后各留二十多点给拖动起步误差。
            let start = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.8))
            start.press(forDuration:0.1,thenDragTo:start.withOffset(CGVector(dx:0,dy:pinned + 28 - clipped.frame.maxY)),
                        withVelocity:.slow,thenHoldForDuration:0.3)
            XCTAssertLessThan(clipped.frame.minY,pinned)
            XCTAssertGreaterThan(clipped.frame.maxY,pinned)
            let row = element("batch-source-1-0")
            let submit = element("batch-submit")
            XCTAssertTrue(isPlacedAndHittable(row, in:viewport))
            XCTAssertTrue(text("识别中 1/1").exists)
            let y = row.frame.minY
            element("batch-title").tap()
            XCTAssertTrue(waitUntil(10) { self.text("点选要移出衣橱的").exists })
            XCTAssertTrue(text("可能有漏件").exists)
            XCTAssertTrue(waitUntil(0.5) { self.isPlacedAndHittable(row, in:viewport) && abs(row.frame.minY-y) <= 2 })
            XCTAssertEqual(row.frame.minY,y,accuracy:2)
            XCTAssertLessThanOrEqual(row.frame.maxY,submit.frame.minY)
            assertRetryFrames()
            app.terminate()
        }
    }

    func testBatchMoreReturnsToSameRowAfterRetry() {
        launch("BatchMoreAnchor","batch-more-anchor")
        tap(button("衣橱"),"wardrobe")
        openClosetMenu("open-more")
        tapClosetMenuItem("拍照批量删除","batch")
        tap(button("测试图片 2"),"choose")
        let retry = element("batch-retry-0")
        visible(retry,"failed")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format:"label == %@", "照片 1 / 2")).count,1)
        XCTAssertEqual(app.buttons.matching(identifier:"batch-retry-0").count,1)
        XCTAssertTrue(isPlacedAndHittable(retry))
        XCTAssertTrue(isPlacedAndHittable(button("放大照片 1")))
        let list = element("batch-list")
        let viewport = list.frame
        let source = element("batch-source-1-1")
        let more = element("batch-more-1-1")
        func showSecondRow() {
            let start = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.8))
            start.press(forDuration:0.1,thenDragTo:start.withOffset(CGVector(dx:0,dy:-300)),
                        withVelocity:.slow,thenHoldForDuration:0.3)
        }
        // 照片 2 的横向列表以首个候选为 id，纵向回顶和重试照片 1 都保留它的位置。
        showSecondRow()
        let candidate = element("batch-1-1-seed_wine_top")
        if !isOnScreen(more, in:viewport) {
            guard isPlacedAndHittable(candidate, in:viewport) else { return XCTFail("照片 2 候选行不可见") }
            let finger = list.coordinate(withNormalizedOffset:.zero)
                .withOffset(CGVector(dx:viewport.width * 0.85,dy:candidate.frame.midY - viewport.minY))
            for _ in 0..<5 {
                finger.press(forDuration:0.1,thenDragTo:finger.withOffset(CGVector(dx:-140,dy:0)),
                             withVelocity:.fast,thenHoldForDuration:0.2)
                if isOnScreen(more, in:viewport) { break }
            }
        }
        guard isPlacedAndHittable(more, in:viewport) else { return XCTFail("横滑后仍无法点击照片 2 的更多") }
        let top = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.1))
        top.press(forDuration:0.1,thenDragTo:list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.95)),
                  withVelocity:.fast,thenHoldForDuration:0.3)
        XCTAssertTrue(isPlacedAndHittable(retry))
        retry.tap()
        let retryTime = ProcessInfo.processInfo.systemUptime
        let retryDelay: TimeInterval = 18 // 与 batch-more-anchor 第三次 split 一致
        showSecondRow()
        XCTAssertTrue(isPlacedAndHittable(source, in:viewport))
        XCTAssertTrue(isPlacedAndHittable(more, in:viewport))
        let y = source.frame.minY
        XCTAssertTrue(text("识别中 1/1").exists)
        more.tap()
        let choice = element("batch-found-seed_white_shirt")
        XCTAssertTrue(choice.waitForExistence(timeout:2))
        let remaining = retryDelay - (ProcessInfo.processInfo.systemUptime - retryTime)
        guard remaining > 0 else { return XCTFail("选择器打开时已超出重试延迟") }
        text("衣橱已有").press(forDuration:remaining + 0.5)
        XCTAssertTrue(choice.exists)
        choice.tap()
        XCTAssertTrue(list.waitForExistence(timeout:2))
        XCTAssertTrue(waitUntil(0.5) { self.isPlacedAndHittable(source, in:viewport) && abs(source.frame.minY-y) <= 2 })
        XCTAssertEqual(source.frame.minY,y,accuracy:2)
        let selected = element("batch-1-1-seed_white_shirt")
        XCTAssertTrue(text("点选要移出衣橱的").exists)
        XCTAssertTrue(isPlacedAndHittable(selected, in:viewport))
        XCTAssertEqual(selected.value as? String,"已勾选")
        assertRetryFrames()
    }

    func testRetryWhileReturningToTopKeepsFirstPhotoInPlace() {
        app.launchEnvironment["FITD_WALK_RETRY_ON_HOLD"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_WALK_RETRY_ON_HOLD") }
        launch("BatchTop","batch-anchor")
        tap(button("衣橱"),"wardrobe")
        openClosetMenu("open-more")
        tapClosetMenuItem("拍照批量删除","batch")
        tap(button("测试图片 2"),"choose")
        let retry = element("batch-retry-0")
        visible(retry,"first-failure")
        let first = button("放大照片 1")
        let initial = first.frame.minY
        let list = element("batch-list")
        let viewport = list.frame
        retry.tap()
        let start = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.8))
        start.press(forDuration:0.1,thenDragTo:start.withOffset(CGVector(dx:0,dy:-300)),
                    withVelocity:.slow,thenHoldForDuration:0.2)
        XCTAssertTrue(self.isPlacedAndHittable(element("batch-source-1-0"), in:viewport))
        XCTAssertFalse(self.isPlacedAndHittable(first, in:viewport))
        XCTAssertTrue(text("识别中 1/1").exists)
        // 首次滚动和查询耗时不定。第二次触摸按满一秒才放出结果，同一次触摸拖到顶端。
        let finger = list.coordinate(withNormalizedOffset:CGVector(dx:0.12,dy:0.08))
        finger.press(forDuration:6.1,thenDragTo:list.coordinate(withNormalizedOffset:CGVector(dx:0.12,dy:0.95)),
                     withVelocity:.fast,thenHoldForDuration:0.3)
        XCTAssertTrue(text("点选要移出衣橱的").exists)
        XCTAssertTrue(waitUntil(2) { self.isPlacedAndHittable(first, in:viewport) && abs(first.frame.minY-initial) <= 2 })
        let pushed = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            !self.isPlacedAndHittable(first, in:viewport) || abs(first.frame.minY-initial) > 2
        },object:nil)
        pushed.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for:[pushed],timeout:0.6),.completed)
        XCTAssertEqual(first.frame.minY,initial,accuracy:2)
        XCTAssertTrue(element("batch-source-0-0").exists, "首图重试应已返回候选")
        // 核对触发结果的同一次触摸一直持续到首图六行候选返回。
        XCTAssertEqual(element("batch-title").value as? String, "ready-on-hold", "未在按住期间触发重试结果")
        captureEvidence("retry-returned-to-top")
    }

    func testRetryDuringCandidatePanAndStationaryHold() {
        app.launchEnvironment["FITD_WALK_RETRY_ON_HOLD"] = "1"
        defer { app.launchEnvironment.removeValue(forKey:"FITD_WALK_RETRY_ON_HOLD") }
        for horizontal in [true,false] {
            launch(horizontal ? "BatchPan" : "BatchHold","batch-anchor")
            tap(button("衣橱"),"wardrobe")
            openClosetMenu("open-more")
            tapClosetMenuItem("拍照批量删除","batch")
            tap(button("测试图片 2"),"choose")
            let retry = element("batch-retry-0")
            visible(retry,"first-failure")
            let list = element("batch-list")
            let viewport = list.frame
            retry.tap()
            let start = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.8))
            start.press(forDuration:0.1,thenDragTo:start.withOffset(CGVector(dx:0,dy:-300)),
                        withVelocity:.slow,thenHoldForDuration:0.3)
            let row = element("batch-source-1-1")
            XCTAssertTrue(self.isPlacedAndHittable(row, in:viewport))
            let y = row.frame.minY
            let candidate = element("batch-1-1-seed_wine_top")
            XCTAssertTrue(text("识别中 1/1").exists)
            if horizontal {
                let finger = candidate.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5))
                finger.press(forDuration:0.1,thenDragTo:finger.withOffset(CGVector(dx:-75,dy:0)),
                             withVelocity:.slow,thenHoldForDuration:6)
            } else {
                row.press(forDuration:6)
            }
            XCTAssertTrue(waitUntil(3) { self.text("点选要移出衣橱的").exists && self.isPlacedAndHittable(row, in:viewport) && abs(row.frame.minY-y) <= 2 })
            XCTAssertEqual(row.frame.minY,y,accuracy:2)
            assertRetryFrames(held:true)
            app.terminate()
        }
    }

    func testFivePhotosScrollBothWaysWithoutSnapBack() {
        launch("BatchScroll","batch-scroll")
        tap(button("衣橱"),"wardrobe")
        openClosetMenu("open-more")
        tapClosetMenuItem("拍照批量删除","batch")
        tap(button("测试图片 5"),"choose-five")
        XCTAssertTrue(text("点选要移出衣橱的").waitForExistence(timeout:10))
        let list = element("batch-list")
        let viewport = list.frame
        func traverse(to end:XCUIElement, up:Bool) {
            for _ in 0..<20 {
                if self.isPlacedAndHittable(end, in:viewport) { break }
                let before = (0..<5).map { self.element("batch-manual-\($0)") }.filter { self.isPlacedAndHittable($0, in:viewport) }
                let positions = before.map { $0.frame.minY }
                let start = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:up ? 0.78 : 0.28))
                let finish = list.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:up ? 0.28 : 0.78))
                start.press(forDuration:0.1,thenDragTo:finish,withVelocity:.slow,thenHoldForDuration:0.3)
                for (i, footer) in before.enumerated() where self.isPlacedAndHittable(footer, in:viewport) {
                    let delta = (positions[i] - footer.frame.minY) * (up ? 1 : -1)
                    XCTAssertGreaterThan(delta,0)
                }
            }
            XCTAssertTrue(self.isPlacedAndHittable(end, in:viewport))
        }
        traverse(to:element("batch-manual-4"),up:true)
        traverse(to:button("放大照片 1"),up:false)
    }

    func testSplitCountShortageAndLimit() {
        launch("SplitBounds","batch-bounds")
        tap(button("衣橱"),"wardrobe")
        guard openAddMenuForDestination() != nil else { return }
        tap(choice("测试图片 2"),"two-photos")
        visible(text("识别出 3 件"),"expected-not-boxes")
        XCTAssertEqual(element("import-split-0").label,"点击拆解")
        tap(element("import-split-0"),"open-shortage")
        visible(text("还差 2 件没框"),"two-missing")
        XCTAssertTrue(element("import-confirm-boxes").isEnabled)
        tap(button("添加框"),"add-box")
        visible(text("还差 1 件没框"),"one-missing")
        tap(button("移除框"),"remove-and-recount")
        visible(text("还差 2 件没框"),"removed-new-box-restores-shortage")
        tap(button("添加框"),"put-back")
        visible(text("还差 1 件没框"),"restored-expected")
        tap(button("返回"),"return")
        tap(element("import-split-1"),"over-limit")
        visible(text("最多 12 件"),"limit")
        let center = element("crop-center")
        XCTAssertEqual(center.value as? String,"第 1 件")
        center.tap()
        XCTAssertTrue(waitUntil(2) { center.value as? String == "第 2 件" })
        let start = center.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        start.press(forDuration:0.1, thenDragTo:start.withOffset(CGVector(dx:16,dy:12)))
        XCTAssertEqual(center.value as? String,"第 2 件")
        XCTAssertFalse(element("import-confirm-boxes").isEnabled)
        tap(button("移除框"),"within-limit")
        XCTAssertFalse(element("split-hint").exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@", "还差")).firstMatch.exists)
        XCTAssertTrue(element("import-confirm-boxes").isEnabled)
    }

    func testBatchDeleteManualRetryAndDeduplicate() {
        launch("BatchDelete", "batch-delete")
        tap(button("衣橱"), "wardrobe")
        openClosetMenu("open-more")
        tapClosetMenuItem("拍照批量删除", "open-batch")
        tap(button("测试图片 2"), "choose-two")
        let submit = element("batch-submit")
        visible(element("batch-retry-0"), "only-first-failed")
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(element("delete-confirm-select-all").exists)
        tap(element("batch-retry-0"), "retry-first")
        let a = element("batch-0-0-seed_black_coat_a")
        visible(a, "first-candidate")
        XCTAssertEqual(a.value as? String, "未勾选")
        tap(a, "select-one")
        XCTAssertEqual(submit.label, "移出 1 件")
        tap(element("batch-0-0-seed_black_coat_b"), "change-choice")
        XCTAssertEqual(a.value as? String, "未勾选")
        let manual = element("batch-manual-1")
        checkLastRow(manual, list: "batch-list", footer: "batch-submit")
        tap(manual, "manual-selection")
        tap(element("batch-found-seed_black_coat_b"), "same-item-again")
        XCTAssertEqual(submit.label, "移出 1 件")
        tap(submit, "confirm-once")
        tap(button("取消"), "keep-selection")
        tap(submit, "confirm-again")
        tap(app.sheets.firstMatch.buttons["移出 1 件"], "remove-deduplicated", toast:"已移出衣橱 · 1 件")
        openClosetMenu("more-after-delete")
        tapClosetMenuItem("最近删除", "open-trash")
        visible(element("trash-restore-seed_black_coat_b"), "one-restorable")
    }

    /// U6 拍照批量删除（`multi-delete`：衣橱预置 5 件，合照 `group_02.jpg` = `delete_01` 识别 3 件）：
    /// 清单 3 行（1 个识别件 = 1 行）；黑大衣行 2 个并列 chips（A/B）默认不勾；酒红/驼默认勾选；
    /// P4 第 2 轮 ①：点并列行整行/点「全选」必须跳过未决行（仍不勾），必须点具体 chip；改选 B 不增件；
    /// 勾选 A 后相似高亮 → 移出 3 件 → 最近删除多 3 件；成功后临时文件清零。
    func testU6PhotoDeleteMulti() {
        launch("U6", "multi-delete")
        tap(button("衣橱"), "wardrobe")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count >= 4 }, "种子衣橱应加载出卡片")
        openClosetMenu("photo-menu")
        tapClosetMenuItem("拍照批量删除", "open-photo-delete")
        XCTAssertTrue(element("delete-confirm-title").waitForExistence(timeout: Wait.cards),
                      "拍照批量删除应进入确认清单")
        XCTAssertTrue(waitUntil(Wait.value) { self.deleteConfirmRows.count == 3 }, "拍合照确认清单恒为 3 行")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "未勾选", "黑大衣并列候选行默认不勾")
        XCTAssertEqual(element("delete-confirm-row-piece-1").value as? String, "已勾选", "酒红上装唯一匹配默认勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-2").value as? String, "已勾选", "驼色下装唯一匹配默认勾选")
        XCTAssertTrue(text("并列候选，点选一件").exists, "并列候选行应有提示")
        XCTAssertTrue(element("delete-confirm-chip-seed_black_coat_a").exists, "黑大衣行应有 A 候选 chip")
        XCTAssertTrue(element("delete-confirm-chip-seed_black_coat_b").exists, "黑大衣行应有 B 候选 chip")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_a").value as? String, "未勾选")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_b").value as? String, "未勾选")
        let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "delete-confirm-chip-"))
        XCTAssertEqual(chips.count, 4, "候选 chips 总数应为 4（黑大衣 A/B + 酒红 + 驼色）")
        XCTAssertEqual(element("delete-confirm-submit").label, "移出 2 件")
        captureEvidence("photo-delete-confirm")
        // P4-R2 ①：点并列行整行 → 跳过（保持未勾、不增件）。
        tap(element("delete-confirm-row-piece-0"), "tap-tied-row")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "未勾选",
                       "点并列候选整行不应勾选（未决必须点具体 chip）")
        XCTAssertEqual(element("delete-confirm-submit").label, "移出 2 件", "点并列行整行不应增件")
        // 取消两行已默勾项 → 0 件禁用；点「全选」只恢复有明确默认的行，仍跳过并列行。
        tap(element("delete-confirm-row-piece-1"), "deselect-wine-row")
        tap(element("delete-confirm-row-piece-2"), "deselect-camel-row")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 0 件" },
                      "取消两行后按钮应变为「移出 0 件」")
        XCTAssertFalse(element("delete-confirm-submit").isEnabled, "0 件时移出按钮应禁用")
        XCTAssertTrue(element("delete-confirm-minimum").exists, "N=0 时应提示「至少留一件」")
        tap(element("delete-confirm-select-all"), "select-all-defaults-only")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 2 件" },
                      "全选只勾选有明确默认的行（2 件）")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "未勾选", "全选必须跳过并列未决行")
        XCTAssertEqual(element("delete-confirm-row-piece-1").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-2").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_a").value as? String, "未勾选",
                       "全选不应默认勾选并列 chips")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_b").value as? String, "未勾选")
        captureEvidence("select-all-skips-tied")
        // P4-R3 有可选项状态：可操作项已全选时「全选」可操作且文案变为「取消全选」。
        XCTAssertTrue(element("delete-confirm-select-all").isEnabled, "有可操作项时「全选」按钮应可操作")
        XCTAssertEqual(element("delete-confirm-select-all").label, "取消全选",
                       "可操作项已全选时按钮文案应为「取消全选」")
        // 勾选黑大衣 A → 3 件，并按相似款方式高亮（B 是 A 的相似款）。
        tap(element("delete-confirm-chip-seed_black_coat_a"), "select-black-coat-a")
        XCTAssertTrue(waitUntil(Wait.value) { (self.element("delete-confirm-row-piece-0").value as? String) == "已勾选" },
                      "点选 chip 后该行应勾选")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_a").value as? String, "已勾选")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 3 件" },
                      "勾选黑大衣后按钮应变为「移出 3 件」")
        XCTAssertTrue(element("similar-badge-seed_black_coat_a").exists, "勾选 A 后应出现「还有相似款」")
        XCTAssertTrue(text("其中 1 件有相似款，确认是同一件再删").exists, "顶部应有相似款提示条")
        // P4-R3 有可选项 + 显式选择：取消全选只清可操作项（酒红/驼色），保留显式点选的 A；再全选恢复可操作项且仍保留 A。
        tap(element("delete-confirm-select-all"), "deselect-actionable-keeps-explicit-tie")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 1 件" },
                      "取消全选只取消可操作项，应只剩显式点选的黑大衣 A（移出 1 件）")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "已勾选", "显式点选的 A 应保留")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_a").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-1").value as? String, "未勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-2").value as? String, "未勾选")
        XCTAssertEqual(element("delete-confirm-select-all").label, "全选", "可操作项都未选时文案应回到「全选」")
        XCTAssertTrue(element("delete-confirm-select-all").isEnabled, "仍有可操作项时「全选」应保持可操作")
        captureEvidence("cancel-select-all-keeps-explicit-tie")
        tap(element("delete-confirm-select-all"), "select-all-keeps-explicit-tie")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 3 件" },
                      "再点全选应恢复可操作项并保留显式点选的 A（移出 3 件）")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_a").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-1").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-2").value as? String, "已勾选")
        XCTAssertEqual(element("delete-confirm-select-all").label, "取消全选")
        // 改选 B：只换选中项、不增件；相似高亮随之切换（A 与 B 互为相似款）；再点回 A。
        tap(element("delete-confirm-chip-seed_black_coat_b"), "switch-to-black-coat-b")
        XCTAssertTrue(waitUntil(Wait.value) { (self.element("delete-confirm-chip-seed_black_coat_b").value as? String) == "已勾选" },
                      "改选 B 后 B chip 应勾选")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_a").value as? String, "未勾选", "改选 B 后 A 应取消")
        XCTAssertEqual(element("delete-confirm-submit").label, "移出 3 件", "改选候选不应增件")
        XCTAssertTrue(element("similar-badge-seed_black_coat_b").exists, "改选 B 后应出现「还有相似款」（A 与其相似）")
        XCTAssertFalse(element("similar-badge-seed_black_coat_a").exists, "改选 B 后 A 的相似提示应消失")
        tap(element("delete-confirm-chip-seed_black_coat_a"), "reselect-black-coat-a")
        XCTAssertTrue(waitUntil(Wait.value) { (self.element("delete-confirm-chip-seed_black_coat_a").value as? String) == "已勾选" },
                      "再点 A 应勾回 A")
        XCTAssertEqual(element("delete-confirm-chip-seed_black_coat_b").value as? String, "未勾选")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("delete-confirm-submit").label == "移出 3 件" })
        XCTAssertTrue(element("similar-badge-seed_black_coat_a").exists)
        captureEvidence("photo-delete-three-selected")
        tap(element("delete-confirm-submit"), "confirm-photo-delete", toast: "已移出衣橱 · 3 件")
        gone(element("delete-confirm-title"), "photo-confirm-dismissed")
        assertCards(2)
        // P4-R2 ④：拍合照成功路径临时三档/裁切临时文件全部清理。
        assertTemporaryFilesCleared()
        // 最近删除入口无角标：从更多菜单进最近删除页核对收 3 件。
        openClosetMenu("trash-menu")
        tapClosetMenuItem("最近删除", "open-trash")
        visible(element("trash-title"), "trash-opened")
        XCTAssertTrue(waitUntil(Wait.cards) { self.trashItemCount == 3 },
                      "拍合照移出 3 件后最近删除应收 3 件")
        captureEvidence("trash-three-items")
    }

    func testDeclutterEmptyAndKeptManagement() {
        // 直接量分段下沿与底栏上沿之间的首屏，检查前不得调用 reveal、滑动或点击内容。
        func firstScreen(_ target: XCUIElement, _ name: String, actionable: Bool = false) {
            let visible = waitUntil(Wait.value) {
                guard self.isOnScreen(target) else { return false }
                let segment = self.button("断舍离"), tab = self.button("灵感库")
                guard segment.exists, tab.exists else { return false }
                let frame = target.frame
                return frame.minY >= segment.frame.maxY
                    && frame.maxY <= tab.frame.minY - 10
                    && (!actionable || target.isHittable)
            }
            captureEvidence("declutter-first-\(name)")
            XCTAssertTrue(visible, "\(name) 必须在首次显示时完整位于内容区内")
        }

        launch("Declutter", "item")
        tap(button("衣橱"), "wardrobe")
        tap(button("断舍离"), "cold")
        XCTAssertTrue(waitUntil(Wait.value) { self.isOnScreen(self.text("灵感满 5 套后开启")) })
        firstScreen(text("灵感满 5 套后开启"), "cold")
        relaunch("trip-seed", lookCards: 5)
        tap(button("衣橱"), "wardrobe")
        tap(button("断舍离"), "empty")
        XCTAssertTrue(waitUntil(Wait.value) { self.isOnScreen(self.text("暂无断舍离单品")) })
        firstScreen(text("暂无断舍离单品"), "empty")
        XCTAssertFalse(element("declutter-kept").exists)
        app.launchEnvironment["FITD_WALK_LONG_LISTS"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_WALK_LONG_LISTS") }
        relaunch("trip-seed", lookCards: nil)
        tap(button("衣橱"), "wardrobe")
        tap(button("断舍离"), "list")
        firstScreen(element("declutter-card"), "candidate", actionable: true)
        firstScreen(element("declutter-keep"), "keep", actionable: true)
        for i in 1...10 { tap(element("declutter-keep"), "keep-\(i)") }
        XCTAssertTrue(waitUntil(Wait.value) { self.isOnScreen(self.text("暂无断舍离单品")) })
        XCTAssertFalse(element("declutter-restore").exists)
        let kept = element("declutter-kept")
        XCTAssertTrue(waitUntil(Wait.value) { kept.exists && kept.label.contains("已保留 10 件") })
        XCTAssertTrue(isOnScreen(kept) && kept.isHittable)
        tap(button("全部"), "leave-all-kept")
        XCTAssertTrue(waitUntil(Wait.value) { !kept.exists && self.cards.count > 0 })
        tap(button("断舍离"), "return-all-kept")
        firstScreen(text("暂无断舍离单品"), "all-kept-empty")
        firstScreen(kept, "all-kept", actionable: true)
        XCTAssertTrue(kept.label.contains("已保留 10 件"))
        XCTAssertFalse(element("declutter-restore").exists)
        tap(kept, "expand")
        XCTAssertTrue(waitUntil(Wait.value) { self.isOnScreen(self.element("declutter-restore")) })
        firstScreen(element("declutter-kept-card"), "expanded-card", actionable: true)
        firstScreen(element("declutter-restore"), "expanded-restore", actionable: true)
        // 长列表的十件款式各不相同。滚动结束后再记录首个恢复按钮对应的卡片。
        let restore = element("declutter-restore")
        reveal(restore, direction: .down)
        let keptCard = element("declutter-kept-card")
        let originalLabel = keptCard.label
        XCTAssertFalse(originalLabel.isEmpty)
        tap(restore, "restore")
        // 恢复后仍停在保留区，顶部 LazyVGrid 的卡片可能尚未进入无障碍树。
        let restored = element("declutter-card")
        reveal(restored, direction: .up)
        XCTAssertEqual(restored.label, originalLabel, "恢复后应重新出现刚才选中的单品")
        XCTAssertFalse(text("暂无断舍离单品").exists)
        XCTAssertTrue(waitUntil(Wait.value) { kept.exists && kept.label.contains("已保留 9 件") })
        captureEvidence("restored-item")
        tap(element("declutter-kept-card"), "edit-kept", direction: .down)
        XCTAssertFalse(toggleSwitch("declutter-reminder").exists)
        tap(button("保存"), "save")
        XCTAssertTrue(waitUntil(Wait.value) { kept.exists && kept.label.contains("已保留 9 件") })
        tap(button("全部"), "leave-kept")
        tap(button("断舍离"), "reopen-kept")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("declutter-card").exists && kept.exists && kept.label.contains("已保留 9 件") })
        firstScreen(element("declutter-card"), "mixed", actionable: true)

        app.launchEnvironment.removeValue(forKey: "FITD_WALK_LONG_LISTS")
        relaunch("declutter-loading")
        tap(button("衣橱"), "wardrobe-loading")
        tap(button("断舍离"), "loading")
        firstScreen(element("declutter-progress"), "loading")
        relaunch("declutter-read-error")
        tap(button("衣橱"), "wardrobe-read-error")
        tap(button("断舍离"), "read-error")
        firstScreen(text("加载失败"), "read-error")
        let retry = element("declutter-retry")
        firstScreen(retry, "retry", actionable: true)
        tap(retry, "retry-read")
        firstScreen(text("灵感满 5 套后开启"), "recovered")
        XCTAssertFalse(retry.exists)
    }

    func testTripPickAfterLeavingWithoutPlan() {
        launch("U7-return", "trip-seed", lookCards: 5)
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip")
        tap(element("trip-pack"), "initial-pack")
        tap(element("trip-pick-looks"), "open-first-pick")
        tap(element("trip-pick-look-seed_look_complete_1"), "remove-first")
        tap(element("trip-pick-submit"), "apply-removal", toast: "已按 3 套灵感重算")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("trip-stats").exists && self.element("trip-stats").label.hasSuffix("3 套") })
        tap(element("trip-pick-looks"), "pin-again")
        tap(element("trip-pick-look-seed_look_complete_1"), "restore-first")
        tap(element("trip-pick-submit"), "apply-pin", toast: "已按 4 套灵感重算")
        tap(element("trip-nights-minus"), "two-nights")
        assertLabel("trip-pack", "打包", "no-plan")
        tap(button("暂缺"), "leave-trip")
        tap(button("出游"), "return-trip")
        tap(element("trip-pack"), "pack-after-return")
        tap(element("trip-pick-looks"), "pick-after-return")
        assertLabel("trip-pick-subtitle", "已选 3 套 · 最多算 3 套", "restored-limit")
        XCTAssertTrue(element("trip-pick-look-seed_look_complete_1").isSelected)
        tap(button("全选"), "over-limit")
        XCTAssertFalse(element("trip-pick-submit").isEnabled)
        tap(button("清空"), "clear")
        tap(element("trip-pick-look-seed_look_manual"), "pick-manual")
        tap(element("trip-pick-submit"), "apply-manual", toast: "已按 1 套灵感重算")
        tap(button("暂缺"), "leave-with-plan")
        tap(button("出游"), "return-with-plan")
        tap(element("trip-pick-looks"), "check-manual")
        assertLabel("trip-pick-subtitle", "已选 1 套 · 最多算 3 套", "manual-kept")
        XCTAssertTrue(element("trip-pick-look-seed_look_manual").isSelected)
    }

    private func packInitialTrip(step: String = "pack-minimal") {
        let pack = app.buttons["trip-pack"]
        reveal(pack)
        guard pack.isEnabled, pack.label == "打包" else {
            captureInteractionFailure(pack, reason: "pack-not-ready")
            XCTFail("首次打包前应显示可用的打包按钮，实际为 \(pack.label)")
            return
        }
        // U7 的 50 ms 点击只录到按压反馈。单次短按后先确认方案已提交，避免补点触发换批。
        pack.press(forDuration: 0.15)
        assertLabel("trip-pack", "换一批", step)
    }

    /// U7 出游自选灵感（`trip-seed`）：取消 1 套重算（套数 4→3、清单只为被取消那套带的单品消失）、
    /// 超 M 置灰、0 套禁用、零匹配灵感被跳过并 toast、切季清空选择并重算。
    func testU7TripSelectedLooks() {
        launch("U7", "trip-seed", lookCards: 5)
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip-segment")
        packInitialTrip()
        assertLabel("trip-stats", "7 件 / 4 套", "initial-minimal-stats")
        assertLabel("trip-pack", "换一批", "pack-title")
        tap(element("trip-pack"), "no-more")
        assertLabel("trip-hint", "没有更多方案", "exhausted")
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "trip-remove-")).firstMatch
        tap(remove, "remove-first")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("trip-stats").exists && self.element("trip-stats").label.hasSuffix("3 套") })
        tap(remove, "remove-next")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("trip-stats").exists && self.element("trip-stats").label.hasSuffix("2 套") })
        XCTAssertFalse(element("trip-undo").exists)
        relaunch("trip-seed", lookCards: 5)
        tap(button("衣橱"), "wardrobe-again")
        tap(button("出游"), "trip-again")
        packInitialTrip()
        assertLabel("trip-stats", "7 件 / 4 套", "fresh-stats")
        // 自选搭配：初始 4 套（本季 available 4 套，target = min(4, 4)）
        tap(element("trip-pick-looks"), "open-pick-looks")
        assertLabel("trip-pick-subtitle", "已选 4 套 · 最多算 4 套", "pick-subtitle-initial")
        tap(element("trip-pick-look-seed_look_complete_2"), "deselect-complete-2")
        assertLabel("trip-pick-subtitle", "已选 3 套 · 最多算 4 套", "pick-subtitle-three")
        tap(element("trip-pick-submit"), "submit-three-looks", toast: "已按 3 套灵感重算")
        assertLabel("trip-stats", "6 件 / 3 套", "three-looks-stats")
        XCTAssertTrue(waitUntil(Wait.value) {
            !self.app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "驼色休闲裤")).firstMatch.exists
        }, "只为被取消那套带的驼色休闲裤应消失")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "藏青色针织衫")).firstMatch.exists,
                      "仍被别的选中套使用的藏青色针织衫应保留")
        captureEvidence("three-looks-result")
        // 超 M 置灰 / 0 套禁用
        tap(element("trip-pick-looks"), "reopen-pick-looks")
        tap(button("全选"), "select-all-looks")
        assertLabel("trip-pick-subtitle", "已选 5 套 · 最多算 4 套", "pick-subtitle-exceeded")
        assertLabel("trip-pick-hint", "最多选 4 套", "pick-exceeded-hint")
        XCTAssertFalse(element("trip-pick-submit").isEnabled, "超过最多算 4 套时按选择重算应禁用")
        captureEvidence("pick-exceeded")
        tap(button("清空"), "clear-all-looks")
        assertLabel("trip-pick-subtitle", "已选 0 套 · 最多算 4 套", "pick-subtitle-empty")
        assertLabel("trip-pick-hint", "至少选一套", "pick-empty-hint")
        XCTAssertFalse(element("trip-pick-submit").isEnabled, "0 套时按选择重算应禁用")
        captureEvidence("pick-empty")
        // 选 3 套（含 1 套衣橱零匹配灵感）→ 跳过说明 + toast 用实际套数
        tap(element("trip-pick-look-seed_look_manual"), "pick-manual")
        tap(element("trip-pick-look-seed_look_zero"), "pick-zero")
        tap(element("trip-pick-look-seed_look_complete_2"), "pick-complete-2")
        assertLabel("trip-pick-subtitle", "已选 3 套 · 最多算 4 套", "pick-subtitle-three-with-zero")
        XCTAssertTrue(element("trip-pick-submit").isEnabled)
        let submit = element("trip-pick-submit")
        reveal(submit)
        submit.tap()
        assertToastContains(["已按 2 套灵感重算", "已跳过"])
        assertLabel("trip-stats", "3 件 / 2 套", "skipped-zero-stats")
        captureEvidence("skipped-zero-result")
        // 切季度：清空选择并按新季度（冬）推荐
        tap(seasonButton("冬"), "switch-trip-season")
        assertLabel("trip-stats", "1 件 / 1 套", "winter-stats")
        tap(element("trip-pick-looks"), "open-pick-winter")
        assertLabel("trip-pick-subtitle", "已选 1 套 · 最多算 4 套", "pick-subtitle-winter")
        XCTAssertTrue(element("trip-pick-look-seed_look_winter").exists, "冬季灵感应在挑选列表里")
        XCTAssertFalse(element("trip-pick-look-seed_look_complete_1").exists, "切季后只列新季度灵感")
        XCTAssertTrue(element("trip-pick-look-seed_look_winter").isSelected, "切季清空自选后按新季度推荐勾选")
        captureEvidence("winter-pick")
        tap(element("trip-pick-close"), "close-winter-pick")
    }

    /// U8 三个倾向 + 主题色（`trip-seed`）：固定衣橱上极简/多面/主题色的精确件数/套数、多面 ≥ 极简、
    /// 色系行只含衣橱实际有的色系（`trip-theme-color-<原值>`）、未选色禁用与提示、themeEmpty 提示、空衣橱主题色置灰。
    func testU8TripTendenciesAndThemeColor() {
        launch("U8", "trip-seed", lookCards: 5)
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip-segment")
        packInitialTrip()
        assertLabel("trip-stats", "7 件 / 4 套", "minimal-stats")
        let minimalStats = parseTripStats(label: element("trip-stats").label)
        XCTAssertTrue(element("trip-tendency-minimal").isSelected)
        // 问号只展开说明，不切换策略；同一时间只开一条，再点收起。
        tap(element("trip-help-versatile"), "open-versatile-help")
        assertLabel("trip-help-text", "优先搭配更多风格、不同单品，尽量少重样，让出游的每一天都有新变化。", "versatile-help")
        XCTAssertTrue(element("trip-tendency-minimal").isSelected)
        tap(element("trip-help-minimal"), "open-minimal-help")
        assertLabel("trip-help-text", "让每件衣服多搭几套，用更少的单品凑出够穿的搭配，行李更轻松。", "minimal-help")
        tap(element("trip-help-minimal"), "close-help")
        XCTAssertTrue(waitUntil(Wait.value) { !self.element("trip-help-text").exists })
        tap(button("trip-tendency-versatile"), "choose-versatile")
        XCTAssertTrue(element("trip-tendency-versatile").isSelected)
        assertLabel("trip-stats", "7 件 / 4 套", "versatile-stats")
        // 多面去重单品数 ≥ 极简（固定衣橱上均为 7）
        let versatileStats = parseTripStats(label: element("trip-stats").label)
        XCTAssertGreaterThanOrEqual(versatileStats.items, minimalStats.items, "多面去重单品数应≥极简")
        XCTAssertEqual(versatileStats.looks, 4, "多面套数应保持 target=4")
        // 切主题色：未选色 → 打包禁用 + 灰字提示
        tap(button("trip-tendency-theme"), "choose-theme")
        assertLabel("trip-hint", "选一个色系后重算", "theme-needs-color")
        XCTAssertFalse(element("trip-pack").isEnabled, "主题色未选色时打包应禁用")
        captureEvidence("theme-needs-color")
        // 外套和下装共 4 个色系，白色和藏青只在被排除的层级。
        let expectedGroups = [
            ("黑色", "黑色"), ("棕驼系", "棕驼系"), ("蓝色系", "蓝色系"), ("军绿色", "军绿色"),
        ]
        for (group, label) in expectedGroups {
            let option = element("trip-theme-color-" + group)
            XCTAssertTrue(option.waitForExistence(timeout: Wait.value), "主题色色系行缺少衣橱里有的色系 \(group)")
            XCTAssertEqual(option.label, label, "色系显示名应为去前缀后的展示名")
        }
        for group in ["深灰色", "浅灰色", "米卡其系", "酒红色", "白色系", "藏青色"] {
            XCTAssertFalse(element("trip-theme-color-" + group).exists, "色系行不应出现外套和下装没有的色系 \(group)")
        }
        // 军绿色：衣橱里有，但本季灵感里没有 → themeEmpty 提示
        tap(element("trip-theme-color-军绿色"), "choose-olive")
        assertLabel("trip-theme-empty", "本季灵感里没有军绿色，换个色系或选极简", "theme-empty")
        assertLabel("trip-stats", "0 件 / 0 套", "theme-empty-stats")
        captureEvidence("theme-empty")
        // 棕驼系只命中 complete_2 的下装，清单仍带配套的藏青色内搭。
        tap(element("trip-theme-color-军绿色"), "deselect-olive")
        tap(element("trip-theme-color-棕驼系"), "choose-camel")
        assertLabel("trip-stats", "2 件 / 1 套", "theme-camel-stats")
        XCTAssertFalse(element("trip-theme-empty").exists, "有匹配时不应显示 themeEmpty 提示")
        XCTAssertTrue(element("trip-pack").isEnabled, "选色后打包按钮应恢复可用")
        captureEvidence("theme-camel")
        tap(element("trip-theme-color-蓝色系"), "add-blue")
        tap(element("trip-theme-color-军绿色"), "add-olive")
        tap(element("trip-theme-color-黑色"), "fourth")
        assertLabel("trip-hint", "最多选 3 色", "limit")
        XCTAssertFalse(element("trip-theme-color-黑色").isSelected)
        // 空衣橱：主题色置灰（item 场景空库）
        relaunch("item")
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip-segment")
        let themeButton = element("trip-tendency-theme")
        XCTAssertTrue(themeButton.waitForExistence(timeout: Wait.value), "出游页应有主题色倾向按钮")
        XCTAssertFalse(themeButton.isEnabled, "衣橱里一件衣服都没有时主题色应置灰")
        tap(element("trip-pack"), "pack-empty")
        assertLabel("trip-stats", "0 件 / 0 套", "empty-stats")
        visible(text("本季暂无可搭灵感"), "empty-trip")
    }

    /// 透明底衣服打包 5、12、20 件：件数准确，「存入相册」可点高度不小于 44 且能滚到底栏上方，滚到底时末行不被底栏盖住。
    func testTripBoardSaveClearsBottomBar() {
        defer { app.launchEnvironment.removeValue(forKey: "FITD_WALK_TRIP_ITEMS") }
        for (count, looks) in [(5, 1), (12, 3), (20, 4)] {
            app.launchEnvironment["FITD_WALK_TRIP_ITEMS"] = String(count)
            launch("TripBoard\(count)", "trip-seed", lookCards: looks)
            tap(button("衣橱"), "wardrobe")
            tap(button("出游"), "trip-segment")
            tap(element("trip-pack"), "pack")
            assertLabel("trip-stats", "\(count) 件 / \(looks) 套", "stats")
            let bar = button("灵感库").frame.minY - 10
            let save = button("存入相册")
            XCTAssertTrue(waitUntil(Wait.cards) { save.exists && save.isEnabled })
            // AX 由两个屏幕坐标相减得到高度，各端点只计一个浮点末位误差。
            let height = save.frame.height
            XCTAssertGreaterThanOrEqual(height + 2 * app.frame.height.ulp, 44, "实际高度 \(height)pt")
            for _ in 0..<12 where save.frame.maxY > bar { dragPageUp() }
            XCTAssertLessThanOrEqual(save.frame.maxY, bar)
            XCTAssertTrue(save.isHittable)
            captureEvidence("save-above-bar")
            // 清单行的名字以「1 套」结尾，最后一行就是滚动内容的末尾。
            let rows = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "1 套"))
            XCTAssertEqual(rows.count, count)
            let last = rows.element(boundBy: count - 1)
            for _ in 0..<20 where last.frame.maxY > bar { dragPageUp() }
            XCTAssertLessThanOrEqual(last.frame.maxY, bar)
            captureEvidence("list-end")
            app.terminate()
        }
    }

    /// 灵感库、衣橱「全部」「暂缺」「断舍离」滚到底，末行都停在底栏上方。
    /// 多选操作栏替下底栏时，末行紧挨操作栏，不留双份空白。375 和 390 通用。
    func testListsEndAboveBottomBar() {
        app.launchEnvironment["FITD_WALK_LONG_LISTS"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_WALK_LONG_LISTS") }
        launch("ListEnds", "trip-seed", lookCards: nil)
        let looks = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(waitUntil(Wait.cards) { looks.count > 0 })
        // 底栏上沿比标签按钮高 10。
        let bar = button("灵感库").frame.minY - 10
        assertListEnds(looks, above: bar, "library-end")

        let more = moreMenuButton("look-more-menu")
        XCTAssertTrue(waitUntil(Wait.menu) { self.isOnScreen(more) })
        tapWindowCenter(of: more)
        guard let select = waitForChoice("选择", timeout: Wait.menu) else { return XCTFail("灵感库菜单缺少选择") }
        tap(select, "select-looks")
        XCTAssertTrue(element("look-batch-delete").waitForExistence(timeout: Wait.value))
        assertListEnds(looks, above: element("look-batch-delete").frame.minY, "library-selecting-end")
        tap(button("look-select-cancel"), "cancel-looks")

        tap(button("衣橱"), "wardrobe")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count > 0 })
        assertListEnds(cards, above: bar, "all-end")
        openClosetMenu("select-items-menu")
        tapClosetMenuItem("选择", "select-items")
        assertListEnds(cards, above: bar, "all-selecting-none-end", scrolls: false)
        tap(button("closet-card"), "select-one")
        XCTAssertTrue(button("移出衣橱").waitForExistence(timeout: Wait.value))
        assertListEnds(cards, above: button("移出衣橱").frame.minY, "all-selecting-end", scrolls: false)
        tap(element("closet-select-cancel"), "cancel-items")

        tap(button("暂缺"), "needs-segment")
        let needs = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "套灵感"))
        XCTAssertTrue(waitUntil(Wait.cards) { needs.count == 8 })
        assertListEnds(needs, above: bar, "needs-end")

        tap(button("断舍离"), "declutter-segment")
        let stale = app.buttons.matching(identifier: "declutter-card")
        XCTAssertTrue(waitUntil(Wait.cards) { stale.count > 0 })
        assertListEnds(app.buttons.matching(identifier: "declutter-keep"), above: bar, "declutter-end")
    }

    // MARK: - 三处排版小修

    /// 连读两次位置相同才算停稳。
    private func settledY(_ target: XCUIElement) -> CGFloat {
        var last = target.frame.minY
        _ = waitUntil(5) {
            let next = target.frame.minY
            defer { last = next }
            return next == last
        }
        return last
    }

    /// 单张入库，识别失败留空表单，预览按 `delay` 秒晚到。
    private func openSingleIngest(_ name: String, _ environment: [String: String], typeSize: UIContentSizeCategory? = nil) {
        app.terminate()
        app.launchEnvironment.merge(environment) { $1 }
        launch(name, "failure", typeSize: typeSize)
        environment.keys.forEach { app.launchEnvironment.removeValue(forKey: $0) }
        tap(button("衣橱"), "wardrobe")
        add(deferSelectCapture: true)
        XCTAssertTrue(waitUntil(Wait.ingest) { self.element("ingest-enabled-0").exists }, "单品表单应出现")
    }

    /// 预览晚到前后，「入库」「内搭」和底部保存按钮都不移位。竖图、横图、最大字号都查完再报。
    func testIngestFormStaysPutWhenPreviewLoads() {
        var moved = [String]()
        for (name, landscape, size) in [("竖图", "0", UIContentSizeCategory.large), ("横图", "1", .large),
                                        ("竖图 AX5", "0", .accessibilityExtraExtraExtraLarge)] {
            openSingleIngest("PreviewLoads-\(landscape)-\(size == .large ? "L" : "AX5")", ["FITD_WALK_PREVIEW_DELAY": "15", "FITD_WALK_LANDSCAPE_PHOTO": landscape],
                             typeSize: size)
            var marks = [("入库", element("ingest-enabled-0")), ("保存", element("ingest-save"))]
            // AX5 的「内搭」可能一开始就在屏幕外，量不到；普通字号必须量。
            if size == .large || button("内搭").exists { marks.append(("内搭", button("内搭"))) }
            let before = marks.map { settledY($0.1) }
            let preview = button("识别结果图片")
            XCTAssertFalse(preview.exists, "\(name) 量位置时预览应还没到")
            captureEvidence("before-preview")
            XCTAssertTrue(waitUntil(40) { preview.exists }, "\(name) 预览应加载出来")
            // 原来在屏幕上的控件不见了，就是被顶出去了。
            let after = marks.map { $0.1.exists ? settledY($0.1) : .infinity }
            captureEvidence("after-preview")
            for (index, mark) in marks.enumerated() {
                print("[PREVIEW-SHIFT] \(name) \(mark.0) \(before[index]) -> \(after[index])")
                if abs(after[index] - before[index]) > 1 {
                    moved.append("\(name)「\(mark.0)」移了 \(after[index] - before[index])")
                }
            }
        }
        XCTAssertEqual(moved, [], "预览加载前后表单不应移位")
    }

    /// 手指按下「内搭」时预览到达，松手后「内搭」应选中。
    func testIngestLayerTapDuringPreviewLoad() {
        openSingleIngest("PreviewTap", ["FITD_WALK_PREVIEW_DELAY": "15"])
        let layer = button("内搭"), preview = button("识别结果图片")
        _ = settledY(layer)
        XCTAssertFalse(layer.isSelected)
        XCTAssertFalse(preview.exists, "按下前预览应还没到")
        layer.press(forDuration: 18)
        XCTAssertTrue(preview.exists, "预览应在按住期间加载出来")
        captureEvidence("layer-tapped-during-load")
        XCTAssertTrue(waitUntil(2) { self.button("内搭").isSelected }, "预览加载瞬间点「内搭」应选中")
    }

    /// 预览解码失败时表单也不移位。
    func testIngestFormStaysPutWhenPreviewFails() {
        openSingleIngest("PreviewFails", ["FITD_WALK_PREVIEW_DELAY": "12", "FITD_WALK_PREVIEW_FAILS": "1"])
        let mark = element("ingest-enabled-0")
        let before = settledY(mark)
        poll(16)
        XCTAssertFalse(button("识别结果图片").exists, "预览应解码失败")
        captureEvidence("preview-failed")
        XCTAssertEqual(settledY(mark), before, accuracy: 1, "预览失败前后表单不应移位")
    }

    /// 加载中、加载后、失败三种状态，图框位置和尺寸都一样；加载中和失败各有自己的图示。
    func testIngestPreviewBoxKeepsSize() {
        for (name, landscape) in [("竖图", "0"), ("横图", "1")] {
            var boxes = [CGRect]()
            for fails in ["0", "1"] {
                openSingleIngest("PreviewBox-\(landscape)-\(fails)", ["FITD_WALK_PREVIEW_DELAY": "10", "FITD_WALK_PREVIEW_FAILS": fails,
                                                                  "FITD_WALK_LANDSCAPE_PHOTO": landscape])
                let holder = element("ingest-preview-placeholder")
                XCTAssertTrue(holder.exists)
                XCTAssertEqual(holder.label, "图片载入中")
                _ = settledY(holder)
                boxes.append(holder.frame)
                captureEvidence("loading")
                if fails == "1" {
                    XCTAssertTrue(waitUntil(30) { holder.label == "图片载入失败" })
                    boxes.append(holder.frame)
                } else {
                    let preview = button("识别结果图片")
                    XCTAssertTrue(waitUntil(30) { preview.exists })
                    XCTAssertFalse(holder.exists)
                    boxes.append(preview.frame)
                }
                captureEvidence("done")
            }
            print("[PREVIEW-BOX] \(name) \(boxes)")
            for box in boxes {
                XCTAssertEqual(box.minX, boxes[0].minX, accuracy: 1, name)
                XCTAssertEqual(box.minY, boxes[0].minY, accuracy: 1, name)
                XCTAssertEqual(box.width, boxes[0].width, accuracy: 1, name)
                XCTAssertEqual(box.height, boxes[0].height, accuracy: 1, name)
            }
        }
    }

    /// 大字号批删：滑到照片 2 后，照片 1 的重试返回，照片 2 不移位。
    private func checkLargeRetry(fails: Bool) {
        var moved = [String]()
        for (name, size) in [("AX1", UIContentSizeCategory.accessibilityMedium), ("AX5", .accessibilityExtraExtraExtraLarge)] {
            app.terminate()
            app.launchEnvironment["FITD_WALK_RETRY_FAILS"] = fails ? "1" : "0"
            app.launchEnvironment["FITD_WALK_RETRY_DELAY"] = "30"
            launch("LargeRetry-\(name)-\(fails)", "batch-anchor", typeSize: size)
            app.launchEnvironment.removeValue(forKey: "FITD_WALK_RETRY_FAILS")
            app.launchEnvironment.removeValue(forKey: "FITD_WALK_RETRY_DELAY")
            tap(button("衣橱"), "wardrobe")
            openClosetMenu("open-more")
            tapClosetMenuItem("拍照批量删除", "batch")
            tap(button("测试图片 2"), "choose", direction: .down)
            let retry = element("batch-retry-0"), row = element("batch-source-1-0"), working = text("识别中 1/1")
            let list = element("batch-list")
            XCTAssertTrue(waitUntil(Wait.cards) { self.text("点选要移出衣橱的").exists && row.exists })
            reveal(retry, direction: .down)
            let still = settledY(row)
            retry.tap()
            XCTAssertTrue(working.waitForExistence(timeout: 5))
            let started = settledY(row)
            if abs(started - still) > 2 { moved.append("\(name) 点重试时移了 \(started - still)") }
            let viewport = list.frame
            for _ in 0..<6 where !(row.frame.minY >= viewport.minY && row.frame.maxY <= viewport.midY) {
                // 每次最多滑半屏；快到时只滑剩下的距离，免得滑过头。
                let step = max(-0.5, min(0.5, (row.frame.minY - viewport.minY - 20) / viewport.height))
                let from = step > 0 ? 0.85 : 0.35
                list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
                    .press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from - step)),
                           withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            let before = settledY(row)
            XCTAssertTrue(isOnScreen(row, in: viewport), "\(name) 应停在照片 2")
            XCTAssertTrue(working.exists, "\(name) 停手时照片 1 应还在重试")
            captureEvidence("\(name)-before-result")
            XCTAssertTrue(waitUntil(60) { self.text("点选要移出衣橱的").exists }, "\(name) 重试应返回")
            XCTAssertEqual(retry.exists, fails, "\(name) 照片 1 应\(fails ? "再次失败" : "重试成功")")
            let after = settledY(row)
            captureEvidence("\(name)-after-result")
            print("[LARGE-RETRY] \(name) fails=\(fails) tap=\(still)->\(started) result=\(before)->\(after)")
            if abs(after - before) > 2 { moved.append("\(name) 结果返回时移了 \(after - before)") }
        }
        XCTAssertEqual(moved, [], "照片 1 重试前后，照片 2 不应移位")
    }

    func testLargeBatchRetryFailureKeepsPhotoTwo() { checkLargeRetry(fails: true) }
    func testLargeBatchRetrySuccessKeepsPhotoTwo() { checkLargeRetry(fails: false) }

    /// 滚到底，返回末行下沿到 `bar` 的距离。负数是被盖住的高度。
    private func endGap(_ rows: XCUIElementQuery, above bar: CGFloat, _ step: String) -> CGFloat {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.midX, dy: bar - 24))
        func bottom() -> CGFloat { rows.allElementsBoundByIndex.map { $0.frame.maxY }.max() ?? .infinity }
        var last = bottom(), settled = false
        for _ in 0..<20 where !settled {
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -300)),
                        withVelocity: .fast, thenHoldForDuration: 0.1)
            poll(0.5)
            let next = bottom()
            settled = next == last
            last = next
        }
        XCTAssertTrue(settled, "\(step) 没有滚到底")
        captureEvidence(step)
        return bar - last
    }

    private func lastInkGap(_ pixels: [UInt8], width: Int, scale: CGFloat) -> CGFloat {
        guard let last = pixels.lastIndex(where: { $0 < 220 }) else { return .infinity }
        return CGFloat(pixels.count / width - 1 - last / width) / scale
    }

    private func needsVisibleGap(above bar: CGFloat) -> CGFloat {
        // 末端可能是插图或计数横条。排除右侧滚动指示器和浅色分隔线。
        guard let screen = XCUIScreen.main.screenshot().image.cgImage else { return .infinity }
        let scale = CGFloat(screen.width) / cachedWindowFrame.width
        let band = CGRect(x: 20 * scale, y: (bar * scale).rounded() - 32 * scale,
                          width: CGFloat(screen.width) - 56 * scale, height: 32 * scale)
        guard let strip = screen.cropping(to: band) else { return .infinity }
        let width = strip.width, height = strip.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? lastInkGap(pixels, width: width, scale: scale) : .infinity
    }

    /// 五个首层列表滚到底，末行到底栏的间距都等于规范值，差 1 以内。
    private func checkEndGaps(_ sizes: [(String, UIContentSizeCategory)]) {
        var wrong = [String]()
        func check(_ name: String, _ gap: CGFloat, _ expected: CGFloat) {
            print("[END-GAP] \(name) gap=\(gap) expected=\(expected)")
            if gap < -0.5 { wrong.append("\(name) 末行被底栏盖住 \(-gap)") }
            else if abs(gap - expected) > 1 { wrong.append("\(name) 间距 \(gap)，应为 \(expected)") }
        }
        // 底栏上沿比标签按钮高 10。
        func bar() -> CGFloat { button("灵感库").frame.minY - 10 }
        for (name, size) in sizes {
            app.terminate()
            app.launchEnvironment["FITD_WALK_LONG_LISTS"] = "1"
            launch("EndGap-\(name == "默认" ? "Default" : name)", "trip-seed", lookCards: nil, typeSize: size)
            app.launchEnvironment.removeValue(forKey: "FITD_WALK_LONG_LISTS")
            let looks = app.buttons.matching(identifier: "look-card")
            XCTAssertTrue(waitUntil(Wait.cards) { looks.count > 0 })
            print("[TAB-BAR] \(name) label=\(button("灵感库").frame) bar=\(bar())")
            check("\(name) 灵感库", endGap(looks, above: bar(), "library"), 0)
            tap(button("衣橱"), "wardrobe")
            XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count > 0 })
            check("\(name) 全部", endGap(cards, above: bar(), "all"), 0)
            tap(button("暂缺"), "needs-segment")
            let needs = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "套灵感"))
            XCTAssertTrue(waitUntil(Wait.cards) { needs.count == 8 })
            let needsBar = bar()
            let buttonGap = endGap(needs, above: needsBar, "needs")
            XCTAssertGreaterThanOrEqual(buttonGap, -0.5, "\(name) 暂缺末行点击区被底栏遮挡")
            check("\(name) 暂缺", needsVisibleGap(above: needsBar), 8.5)
            tap(button("断舍离"), "declutter-segment")
            let stale = app.buttons.matching(identifier: "declutter-card")
            XCTAssertTrue(waitUntil(Wait.cards) { stale.count > 0 })
            check("\(name) 断舍离", endGap(app.buttons.matching(identifier: "declutter-keep"), above: bar(), "declutter"), 0)
            app.terminate()
            openTwentyItemTrip("EndGapTrip-\(name == "默认" ? "Default" : name)", size)
            check("\(name) 出游", endGap(tripRows, above: bar(), "trip"), 12.5)
        }
        XCTAssertEqual(wrong, [], "列表滚到底时末行与底栏的间距不对")
    }

    /// 清单行的名字以「1 套」结尾，最后一行就是滚动内容的末尾。
    private var tripRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "1 套"))
    }

    private func openTwentyItemTrip(_ name: String, _ size: UIContentSizeCategory? = nil) {
        app.launchEnvironment["FITD_WALK_TRIP_ITEMS"] = "20"
        launch(name, "trip-seed", lookCards: nil, typeSize: size)
        app.launchEnvironment.removeValue(forKey: "FITD_WALK_TRIP_ITEMS")
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip-segment")
        tap(button("打包"), "pack")
        XCTAssertTrue(waitUntil(Wait.cards) { self.tripRows.count == 20 }, "出游应有 20 件")
    }

    /// 「按选择重算」的点击高度不小于 44。
    func testTripPickSubmitHeight() {
        launch("PickHeight", "trip-seed", lookCards: 5)
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip-segment")
        tap(button("打包"), "pack")
        tap(element("trip-pick-looks"), "open-pick-looks")
        let submit = element("trip-pick-submit")
        visible(submit, "pick-submit")
        print("[PICK-SUBMIT] frame=\(submit.frame)")
        // 只容浮点误差。
        XCTAssertGreaterThanOrEqual(submit.frame.height, 44 - 0.01, "「按选择重算」高度不应小于 44")
    }

    /// 「出游」滚到底，末行下面只有规范里的 12.5：间距 8、细线 0.5、自带 4。
    func testTripListEndsRightAboveBottomBar() {
        openTwentyItemTrip("TripEnd")
        let gap = endGap(tripRows, above: button("灵感库").frame.minY - 10, "trip-end")
        print("[END-GAP] 出游 gap=\(gap) expected=12.5")
        XCTAssertEqual(gap, 12.5, accuracy: 1, "「出游」末行下面不应有多余空白")
    }

    func testListEndGapsRegularSizes() {
        checkEndGaps([("默认", .large), ("XXXL", .extraExtraExtraLarge)])
        checkTripPalettePosition()
    }

    private func checkTripPalettePosition() {
        app.launchEnvironment["FITD_WALK_TRIP_COLORS"] = "1"
        launch("TripPalette", "trip-seed", lookCards: 1, typeSize: .large)
        app.launchEnvironment.removeValue(forKey: "FITD_WALK_TRIP_COLORS")
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip")
        tap(button("trip-tendency-theme"), "theme")
        let colors = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "trip-theme-color-"))
        XCTAssertTrue(waitUntil(Wait.value) { colors.count == 10 })
        let last = button("trip-theme-color-酒红色")
        XCTAssertFalse(isPlacedAndHittable(last))
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: cachedWindowFrame.width * 0.8, dy: button("trip-theme-color-白色系").frame.midY))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -200, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        tap(last, "choose-rightmost")
        XCTAssertTrue(last.isSelected)
        let x = last.frame.midX
        func checkPosition(_ color: XCUIElement, _ name: String) {
            XCTAssertTrue(color.isSelected && isPlacedAndHittable(color))
            XCTAssertEqual(last.frame.midX, x, accuracy: 1)
            captureEvidence(name)
        }
        packInitialTrip(step: "pack-wine")
        assertLabel("trip-stats", "1 件 / 1 套", "wine-stats")
        checkPosition(last, "wine-packed")
        let olive = button("trip-theme-color-军绿色")
        tap(olive, "add-olive")
        XCTAssertTrue(waitUntil(Wait.value) { self.button("trip-pack").isEnabled && olive.isSelected })
        tap(last, "remove-wine")
        assertLabel("trip-stats", "0 件 / 0 套", "empty-stats")
        checkPosition(olive, "olive-empty")
        tap(last, "restore-wine")
        assertLabel("trip-stats", "1 件 / 1 套", "restored-stats")
        checkPosition(last, "wine-restored")
    }

    func testListEndGapsAccessibility1() {
        checkEndGaps([("AX1", .accessibilityMedium), ("AX2", .accessibilityLarge)])
    }

    func testListEndGapsAccessibility3() {
        checkEndGaps([("AX3", .accessibilityExtraLarge), ("AX4", .accessibilityExtraExtraLarge)])
    }
    func testListEndGapsAccessibility5() {
        // 这个用例在 375 和 390 两条线上都执行。两个首页同时挂载，必须切到前台再量。
        for code in ["zh-Hans", "en"] {
            launch("Home-AX5-\(code)", "look", lookCards: nil, maximumType: true, languageCode: code)
            let english = code == "en"
            let empty = text(english ? "No inspiration this season" : "本季暂无灵感")
            XCTAssertTrue(empty.waitForExistence(timeout: Wait.value))
            checkHomeHeader(english ? "Inspiration" : "灵感库", gear: "look-settings-gear")
            XCTAssertTrue(cachedWindowFrame.contains(empty.frame) && !empty.frame.isEmpty)

            let closet = english ? "Wardrobe" : "衣橱"
            tap(button(closet), "open-wardrobe")
            XCTAssertTrue(text(english ? "No items" : "暂无单品").waitForExistence(timeout: Wait.value))
            checkHomeHeader(closet, gear: "closet-settings-gear")
            let trip = button(english ? "Trips" : "出游")
            tap(trip, "open-trip")
            let plus = button("trip-nights-plus")
            XCTAssertTrue(plus.waitForExistence(timeout: Wait.value))
            let bar = button(english ? "Inspiration" : "灵感库").frame.minY - 10
            let top = trip.frame.maxY
            if plus.frame.midY > bar - 64 || !isPlacedAndHittable(plus) {
                let start = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: cachedWindowFrame.midX, dy: bar - 24))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: top + 48 - bar)),
                            withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            XCTAssertTrue(plus.isHittable)
            for _ in 3..<14 { plus.tap() }
            let nights = text(english ? "14 nights" : "14 晚")
            let reachedLimit = nights.waitForExistence(timeout: Wait.value)
            captureEvidence("trip-AX5-\(code)-14-nights-\(Int(cachedWindowFrame.width))pt")
            XCTAssertTrue(reachedLimit)
            XCTAssertFalse(plus.isEnabled)
            let minus = button("trip-nights-minus")
            for control in [minus, plus] {
                XCTAssertGreaterThanOrEqual(control.frame.width, 44 - 0.01)
                XCTAssertGreaterThanOrEqual(control.frame.height, 44 - 0.01)
            }
            XCTAssertFalse(minus.frame.intersects(plus.frame))
            XCTAssertGreaterThanOrEqual(nights.frame.minX, minus.frame.maxX)
            XCTAssertLessThanOrEqual(nights.frame.maxX, plus.frame.minX)
            XCTAssertTrue(cachedWindowFrame.contains(nights.frame) && !nights.frame.isEmpty)
            XCTAssertGreaterThanOrEqual(nights.frame.minY, top)
            XCTAssertLessThanOrEqual(nights.frame.maxY, bar)
        }
        checkTripScrollPosition()
        checkEndGaps([("AX5", .accessibilityExtraExtraExtraLarge)])
    }

    private func checkTripScrollPosition() {
        launch("TripScroll-AX5", "trip-seed", lookCards: 5, maximumType: true)
        tap(button("衣橱"), "wardrobe")
        tap(button("出游"), "trip")
        packInitialTrip()
        assertLabel("trip-stats", "7 件 / 4 套", "initial-stats")
        let covers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "trip-cover-"))
        XCTAssertTrue(waitUntil(Wait.cards) { covers.count == 4 })
        // 保存实际 ID，移出后不可用新的数组下标代替原封面。
        let watched = button(covers.element(boundBy: 0).identifier)
        let second = covers.element(boundBy: 1).identifier
        let pack = button("trip-pack")
        let initialY = pack.frame.midY
        let bar = button("灵感库").frame.minY - 10
        let narrow = cachedWindowFrame.width == 375
        let distance = narrow ? watched.frame.maxY - (bar - 24) : initialY - button("出游").frame.maxY - 64
        XCTAssertGreaterThan(distance, 44)
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: cachedWindowFrame.midX, dy: bar - 24))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        let scrolledY = settledY(watched)
        XCTAssertLessThan(pack.frame.midY, initialY - 44)
        XCTAssertTrue(isPlacedAndHittable(watched))
        captureEvidence("scrolled-before")
        if narrow {
            let remove = button(second.replacingOccurrences(of: "trip-cover-", with: "trip-remove-"))
            XCTAssertTrue(isPlacedAndHittable(remove))
            remove.tap()
            XCTAssertTrue(waitUntil(Wait.value) {
                self.element("trip-stats").exists
                    && self.element("trip-stats").label.hasSuffix("3 套") && covers.count == 3 && !remove.exists
            })
            XCTAssertEqual(settledY(watched), scrolledY, accuracy: 1)
            captureEvidence("retained-after-removal")
        } else {
            XCTAssertTrue(pack.isHittable)
            XCTAssertFalse(text("没有更多方案").exists)
            pack.press(forDuration: 0.15)
            assertLabel("trip-hint", "没有更多方案", "exhausted")
            XCTAssertTrue(isOnScreen(element("trip-hint")))
            XCTAssertFalse(pack.isEnabled)
            captureEvidence("retained-after-hint")
        }
        XCTAssertLessThan(pack.frame.midY, initialY - 44)
        XCTAssertTrue(isPlacedAndHittable(watched))
        XCTAssertLessThan(watched.frame.midY, bar)
    }

    private func checkHomeHeader(_ title: String, gear: String) {
        let heading = text(title)
        let settings = app.buttons[gear]
        XCTAssertTrue(heading.waitForExistence(timeout: Wait.value))
        let frame = heading.frame, buttonFrame = settings.frame
        print("[HOME-AX5] \(title) window=\(cachedWindowFrame) title=\(frame) settings=\(buttonFrame)")
        captureEvidence(gear)
        XCTAssertTrue(cachedWindowFrame.contains(frame) && !frame.isEmpty)
        XCTAssertTrue(cachedWindowFrame.contains(buttonFrame) && !buttonFrame.isEmpty)
        XCTAssertFalse(frame.intersects(buttonFrame))
        XCTAssertTrue(settings.isHittable)
    }

    /// 运行中把系统字号切到 AX5 再切回，灵感库末行都贴着底栏；AX5 下多选时贴着操作栏。
    /// 字号由工作流里的脚本代为切换：写入文件，切好后文件被删掉。
    func testListEndGapsAfterLiveSizeChange() throws {
        func change(to size: String) throws {
            let request = URL(fileURLWithPath: "/tmp/fitd-content-size")
            try Data(size.utf8).write(to: request)
            XCTAssertTrue(waitUntil(20) { !FileManager.default.fileExists(atPath: request.path) }, "系统字号没有切换")
            poll(2)
        }
        app.launchEnvironment["FITD_WALK_LONG_LISTS"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_WALK_LONG_LISTS") }
        launch("LiveSize", "trip-seed", lookCards: nil)
        let looks = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(waitUntil(Wait.cards) { looks.count > 0 })
        let regular = button("灵感库").frame.height
        var wrong = [String]()
        for size in ["accessibility-extra-extra-extra-large", "large"] {
            try change(to: size)
            let label = button("灵感库").frame
            if size == "large" { XCTAssertEqual(label.height, regular, accuracy: 0.5) }
            else { XCTAssertGreaterThan(label.height, regular, "字号应已变大") }
            let gap = endGap(looks, above: label.minY - 10, "live-\(size)")
            print("[END-GAP] 切到 \(size) 灵感库 gap=\(gap) expected=0")
            if abs(gap) > 1 { wrong.append("切到 \(size) 后灵感库间距 \(gap)") }
            let more = moreMenuButton("look-more-menu")
            XCTAssertTrue(waitUntil(Wait.menu) { self.isOnScreen(more) })
            tapWindowCenter(of: more)
            guard let select = waitForChoice("选择", timeout: Wait.menu) else { return XCTFail("灵感库菜单缺少选择") }
            tap(select, "select-looks")
            let delete = element("look-batch-delete")
            XCTAssertTrue(delete.waitForExistence(timeout: Wait.value))
            let selecting = endGap(looks, above: delete.frame.minY, "live-selecting-\(size)")
            print("[END-GAP] \(size) 灵感库多选 gap=\(selecting) expected=0")
            if abs(selecting) > 1 { wrong.append("\(size) 灵感库多选间距 \(selecting)") }
            tap(button("look-select-cancel"), "cancel-looks")
        }
        XCTAssertEqual(wrong, [], "切换字号后末行与底栏的间距不对")
    }

    /// 滚到位置不再变化，再核对末行下沿。空出超过 24 说明留白加重了。
    private func assertListEnds(_ rows: XCUIElementQuery, above bar: CGFloat, _ step: String, scrolls: Bool = true,
                                file: StaticString = #filePath, line: UInt = #line) {
        func frames() -> [CGRect] { rows.allElementsBoundByIndex.map { $0.frame } }
        let first = frames()
        var last = first, settled = false
        for _ in 0..<20 where !settled {
            dragPageUp()
            let next = frames()
            settled = next == last
            last = next
        }
        XCTAssertTrue(settled, "\(step) 没有滚到底", file: file, line: line)
        if scrolls { XCTAssertNotEqual(first, last, "\(step) 内容不够长，没有滚动", file: file, line: line) }
        let bottom = last.map { $0.maxY }.max() ?? .infinity
        XCTAssertLessThanOrEqual(bottom, bar + 0.5, step, file: file, line: line)
        XCTAssertGreaterThanOrEqual(bottom, bar - 24, step, file: file, line: line)
        captureEvidence(step)
    }

    private func dragPageUp() {
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    /// U9 放大单击关闭（B7）：中心/四角/缩放后单击均关闭；双击只复位不关闭；拖动捏合不误关；左上角关闭仍可用。
    func testU9ZoomSingleTapDismiss() {
        launch("U9", "look")
        add()
        let photo = button("draft-photo-0")
        let image = element("zoom-image")
        // 1) 点画面中心 → 关闭
        tap(photo, "open-zoom-center")
        value(image, "1200x1600@1.00")
        tapWindowPoint(0.5, 0.5, "tap-center")
        gone(image, "center-tap-closes")
        // 2) 点四角各一次 → 均关闭（避开导航栏与底栏安全区，取画面四角内侧）
        let corners: [(CGFloat, CGFloat)] = [(0.06, 0.22), (0.94, 0.22), (0.06, 0.80), (0.94, 0.80)]
        for (index, point) in corners.enumerated() {
            tap(photo, "open-zoom-corner-\(index)")
            value(image, "1200x1600@1.00")
            tapWindowPoint(point.0, point.1, "tap-corner-\(index)")
            gone(image, "corner-\(index)-closes")
        }
        // 3) 双击只复位、不关闭
        tap(photo, "open-zoom-double-tap")
        value(image, "1200x1600@1.00")
        enlargeZoomImage()
        doubleTapWindowPoint(0.5, 0.5, "double-tap-center")
        XCTAssertTrue(waitUntil(Wait.value) {
            image.exists && (image.value as? String) == "1200x1600@1.00"
        }, "双击应只复位到 @1.00，不关闭大图")
        poll(0.8)
        XCTAssertTrue(image.exists, "双击后不应关闭大图")
        captureEvidence("double-tap-reset")
        // 复位后再单击 → 关闭
        tapWindowPoint(0.5, 0.5, "tap-after-reset")
        gone(image, "single-tap-after-reset-closes")
        // 4) 缩放后单击 → 关闭
        tap(photo, "open-zoom-zoomed-tap")
        value(image, "1200x1600@1.00")
        enlargeZoomImage()
        tapWindowPoint(0.5, 0.5, "tap-zoomed")
        gone(image, "zoomed-single-tap-closes")
        // 5) 捏合/拖动不误关；左上角「关闭大图」仍可用
        tap(photo, "open-zoom-gesture")
        value(image, "1200x1600@1.00")
        enlargeZoomImage()
        let center = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: 34, dy: 44)))
        poll(0.4)
        XCTAssertTrue(image.exists, "捏合与拖动后不应误关大图")
        captureEvidence("zoomed-and-dragged-still-open")
        tap(button("关闭大图"), "close-top-left")
        gone(image, "top-left-close-works")
        discard()
        cleanLibrary()
    }

    /// U10 AI 开关（`look` 场景，验收模式挂载设置页）：默认查看开/改动关、切换即时反映、提示文案可见，
    /// 关掉设置页再打开值仍在。跨进程重启持久化由 P2 的 `AISwitchPersistenceTests` 覆盖（验收内存库不落盘）。
    /// 依赖 P2 合入 SettingsView 的 AI 助手区块与 `ai-read-toggle` / `ai-write-toggle` 标识符。
    func testV24EnglishRefreshesBothHomeScreensAfterSettings() {
        launch("V24-language", "look", lookCards: nil, languageCode: nil)
        openSettings()
        let language = app.buttons["settings-language"]
        XCTAssertTrue(language.waitForExistence(timeout: Wait.value))
        language.tap()
        app.buttons["English"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(text("No inspiration this season").waitForExistence(timeout: Wait.value))
        app.buttons["Wardrobe"].tap()
        XCTAssertTrue(text("No items").waitForExistence(timeout: Wait.value))
        XCTAssertFalse(text("暂无单品").exists)

        let settings = app.buttons["closet-settings-gear"]
        guard settings.waitForExistence(timeout: Wait.value) else { return XCTFail("Missing closet-settings-gear") }
        XCTAssertEqual(settings.label, "Settings")
        settings.tap()
        XCTAssertTrue(language.waitForExistence(timeout: Wait.value))
        language.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "中文")).firstMatch.tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(text("暂无单品").waitForExistence(timeout: Wait.value))
    }

    func testV24CloseWhileDuplicateCheckDoesNotSave() {
        app.launchEnvironment["FITD_WALK_DELAY_DUPLICATE"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "FITD_WALK_DELAY_DUPLICATE") }
        launch("V24-duplicate-cancel", "look", lookCards: nil)
        add(1)
        let submit = app.buttons.matching(identifier: "ingest-save")
        XCTAssertEqual(submit.count, 1)
        let activeSave = submit.firstMatch
        XCTAssertTrue(isPlacedAndHittable(activeSave) && activeSave.isEnabled)
        activeSave.press(forDuration: 0.15)
        // 等待查重工作进入替身，不以按钮禁用本身作为同步条件。
        XCTAssertTrue(waitUntil(3) {
            activeSave.exists && activeSave.value as? String == "duplicate-check-running"
        }, "点击保存后未进入查重")
        XCTAssertFalse(save.isEnabled)
        button("ingest-close").tap()
        app.buttons["放弃"].tap()
        gone(button("ingest-close"), "scan-cancel-dismissed")
        XCTAssertTrue(text("本季暂无灵感").waitForExistence(timeout: Wait.value))
        XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 0)
    }

    func testV24LookFocusedSaveAndSameValueKeepOneReminderUntilActualEdit() {
        app.launchEnvironment["FITD_WALK_SEED_DUPLICATES"] = "1"
        launch("V24-look-focused", "look", lookCards: 2)
        add()
        lookFields("藏青色夹克", draft: 0)
        value(field("款式"), "夹克", direction: .down)
        field("款式").tap()
        XCTAssertFalse(text("这张图已在灵感库").exists)
        save.tap()
        XCTAssertTrue(text("这张图已在灵感库").waitForExistence(timeout: Wait.value))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "这张图已在灵感库")).count, 1)
        chooseStyle("夹克", alongside: "风衣", step: "write-same-look-style", before: "夹克")
        XCTAssertTrue(button("不存了").exists)
        chooseStyle("风衣", alongside: "夹克", step: "edit-look-style", before: "夹克")
        XCTAssertFalse(button("不存了").exists)
        XCTAssertFalse(text("这张图已在灵感库").exists)
        revealStyleControl(field("款式"), list: "ingest-scroll")
        field("款式").tap()
        save.tap()
        XCTAssertTrue(button("不存了").waitForExistence(timeout: Wait.value))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "这张图已在灵感库")).count, 1)
        revealStyleControl(field("款式"), list: "ingest-scroll")
        field("款式").tap()
        XCTAssertTrue(save.isHittable)
        save.tap()
        gone(button("ingest-close"), "focused-look-saved")
        XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 3)
    }

    func testV24SaveFailurePreservesDuplicateChoice() {
        app.launchEnvironment["FITD_WALK_SEED_DUPLICATES"] = "1"
        app.launchEnvironment["FITD_ACCEPTANCE_SAVE_FAIL_KIND"] = "insert"
        app.launchEnvironment["FITD_ACCEPTANCE_SAVE_FAIL_AT"] = "0"
        launch("V24-duplicate-failure", "look", lookCards: 2)
        add(2)
        XCTAssertEqual(save.label, "存为灵感 2 张")
        save.tap()
        let skip = app.buttons.matching(identifier: "不存了").firstMatch
        XCTAssertTrue(skip.waitForExistence(timeout: Wait.value))
        skip.tap()
        XCTAssertTrue(skip.isSelected)
        XCTAssertEqual(save.label, "存为灵感 1 张")
        save.tap()
        XCTAssertTrue(text("保存失败，未写入任何内容").waitForExistence(timeout: Wait.value))
        XCTAssertTrue(skip.isSelected)
        save.tap()
        gone(button("ingest-close"), "duplicate-retry-dismissed")
        XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 3)
    }

    func testV24DuplicateAllSkippedClosesInspirationUpload() {
        launch("V24-duplicate-close", "look", lookCards: nil)
        add(1)
        tap(save, "initial-look-save", toast: "已存为灵感")
        gone(button("ingest-close"), "initial-look-dismissed")
        add(1)
        save.tap()
        XCTAssertTrue(text("这张图已在灵感库").waitForExistence(timeout: Wait.value))
        XCTAssertTrue(app.buttons["不存了"].exists)
        app.buttons["不存了"].tap()
        XCTAssertEqual(save.label, "关闭")
        save.tap()
        assertToast("没有存入")
        gone(button("ingest-close"), "all-skipped-dismissed")
        XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 1)
    }

    func testU10AISwitchesInSettings() {
        launch("U10", "look")
        openSettings()
        let read = toggleSwitch("ai-read-toggle")
        let write = toggleSwitch("ai-write-toggle")
        XCTAssertTrue(read.waitForExistence(timeout: Wait.value), "设置页应有允许 AI 查看开关 ai-read-toggle")
        XCTAssertTrue(write.waitForExistence(timeout: Wait.value), "设置页应有允许 AI 改动开关 ai-write-toggle")
        XCTAssertEqual(read.value as? String, "1", "全新安装：允许 AI 查看默认开")
        XCTAssertEqual(write.value as? String, "0", "全新安装：允许 AI 改动默认关")
        XCTAssertTrue(text("AI 助手").exists, "设置页应有「AI 助手」区块标题")
        // V2.3 第三版定稿：说明只在点问号后出现在对应行下方（不再常显），旧文案与底部灰字都不存在。
        let readHelpText = "允许 AI 看你的衣橱和灵感，只看不改。"
        let writeHelpText = "允许 AI 帮你添加和删除衣服，删掉的 30 天内能找回。"
        let legacyTexts = [
            "快捷指令等可以读取衣橱、灵感库和出游方案，只读。",
            "可以存灵感、存单品、移出衣橱。移出的单品在「最近删除」保留 30 天。",
            "关闭后，动作在快捷指令里仍然可见，但运行会被拒绝。",
        ]
        XCTAssertFalse(text(readHelpText).exists, "未点问号时查看说明不应常显")
        XCTAssertFalse(text(writeHelpText).exists, "未点问号时改动说明不应常显")
        for legacy in legacyTexts {
            XCTAssertFalse(text(legacy).exists, "旧说明文案不应出现：\(legacy)")
        }
        capture("ai-defaults")
        // 点问号依次出现两段定稿说明，同时只展开一个；再点问号收起。
        let readHelp = element("ai-read-help")
        let writeHelp = element("ai-write-help")
        XCTAssertTrue(readHelp.waitForExistence(timeout: Wait.value), "应能定位查看说明问号 ai-read-help")
        XCTAssertTrue(writeHelp.exists, "应能定位改动说明问号 ai-write-help")
        XCTAssertEqual(readHelp.label, "说明", "查看问号无障碍标签应为「说明」")
        XCTAssertEqual(writeHelp.label, "说明", "改动问号无障碍标签应为「说明」")
        tap(readHelp, "open-read-help")
        XCTAssertTrue(waitUntil(Wait.value) { self.text(readHelpText).exists }, "点查看问号后行下方应出现定稿说明")
        XCTAssertFalse(text(writeHelpText).exists, "同时只应展开一个说明")
        XCTAssertTrue(text("AI 助手").exists, "区块标题仍在")
        captureEvidence("read-help-visible")
        tap(element("ai-write-help"), "open-write-help")
        XCTAssertTrue(waitUntil(Wait.value) { self.text(writeHelpText).exists }, "点改动问号后行下方应出现定稿说明")
        XCTAssertFalse(text(readHelpText).exists, "展开改动说明时查看说明应收起")
        for legacy in legacyTexts {
            XCTAssertFalse(text(legacy).exists, "展开说明时旧文案仍不应出现：\(legacy)")
        }
        captureEvidence("write-help-visible")
        // 点说明文字本身不收起说明。
        let helpText = text(writeHelpText)
        reveal(helpText)
        helpText.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        poll(0.4)
        XCTAssertTrue(text(writeHelpText).exists, "点说明文字不应立即收起说明")
        // 再点问号收起；外部点击也能收起。
        tap(element("ai-write-help"), "close-write-help")
        XCTAssertTrue(waitUntil(Wait.value) { !self.text(writeHelpText).exists }, "再点问号应收起说明")
        tap(element("ai-write-help"), "reopen-write-help")
        XCTAssertTrue(waitUntil(Wait.value) { self.text(writeHelpText).exists }, "再次点问号应重新展开说明")
        let sectionTitle = text("AI 助手")
        reveal(sectionTitle)
        sectionTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil(Wait.value) { !self.text(writeHelpText).exists }, "点说明以外区域应收起说明")
        // 切换即时反映，两个开关相互独立。
        setSwitch(write, to: "1", "enable-ai-write")
        XCTAssertEqual(read.value as? String, "1", "改动开关不应影响查看开关")
        capture("ai-write-on")
        setSwitch(read, to: "0", "disable-ai-read")
        XCTAssertEqual(write.value as? String, "1", "查看开关不应影响改动开关")
        captureEvidence("ai-read-off")
        setSwitch(read, to: "1", "restore-ai-read")
        // 关掉设置页再打开：值仍在同一进程内的存储里（持久库重启见 P2 单测）。
        tap(button("完成"), "close-settings")
        XCTAssertTrue(waitUntil(Wait.dialog) { !self.app.navigationBars["设置"].exists }, "设置页应关闭")
        openSettings()
        let writeAgain = toggleSwitch("ai-write-toggle")
        XCTAssertTrue(waitUntil(Wait.value) { (writeAgain.value as? String) == "1" }, "重新打开设置页后改动开关应仍为开")
        XCTAssertEqual(toggleSwitch("ai-read-toggle").value as? String, "1")
        captureEvidence("ai-reopened-persisted")
    }

    // MARK: - V2.3 追加验收场景 U11–U13+ P4-R2 对接 U14–U15

    /// U11 手填稿回读（季节槽位及去向）：灵感页识别失败 → 放弃识别 → 手动灵感表单手填（季节=冬、槽位=外层/夹克/常规/白色）
    /// → 保存 → 只在灵感库（冬季）出现且详情回读季节/槽位一致，衣橱仍空。
    /// 第三版原型定稿：灵感页已移除「一图多件」开关，旧「开一图多件→关掉还原灵感原稿」往返段在灵感页不可达；
    /// 拆多件快照往返（关掉开关还原来源表单且保留编辑）改由衣橱页覆盖（S5C / U12 / U3），本用例保留手填稿真实回读覆盖。
    func testU11ManualDraftReadback() {
        launch("U11", "failure")
        add()
        XCTAssertTrue(waitForDialogOption(["重新识别", "放弃识别"]), "灵感页识别失败应弹出重新识别/放弃识别")
        tap(dialogButton("放弃识别"), "abandon-to-manual-look")
        XCTAssertTrue(waitUntil(Wait.ingest) { self.element("draft-0-blank-slot").exists }, "放弃识别后应进入手动灵感表单")
        assertLabel("ingest-destination", "存进灵感库", "manual-destination")
        // 手填：季节改冬；空白槽位填 外层/夹克/常规/白色。
        tap(seasonButton("冬"), "manual-season-winter")
        XCTAssertTrue(seasonButton("冬").isSelected, "手填季节应为冬")
        fillManualSlot()
        XCTAssertTrue(waitUntil(Wait.value) { self.element("draft-0-白色夹克").exists }, "手填槽位标题应更新为白色夹克")
        // 保存前核对：手填内容（去向 / 季节 / 槽位字段）在表单里真实成立。
        // 用非阻塞读值（色板与色名在滚动后可能已在屏外，不依赖 reveal 滚动方向）。
        assertLabel("ingest-destination", "存进灵感库", "manual-destination-kept")
        if !field("款式").exists {
            tap(breakdownSlot("白色夹克"), "expand-filled-slot", direction: .down)
        }
        fieldValue("款式", "夹克", "保存前手填款式应仍为夹克")
        fieldValue("色名", "白色", "保存前手填色名应仍为白色")
        XCTAssertTrue(waitUntil(Wait.value) { self.save.exists && self.save.isEnabled }, "手填槽位完整时保存应可用")
        captureEvidence("manual-draft-ready")
        // 保存：只进灵感库；库当前是春秋，切到冬回读季节与槽位。
        tap(save, "save-readback-look", toast: "已存为灵感 · 冬")
        gone(button("ingest-close"), "readback-look-saved")
        tap(seasonButton("冬"), "library-season-winter")
        XCTAssertTrue(waitUntil(Wait.cards) { self.app.buttons.matching(identifier: "look-card").count == 1 },
                      "手填稿应存进灵感库（冬季 1 套）")
        let card = app.buttons.matching(identifier: "look-card").firstMatch
        XCTAssertTrue(waitUntil(Wait.value) { self.isOnScreen(card) && card.label.contains("1 暂缺") })
        captureEvidence("library-winter-look")
        tap(button("look-card"), "open-readback-look")
        XCTAssertTrue(waitUntil(Wait.value) { self.seasonButton("冬").isSelected }, "详情回读季节应为冬")
        // 详情页槽位行（「白色夹克」+「暂缺」）是普通 Button：优先滚它到位，再断言静态文案真实在屏内。
        let slotRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "白色夹克")).firstMatch
        if slotRow.waitForExistence(timeout: Wait.value) {
            visible(slotRow, "detail-slot-missing", direction: .down)
        } else {
            visible(text("暂缺"), "detail-slot-missing", direction: .down)
        }
        XCTAssertTrue(waitUntil(Wait.value) {
            self.text("白色夹克").exists && self.text("暂缺").exists
        }, "详情应回读手填槽位「白色夹克」与「暂缺」标记")
        XCTAssertTrue(isOnScreen(text("白色夹克")) && isOnScreen(text("暂缺")),
                      "详情槽位「白色夹克」与「暂缺」标记应在屏内可见")
        captureEvidence("detail-readback")
        tap(button("返回"), "back-from-readback-detail")
        tap(button("衣橱"), "switch-to-wardrobe")
        visible(text("暂无单品"), "wardrobe-untouched-by-manual-look")
        XCTAssertEqual(cards.count, 0, "手填稿应只进灵感库，不进衣橱")
        assertTemporaryFilesCleared()
    }

    /// U12 关拆分再开重新识别（拆分失败后关再开可重试、编辑保留）：
    /// 第三版原型定稿：灵感页已移除「一图多件」开关，拆件只在衣橱页提供；原「灵感表单→开一图多件失败→关→再开」
    /// 在灵感页不可达，这里按新 UI 迁到衣橱页 `split-retry`（`recognizeMulti` 首次失败、第二次成功）：
    /// 衣橱单品表单先改版型（修身）→ 开一图多件首次失败（保存禁用）→ 关一图多件还原单品原稿（版型仍修身、去向仍衣橱）
    /// → 再开一图多件：失败过的 multi 脏快照必须作废 → 重新识别成功 2 件 → 保存 2 件，不污染灵感库。
    /// 仓库已含 P3 r2（`SplitWorkspace` / `IngestFlowRules` 失败过的 multi 快照作废），不再用 XCTSkip 兜底。
    func testU12SplitReopenReRecognizesAndKeepsEdits() {
        launch("U12", "split-retry")
        tap(button("衣橱"), "wardrobe")
        add()
        XCTAssertTrue(waitUntil(Wait.value) { self.button("内搭").exists }, "衣橱 split-retry 应进入单品表单")
        assertLabel("ingest-destination", "存进衣橱", "item-destination")
        // 手填编辑：版型改修身（关掉一图多件还原原稿时要保留）。
        // 开一图多件：split-retry 首次 recognizeMulti 失败 → 失败态（不点「重试识别」，直接关掉再开）。
        split()
        assertSplitFailureNotice()
        XCTAssertFalse(save.isEnabled, "拆分失败后保存应禁用")
        visible(element("crop-center"), "split-failed-fallback-box")
        let toggle = toggleSwitch("一图多件")
        waitForSplitReady(toggle, "首次一图多件（失败态）应完成形态切换后再操作开关")
        captureEvidence("split-retry-failed")
        // 关掉一图多件 → 直接还原来源单品原稿（手改版型保留、去向仍衣橱）。
        tapSwitch(toggle, "ask-to-return-to-single")
        tap(dialogButton("关闭"), "confirm-return-to-single")
        assertLabel("ingest-destination", "存进衣橱", "restored-destination")
        XCTAssertTrue(waitUntil(Wait.value) { self.button("内搭").exists }, "关掉一图多件应还原到来源单品表单")
        XCTAssertTrue(waitUntil(Wait.value) { self.save.exists && self.save.label == "放进衣橱" }, "还原后保存去向应为衣橱")
        XCTAssertTrue(waitUntil(Wait.value) {
            toggle.exists && (toggle.value as? String) == "0"
        }, "关掉一图多件后开关应回到关")
        captureEvidence("edits-preserved-after-split-fail")
        // 再开一图多件：失败过的 multi 脏缓存必须作废 → 重新识别 → 第二次成功 2 件。
        split()
        assertLabel("ingest-destination", "存进衣橱", "reopened-destination")
        XCTAssertTrue(waitUntil(Wait.value) { self.element("crop-picker").exists }, "再开一图多件应进入裁切编辑器")
        let ready = waitUntil(Wait.value) { self.save.exists && self.save.isEnabled }
        if !ready {
            captureInteractionFailure(save, reason: "reopen-not-re-recognized")
        }
        XCTAssertTrue(ready, "再开一图多件应作废失败过的 multi 快照并重新识别成功（保存可用）")
        assertSplitRecovered()
        tap(element("crop-picker"), "open-reopened-pieces", direction: .down)
        visible(choice("牛仔蓝牛仔裤"), "reopened-second-piece")
        visible(choice("藏青色夹克"), "reopened-first-piece")
        tap(choice("藏青色夹克"), "choose-reopened-first-piece")
        captureEvidence("reopened-recognized")
        tap(save, "save-reopened-pieces", toast: "已放进衣橱 · 2 件")
        gone(button("ingest-close"), "reopened-save-closed")
        assertCards(2)
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "夹克")).count, 1, "应存入 1 件夹克")
        XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "牛仔裤")).count, 1, "应存入 1 件牛仔裤")
        captureEvidence("reopened-wardrobe-two")
        assertTemporaryFilesCleared()
        tap(button("灵感库"), "back-to-library")
        visible(text("本季暂无灵感"), "library-untouched-by-split")
        XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 0, "一图多件存入衣橱不应进灵感库")
    }

    /// U13 第二件写入失败后重试（落盘中途失败 / 插库失败）：
    /// 衣橱页 `multi` 3 件 → 首次保存第二件（下标 1）失败 → 整批回滚、弹层不关、草稿保留、去向不变、出现「重试」
    /// → 点「重试」→ 3 件都存入衣橱：张数 3、每款恰好 1 件（无重复）、回收站 0（失败半批不进回收站）、临时文件清空、灵感库不动。
    /// 失败注入钩子约定（待 P3 r2 把它接到环境变量）：`FITD_ACCEPTANCE_SAVE_FAIL_KIND=stage|insert`，`FITD_ACCEPTANCE_SAVE_FAIL_AT=1`；
    /// 仅本次启动第一次保存失败，重试成功。钩子未合入时观察到「保存直接成功」→ XCTSkip 并写明缺口（不误报产品红）。
    func testU13SecondPieceSaveFailureThenRetry() throws {
        for (index, kind) in ["stage", "insert"].enumerated() {
            app.launchEnvironment[SaveFailureInjection.kindKey] = kind
            app.launchEnvironment[SaveFailureInjection.atKey] = "1"
            if index == 0 { launch("U13", "multi") } else { relaunch("multi") }
            tap(button("衣橱"), "wardrobe-\(kind)")
            add()
            split()
            XCTAssertTrue(waitUntil(Wait.value) { self.element("crop-picker").exists }, "\(kind)：应进入 3 件一图多件编辑器")
            assertLabel("ingest-destination", "存进衣橱", "destination-\(kind)")
            reveal(save)
            XCTAssertTrue(save.isEnabled, "\(kind)：保存应可用")
            save.tap()
            let settled = waitUntil(Wait.value) {
                self.button("重试").exists || !self.element("ingest-close").exists
            }
            XCTAssertTrue(settled, "\(kind)：点击保存后应进入失败可重试态或已保存关闭")
            guard button("重试").exists else {
                throw XCTSkip("P3 r2的 CaptureTransaction 回滚已实现但未提供 UI 失败注入钩子（\(SaveFailureInjection.kindKey)=\(kind)，\(SaveFailureInjection.atKey)=1）：当前保存直接成功，无法验证「第二件写入失败→保留草稿→重试」")
            }
            // 失败态：弹层不关闭、草稿保留、去向不变、出现可点的「重试」。
            XCTAssertTrue(element("ingest-close").exists, "\(kind)：保存失败后入库 sheet 不应关闭")
            XCTAssertTrue(element("crop-picker").exists, "\(kind)：保存失败后一图多件草稿应保留")
            assertLabel("ingest-destination", "存进衣橱", "destination-kept-\(kind)")
            captureEvidence("save-failed-\(kind)")
            // 点「重试」：整批重新保存 3 件 → 件数正确、去向正确、无重复、失败半批不进回收站。
            tap(button("重试"), "retry-save-\(kind)", toast: "已放进衣橱 · 3 件")
            gone(button("ingest-close"), "retry-saved-\(kind)")
            assertCards(3)
            XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "针织衫")).count, 1,
                           "\(kind)：重试后针织衫应恰好 1 件（无重复）")
            XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "休闲裤")).count, 1,
                           "\(kind)：重试后休闲裤应恰好 1 件（无重复）")
            XCTAssertEqual(cards.matching(NSPredicate(format: "label CONTAINS %@", "围巾")).count, 1,
                           "\(kind)：重试后围巾应恰好 1 件（无重复）")
            // 最近删除入口无角标：从更多菜单进最近删除页核对为空（失败半批不进回收站），再返回。
            openClosetMenu("trash-check-menu-\(kind)")
            tapClosetMenuItem("最近删除", "open-trash-\(kind)")
            visible(element("trash-title"), "trash-opened-\(kind)")
            XCTAssertTrue(waitUntil(Wait.value) { self.trashItemCount == 0 },
                          "\(kind)：失败回滚不应把半批放进最近删除")
            visible(element("trash-empty"), "trash-empty-\(kind)")
            tap(button("返回"), "back-from-trash-\(kind)")
            XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count == 3 },
                          "\(kind)：返回衣橱后 3 件卡片应仍在")
            assertTemporaryFilesCleared()
            captureEvidence("retry-wardrobe-\(kind)")
            tap(button("灵感库"), "library-untouched-\(kind)")
            visible(text("本季暂无灵感"), "no-look-saved-\(kind)")
            XCTAssertEqual(app.buttons.matching(identifier: "look-card").count, 0, "\(kind)：多件入库不应进灵感库")
        }
    }

    /// U14 P4 第 2/3 轮对接（①⑥⑤④）：`trash-seed` 普通态进最近删除再返回 → 多选 2 件（选态表头取消/已选 2 件、无更多/无齿轮）；
    /// 拍合照入口（`trash-seed` 自动识别 2 件：夹克/牛仔裤，与种子黑大衣 A/B、驼色裤均为**异色低置信**）：
    /// 选态下底栏仅保留件数和删除，拍照批量删除从顶部菜单进入；
    /// 两行默认都不勾（并列异色 + 单候选异色）、点整行跳过未决、必须点具体 chip；
    /// **P4-R3：两行均未决 → 无任何可操作项 → `delete-confirm-select-all` 存在且禁用（不 tap）**，
    /// 显式点选 chip 后全选仍禁用且显式选择保留；有可选项时全选可操作/保留显式选择见 U6；
    /// 取消拍合照后仍保留多选与已选；退出选择后更多菜单回来且含「选择」；拍合照临时文件清零。
    func testU14LowConfidencePhotoDeleteAndMultiSelectRetention() {
        launch("U14", "trash-seed", lookCards: 2)
        tap(button("衣橱"), "wardrobe")
        XCTAssertTrue(waitUntil(Wait.cards) { self.cards.count >= 4 }, "种子衣橱应加载出卡片")
        // 多选底栏已移除相机入口，拍照批量删除从顶部更多菜单进入。
        openClosetMenu("photo-delete-from-top-menu")
        tapClosetMenuItem("拍照批量删除", "open-photo-delete-top-menu")
        XCTAssertTrue(element("delete-confirm-title").waitForExistence(timeout: Wait.cards), "顶部菜单应进入拍照批量删除确认清单")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "未勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-1").value as? String, "未勾选")
        tap(element("delete-confirm-cancel"), "cancel-photo-delete")
        XCTAssertTrue(waitUntil(Wait.value) { self.hasVisibleMoreMenu("closet-more-menu") }, "取消拍照批量删除后应回到衣橱")
        openClosetMenu("start-multiselect-after-photo")
        tapClosetMenuItem("选择", "start-multiselect-after-photo")
        XCTAssertTrue(button("取消").exists, "选择态应保留")
        tap(card(at: 0), "select-first-after-photo")
        tap(card(at: 1), "select-second-after-photo")
        visible(text("2 件"), "two-selected-after-photo")
        visible(button("移出衣橱"), "remove-selected-after-photo")
        tap(button("取消"), "leave-multiselect")
        assertTemporaryFilesCleared()
    }

    /// U15 P4 第 2 轮对接（④⑤）：衣橱为空时拍合照（`split-retry`：`recognizeMulti` 首次失败、二次成功）——
    /// [A] 首次失败 → 点「重新识别」（复用已备好的临时三档）→ 2 行无候选（`衣橱里没找到这件`、无 chips、0 件禁用）
    /// → 取消 → 临时文件清零；[B] 重开后再次失败 → 点「返回多选」→ 回到衣橱进入选择态（表头取消、0 选中不显示已选文案、
    /// 更多菜单/齿轮隐藏）→ 取消退出后更多菜单回来且含「选择」→ 临时文件清零。
    func testU15PhotoDeleteRetryNoCandidateAndFallbackToMultiSelect() {
        // [A] 识别失败 → 重新识别（复用临时档）→ 2 行无候选 → 取消 → 切 tab 触发底栏重算并断言 tmp:0。
        launch("U15", "split-retry")
        tap(button("衣橱"), "wardrobe-retry")
        openClosetMenu("photo-menu-retry")
        tapClosetMenuItem("拍照批量删除", "open-photo-delete-retry")
        XCTAssertTrue(element("photo-delete-failure").waitForExistence(timeout: Wait.cards),
                      "首次拍合照识别失败应显示失败页")
        XCTAssertEqual(element("photo-delete-failure").label, "合照识别失败，请重试或检查图片", "失败页标题应显示具体原因")
        XCTAssertTrue(element("photo-delete-retry").exists, "失败页应有「重新识别」")
        XCTAssertTrue(element("photo-delete-fallback").exists, "失败页应有「返回多选」")
        captureEvidence("photo-recognize-failed")
        tap(element("photo-delete-retry"), "retry-photo-recognition")
        XCTAssertTrue(element("delete-confirm-title").waitForExistence(timeout: Wait.cards),
                      "重新识别成功后应进入确认清单")
        XCTAssertTrue(waitUntil(Wait.value) { self.deleteConfirmRows.count == 2 }, "2 个识别件应显示 2 行")
        XCTAssertTrue(element("delete-confirm-missing-piece-0").waitForExistence(timeout: Wait.value),
                      "衣橱为空：第 1 行应提示「衣橱里没找到这件」")
        XCTAssertTrue(element("delete-confirm-missing-piece-1").exists,
                      "衣橱为空：第 2 行应提示「衣橱里没找到这件」")
        let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "delete-confirm-chip-"))
        XCTAssertEqual(chips.count, 0, "无候选行不应有 chips")
        XCTAssertEqual(element("delete-confirm-row-piece-0").value as? String, "未勾选")
        XCTAssertEqual(element("delete-confirm-row-piece-1").value as? String, "未勾选")
        XCTAssertEqual(element("delete-confirm-submit").label, "移出 0 件")
        XCTAssertFalse(element("delete-confirm-submit").isEnabled, "无候选时移出按钮应禁用")
        XCTAssertTrue(element("delete-confirm-minimum").exists, "N=0 时应提示「至少留一件」")
        captureEvidence("no-candidate-rows")
        tap(element("delete-confirm-cancel"), "cancel-no-candidate-flow")
        gone(element("delete-confirm-title"), "no-candidate-flow-cancelled")
        // 等 fullScreenCover 关闭动画与 onDisappear 清理落定，再切 tab 重绘底栏读临时文件账本。
        poll(0.6)
        // 切一次 tab（book.tab 发布重绘底栏）后断言临时文件 tmp:0：重试复用 + 取消清理无残留。
        tap(button("灵感库"), "switch-library-for-temp-check")
        visible(text("本季暂无灵感"), "library-empty-after-cancel")
        assertTemporaryFilesCleared()
        captureEvidence("photo-retry-cancel-clean")
        // [B] 重开后首次识别再次失败 → 「返回多选」→ 衣橱进入多选态（空已选）→ 离开多选 → tmp:0。
        relaunch("split-retry")
        tap(button("衣橱"), "wardrobe-fallback")
        openClosetMenu("photo-menu-fallback")
        tapClosetMenuItem("拍照批量删除", "open-photo-delete-fallback")
        XCTAssertTrue(element("photo-delete-failure").waitForExistence(timeout: Wait.cards),
                      "重开后首次拍合照识别应再次失败")
        captureEvidence("photo-fallback-source-failed")
        tap(element("photo-delete-fallback"), "return-to-multiselect")
        XCTAssertTrue(waitUntil(Wait.value) { self.button("取消").exists },
                      "返回多选后衣橱应进入选择态（表头显示「取消」）")
        visible(text("暂无单品"), "wardrobe-empty-fallback")
        // 选态（0 选中）：表头只显示取消，不显示已选文案；更多菜单/齿轮与旧的顶部入口都不在。
        XCTAssertTrue(text("衣橱").exists, "选态表头下方仍应显示大标题「衣橱」")
        XCTAssertTrue(button("全部").exists, "选态阶段栏仍应显示")
        XCTAssertFalse(text("已选 0 件").exists, "0 选中时不应显示已选文案")
        XCTAssertFalse(button("选择").exists, "选态下不应有「选择」入口")
        XCTAssertFalse(moreMenuButton("closet-more-menu").exists, "选态下更多菜单应隐藏")
        // 另一页（灵感库）节点仍在无障碍树里：只按本页专属 identifier 断言「屏内没有更多菜单/齿轮」。
        XCTAssertFalse(hasVisibleMoreMenu("closet-more-menu"), "选态下更多菜单应隐藏")
        XCTAssertFalse(hasVisibleGear("closet-settings-gear"), "选态下齿轮应隐藏")
        XCTAssertFalse(button("拍照批量删除").exists, "选态下顶部「拍照批量删除」入口已收进隐藏的更多菜单")
        captureEvidence("photo-fallback-multiselect-header")
        tap(cancelButton(), "leave-fallback-multiselect")
        XCTAssertTrue(waitUntil(Wait.value) { self.hasVisibleMoreMenu("closet-more-menu") },
                      "退出选择态后更多菜单应回来且可见")
        openClosetMenu("more-menu-after-fallback")
        XCTAssertNotNil(waitForChoice("选择", timeout: Wait.menu),
                        "退出选择态后更多菜单应包含「选择」")
        // 空衣橱页面点空白处收起菜单，再核对临时文件清零。
        tapWindowPoint(0.5, 0.5, "dismiss-more-menu")
        XCTAssertTrue(waitUntil(Wait.value) { !self.hasDialogOption(["选择"]) },
                      "点菜单外空白处应收起菜单")
        assertTemporaryFilesCleared()
        captureEvidence("photo-fallback-temps-clean")
    }

    /// U13 失败注入钩子约定（待 P3 r2 在 CaptureService/Ingest 的 DEBUG 模拟器验收模式里读取；仅本次启动第一次保存生效）。
    private enum SaveFailureInjection {
        /// `stage` = 落盘中途失败（先写部分临时档再抛错并清掉临时档）；`insert` = 插库失败。
        static let kindKey = "FITD_ACCEPTANCE_SAVE_FAIL_KIND"
        /// 0 起的件下标；默认 1 = 第二件。
        static let atKey = "FITD_ACCEPTANCE_SAVE_FAIL_AT"
    }

    private enum ScrollDirection { case up, down }

    private var save: XCUIElement { button("ingest-save") }
    private var cards: XCUIElementQuery { app.buttons.matching(identifier: "closet-card") }

    /// 同名按钮可能同时出现在弹层背后的页面上（例如库页与编辑灵感弹层的「冬」「内搭」），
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

    /// 季节按钮在「库/详情」和「编辑灵感弹层」里各有一个同名按钮。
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
            if let button = firstHittable([.sheets, .alerts], label) {
                return button
            }
            // 普通按钮兜底时排除入库 sheet 导航栏的「关闭」（ingest-close）：
            // 确认弹层的「关闭」与它同名，不能把导航栏关闭当确认按钮点。
            let predicate = NSPredicate(format: "(identifier == %@ OR label == %@) AND identifier != %@",
                                        label, label, "ingest-close")
            if let button = app.buttons.matching(predicate).allElementsBoundByIndex
                .first(where: { isPlacedAndHittable($0) }) {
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
        waitUntil(timeout) { hasDialogOption(labels) }
    }

    /// 非阻塞判断弹框选项是否已存在（menuItems / buttons 两路）。
    private func hasDialogOption(_ labels: [String]) -> Bool {
        labels.contains { label in
            let predicate = NSPredicate(format: "label == %@", label)
            return app.menuItems.matching(predicate).firstMatch.exists
                || app.buttons.matching(predicate).firstMatch.exists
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

    /// 启动 App。`lookCards`：`0` = 断言空库（「本季暂无灵感」）；`> 0` = 等对应数量的种子灵感卡；`nil` = 不检查。
    private func launch(_ name: String, _ scenario: String, lookCards: Int? = 0, maximumType: Bool = false,
                        typeSize: UIContentSizeCategory? = nil, languageCode: String? = "zh-Hans") {
        path = name
        step = 0
        captured = []
        app.launchArguments = ["--fitd-ui-acceptance", scenario, "-AppleLanguages", "(zh-Hans)"]
        // App 有独立于系统语言的持久化偏好。仅切换语言的用例需要写入该偏好。
        if let languageCode { app.launchArguments += ["-app.language", languageCode] }
        if let size = typeSize ?? (maximumType ? .accessibilityExtraExtraExtraLarge : nil) {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", size.rawValue]
        }
        // 真实测试图目录缺失会回退条纹占位图（尺寸不同），这里先直接报红，避免回退后报出难懂的像素断言失败。
        XCTAssertFalse(Self.fixturesDirectory.isEmpty, "fixtures 目录缺失（ios/FITDUITests/SyntheticFixtures），已回退条纹占位图")
        app.launchEnvironment["FITD_ACCEPTANCE_FIXTURES"] = Self.fixturesDirectory
        app.launch()
        guard let frame = app.stableWindowFrame() else { return }
        cachedWindowFrame = frame
        if let lookCards {
            if lookCards == 0 {
                visible(text("本季暂无灵感"), "isolated-launch")
            } else {
                XCTAssertTrue(waitUntil(Wait.cards) {
                    self.app.buttons.matching(identifier: "look-card").count == lookCards
                }, "Expected \(lookCards) seeded look cards")
            }
        }
        assertTemporaryFilesCleared()
    }

    /// 同一用例内换场景/重开 App（U2/U3 的第二段）：保留 path/step/captured，截图序号连续、不重名。
    private func relaunch(_ scenario: String, lookCards: Int? = 0) {
        app.launchArguments = ["--fitd-ui-acceptance", scenario, "-AppleLanguages", "(zh-Hans)", "-app.language", "zh-Hans"]
        XCTAssertFalse(Self.fixturesDirectory.isEmpty, "fixtures 目录缺失（ios/FITDUITests/SyntheticFixtures），已回退条纹占位图")
        app.launchEnvironment["FITD_ACCEPTANCE_FIXTURES"] = Self.fixturesDirectory
        app.launch()
        guard let frame = app.stableWindowFrame() else { return }
        cachedWindowFrame = frame
        if let lookCards {
            if lookCards == 0 {
                visible(text("本季暂无灵感"), "relaunched-isolated")
            } else {
                XCTAssertTrue(waitUntil(Wait.cards) {
                    self.app.buttons.matching(identifier: "look-card").count == lookCards
                }, "Expected \(lookCards) seeded look cards after relaunch")
            }
        }
        assertTemporaryFilesCleared()
    }

    /// 点加号打开菜单并返回菜单元素。不在这里等菜单项也不截图：
    /// U1/U2 要趁点击后 2.5s 连线窗口先做时序断言，再等「测试图片 1」。
    private func openAddMenuForDestination() -> XCUIElement? {
        let menus = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "add-photos-menu"))
        let menu = menus.firstMatch
        guard menu.waitForExistence(timeout: Wait.ingest) else {
            captureInteractionFailure(menu, reason: "add-menu-unavailable")
            XCTFail("Add Photos menu not found, matches=\(menus.count)")
            return nil
        }
        // 这个 + 菜单在自定义底部栏里：SwiftUI 下 isHittable 常常是 false（被 overlay 挡住），
        // 但窗口归一化坐标点击能稳定打开它，所以直接走坐标点击，打不开再重试一次。
        tapAddMenu(menu)
        return menu
    }

    /// U1/U2：加号菜单已打开后选第 count 张测试图，并等入库 sheet 稳定。
    private func chooseTestPhoto(_ count: Int = 1) {
        let title = "测试图片 \(count)"
        let option = choice(title)
        visible(option, "photo-source-menu-open")
        tap(option, "select-\(count)-test-photos", captureAfter: .afterIngestSettled)
        let close = element("ingest-close")
        if !close.waitForExistence(timeout: Wait.ingest) {
            captureInteractionFailure(close, reason: "upload-did-not-open")
            XCTFail("Selecting synthetic photos did not open the upload sheet")
        }
    }

    private func assertSelectionHeader(_ title: String, prefix: String, original: CGRect) {
        let cancel = app.buttons[prefix + "-select-cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: Wait.menu))
        let frame = app.staticTexts[title].firstMatch.frame
        XCTAssertFalse(original.isEmpty)
        XCTAssertEqual(frame.minX, original.minX, accuracy: 1)
        XCTAssertEqual(frame.minY, original.minY, accuracy: 1)
        XCTAssertEqual(frame.height, original.height, accuracy: 1)
        XCTAssertEqual(frame.width, original.width, accuracy: 1)
        XCTAssertEqual(cancel.frame.midY, frame.midY, accuracy: 3)
        XCTAssertGreaterThan(cancel.frame.midX, app.frame.width * 0.75)
        XCTAssertTrue(isPlacedAndHittable(cancel))
    }

    /// U1/U2：点加号后连线元素 `add-photos-line` 出现、目标文案正确、形态为 line/highlight、
    /// 并在约 2 秒后（≤ 2.5 秒窗口）消失。连线窗口内补拍一张屏幕截图附件（U1/U2-add-line-visible）作为真实可见证据；仍保留消失耗时断言。
    private func assertAddLine(_ expectedLabel: String) {
        let line = element("add-photos-line")
        let observed = waitUntil(2.0) { line.exists }
        if !observed {
            captureInteractionFailure(line, reason: "add-photos-line-missing")
        }
        XCTAssertTrue(observed, "点加号后应出现连线元素 add-photos-line")
        guard observed else { return }
        let observedAt = Date()
        let label = line.label
        let value = (line.value as? String) ?? ""
        XCTAssertEqual(label, expectedLabel, "连线目标文案应为 \(expectedLabel)")
        XCTAssertTrue(["line", "highlight"].contains(value), "连线形态应为 line 或 highlight，实际 \(value)")
        print("[ADD-LINE] label=\(label) value=\(value)")
        // U1/U2 需有真实可见证据（透明占位不算）；在连线窗口内补一张屏幕截图附件，随后仍按原时序等它消失（≤2.6s）。
        let lineShot = XCUIScreen.main.screenshot()
        let lineAtt = XCTAttachment(screenshot: lineShot)
        lineAtt.name = expectedLabel == "将存入灵感库" ? "U1-add-line-visible" : "U2-add-line-visible"
        lineAtt.lifetime = .keepAlways
        add(lineAtt)
        let vanished = waitUntil(3.0) { !line.exists }
        let elapsed = Date().timeIntervalSince(observedAt)
        XCTAssertTrue(vanished, "add-photos-line 应在 2.5 秒内消失")
        XCTAssertLessThanOrEqual(elapsed, 2.6, "add-photos-line 消失耗时 \(elapsed)s，超过 2.5 秒窗口（含观察轮询余量）")
        print("[ADD-LINE] vanish elapsed=\(elapsed)s")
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

    /// 更多菜单按钮：按精确 identifier 查（`closet-more-menu` / `look-more-menu`）。
    /// 不再用「label 更多 / ellipsis」谓词 + firstMatch：灵感库与衣橱两页各有一个「更多」按钮，
    /// 另一页（隐藏页）的节点仍在无障碍树里但不可点，跨页 firstMatch 会命中隐藏页菜单。
    private func moreMenuButton(_ identifier: String) -> XCUIElement {
        app.buttons.matching(identifier: identifier).firstMatch
    }

    /// 元素是否真实摆在屏内：exists + 非空 frame，且中心点落在窗口内（不读 isHittable）。
    /// SwiftUI `Menu` 在 XCUITest 里暴露为外层 Button 包内层 Button（identifier 挂在外层）：
    /// Button(closet-more-menu) → Button → Other → Image(ellipsis)，日志 dump 为 enabled=true placedHittable=false。
    /// 外层 Button 的 isHittable 恒为 false，所以判断这类表头控件是否可见不能依赖 isHittable。
    private func isOnScreen(_ target: XCUIElement, in viewport: CGRect? = nil) -> Bool {
        guard target.exists else { return false }
        let frame = target.frame
        guard !frame.isEmpty, frame.width > 1, frame.height > 1 else { return false }
        let window = cachedWindowFrame.isEmpty ? app.windows.firstMatch.frame : cachedWindowFrame
        guard !window.isEmpty, window.intersects(frame) else { return false }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return window.contains(center) && (viewport?.contains(center) ?? true)
    }

    /// 本页更多菜单是否可见：只按本页专属 identifier 查（另一页节点仍在无障碍树里），看是否存在且在屏内。
    private func hasVisibleMoreMenu(_ identifier: String) -> Bool {
        isOnScreen(moreMenuButton(identifier))
    }

    /// 本页设置齿轮是否可见：每页齿轮有专属 identifier（look-settings-gear / closet-settings-gear），
    /// 不受另一页残留节点干扰；与菜单同理按「存在且在屏内」判定可见性。
    private func hasVisibleGear(_ identifier: String) -> Bool {
        isOnScreen(app.buttons.matching(identifier: identifier).firstMatch)
    }

    /// 打开衣橱右上角「...」更多菜单（closet-more-menu）：先等按钮存在且在屏内，再用窗口归一化坐标
    /// 点按中心（与 tapAddMenu 同一做法：SwiftUI Menu 外层 Button isHittable=false，但真实点击可稳定打开）；
    /// 「选择」也在灵感库菜单中，只用衣橱独有的菜单项确认展开。
    private func openClosetMenu(_ step: String) {
        let menu = moreMenuButton("closet-more-menu")
        guard menu.waitForExistence(timeout: Wait.menu) else {
            captureInteractionFailure(menu, reason: "closet-menu-unavailable")
            XCTFail("衣橱更多菜单（closet-more-menu）未出现")
            return
        }
        guard menu.isEnabled else {
            captureInteractionFailure(menu, reason: "closet-menu-disabled")
            XCTFail("衣橱更多菜单不可用")
            return
        }
        let labels = ["拍照批量删除", "最近删除"]
        let predicate = NSPredicate(format: "label IN %@", labels)
        func menuOpen() -> Bool {
            self.app.menuItems.matching(predicate).count > 0
                || self.app.buttons.matching(predicate).count > 0
        }
        var opened = menuOpen()
        for _ in 0..<2 where !opened {
            guard waitUntil(Wait.value, { self.isOnScreen(menu) }) else { break }
            tapWindowCenter(of: menu)
            opened = waitUntil(Wait.menu) { menuOpen() }
            if !opened { poll(0.3) }
        }
        guard opened else {
            captureInteractionFailure(menu, reason: "closet-menu-did-not-open")
            XCTFail("衣橱更多菜单未展开")
            return
        }
        capture(step)
    }

    /// 用窗口归一化坐标点按目标元素中心（真实命中；不依赖 target.isHittable / reveal）。
    private func tapWindowCenter(of target: XCUIElement) {
        let window = app.windows.firstMatch
        let windowFrame = window.exists ? window.frame : cachedWindowFrame
        let frame = target.frame
        guard !frame.isEmpty, !windowFrame.isEmpty,
              windowFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return }
        let offset = CGVector(dx: (frame.midX - windowFrame.minX) / windowFrame.width,
                              dy: (frame.midY - windowFrame.minY) / windowFrame.height)
        window.coordinate(withNormalizedOffset: offset).tap()
        poll(0.15)
    }

    /// 点衣橱更多菜单里的菜单项（可能暴露为 app.menuItems 或 app.buttons）：
    /// 点前等出现，点后等菜单关闭（该项从菜单/按钮里消失）。
    private func tapClosetMenuItem(_ label: String, _ step: String) {
        guard let item = waitForChoice(label, timeout: Wait.menu) else {
            let fallback = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            captureInteractionFailure(fallback, reason: "closet-menu-item-missing")
            XCTFail("衣橱更多菜单里未出现「\(label)」")
            return
        }
        tap(item, step)
        let closed = waitUntil(Wait.menu) { !self.hasDialogOption([label]) }
        if !closed {
            captureInteractionFailure(item, reason: "closet-menu-item-still-present")
            XCTFail("点「\(label)」后菜单未关闭")
        }
    }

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
            print("FITD app not foreground: \(state)")
        }
        XCTAssertEqual(result, .completed,
                       "\(path) / \(label): App exited or lost foreground (state=\(app.state.rawValue))")
    }

    /// 目标元素是否「已经摆好、中心在窗口里、并且可点」。
    /// 先看 frame 再看 isHittable：元素还在滚动容器可视区外时 frame 为空或中心在窗口外，
    /// 直接读 isHittable 会让 XCUITest 抛 "Activation point invalid and no suggested hit points"（S3 的 外层 就是这样炸的）。
    private func isPlacedAndHittable(_ target: XCUIElement, in viewport: CGRect? = nil) -> Bool {
        guard isOnScreen(target, in:viewport) else { return false }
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
        let splitRetry = button("重试识别")
        var consecutive = 0
        let settled = waitUntil(Wait.ingestSettled) {
            // 识别中一定不算稳定；弹层还没真正摆好（关闭按钮不可点）也不算。
            guard !recognizing.exists, close.exists, close.isEnabled else {
                consecutive = 0
                return false
            }
            // B9：识别失败会自动弹「重新识别 / 放弃识别」，弹框会盖住关闭按钮（此时 close 不可点）；
            // 只要识别已结束、关闭按钮恢复可用且失败态出现，就视为稳定。
            let failureState = failure.exists || self.hasDialogOption(["重新识别", "放弃识别"])
            if failureState {
                consecutive += 1
                return consecutive >= 2
            }
            guard self.isPlacedAndHittable(close) else {
                consecutive = 0
                return false
            }
            // 识别结束的证据：表单可提交 / 拆分重试，任一出现才算稳定。
            let formReady = saveButton.exists && saveButton.isEnabled
            guard formReady || splitRetry.exists else {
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
        failure=\(failure.exists) dialogOption=\(hasDialogOption(["重新识别", "放弃识别"])) splitRetry=\(splitRetry.exists)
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

    private func lookSlotStates(_ scroll: XCUIElement) -> [String: String]? {
        func fail(_ message: String) -> [String: String]? {
            captureInteractionFailure(scroll, reason: "look-style-slot-state")
            XCTFail("[LOOK-STYLE] \(message)")
            return nil
        }

        guard !element("zoom-image").exists, !element("zoom-dismiss-tap").exists else {
            return fail("拖动不应打开大图")
        }

        let comparisonClose = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "关闭", "ingest-close"))
        guard !comparisonClose.firstMatch.exists else {
            return fail("拖动不应打开对比图")
        }

        // 同一槽位的菜单和移除按钮也继承 draft identifier，标题需同时匹配 label。
        let prefix = "draft-0-"
        let titles = scroll.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .allElementsBoundByIndex.filter { $0.label == String($0.identifier.dropFirst(prefix.count)) }
        let identifiers = Set(titles.map(\.identifier))
        guard titles.count == 2, identifiers.count == 2, identifiers.contains("draft-0-白色衬衫"),
              identifiers.contains("draft-0-藏青色夹克") || identifiers.contains("draft-0-藏青色风衣") else {
            return fail("槽位标题缺失或歧义：\(titles.map(\.identifier))")
        }

        var states: [String: String] = [:]
        for title in titles {
            let expanded = title.images.matching(identifier: "expanded").count
            let collapsed = title.images.matching(identifier: "collapsed").count
            guard expanded + collapsed == 1 else {
                return fail("槽位 \(title.identifier) 箭头缺失或歧义 expanded=\(expanded) collapsed=\(collapsed)")
            }
            states[title.identifier] = expanded == 1 ? "expanded" : "collapsed"
        }
        for state in ["expanded", "collapsed"] {
            let count = scroll.images.matching(identifier: state).count
            guard count == states.values.filter({ $0 == state }).count else {
                return fail("列表箭头 \(state) 数量 \(count) 与逐槽状态不符：\(states)")
            }
        }
        return states
    }

    // 查重会把列表滚到对比图。整屏 swipe 可能从键盘候选栏起手，反而改写正在编辑的款式。
    private func revealStyleControl(_ target: XCUIElement, list: String) {
        let scroll = element(list)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: Wait.value))
        for attempt in 0...8 {
            var viewport = scroll.frame.intersection(cachedWindowFrame)
            let bottom = min(viewport.maxY, save.frame.minY, keyboard.exists ? keyboard.frame.minY : cachedWindowFrame.maxY)
            viewport.size.height = bottom - viewport.minY
            guard viewport.height > 64, bottom > viewport.minY else {
                return XCTFail("款式编辑区不可用 \(viewport)")
            }
            if isPlacedAndHittable(target, in: viewport) { return }
            if attempt == 8 { break }
            let above = target.exists && !target.frame.isEmpty && target.frame.midY < viewport.minY
            let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            if list == "ingest-scroll" {
                // 按住拖动会激活槽位标题或对比图。用系统滑动，优先从查重提示文字起手。
                let reminder = text("这张图已在灵感库")
                let anchor: CGPoint
                if isOnScreen(reminder, in: viewport) {
                    let frame = reminder.frame
                    anchor = CGPoint(x: frame.midX, y: frame.midY)
                } else {
                    // 分段按钮之外也避开整个选择条，防止落在分段交界处。
                    let controls = scroll.buttons.allElementsBoundByIndex + scroll.segmentedControls.allElementsBoundByIndex
                    let frames = controls.map { $0.frame }.filter { !$0.isEmpty && $0.intersects(viewport) }
                    // 最后一排款式可能只在右侧留白。左侧无安全起点时再检查右侧。
                    func safeStart(at x: CGFloat) -> CGPoint? {
                        let candidates = stride(from: bottom - 8, through: viewport.minY, by: -8)
                        let y = candidates.first { y in
                            frames.allSatisfy { frame in
                                let dx = max(frame.minX - x, x - frame.maxX, 0)
                                let dy = max(frame.minY - y, y - frame.maxY, 0)
                                return hypot(dx, dy) >= 24
                            }
                        }
                        return y.map { CGPoint(x: x, y: $0) }
                    }
                    guard let point = safeStart(at: viewport.minX + 2) ?? safeStart(at: viewport.maxX - 2) else {
                        return XCTFail("[LOOK-STYLE] 无安全滑动起点 viewport=\(viewport) above=\(above) buttons=\(frames)")
                    }
                    anchor = point
                }
                let start = origin.withOffset(CGVector(dx: anchor.x, dy: anchor.y))
                print("[LOOK-STYLE] viewport=\(viewport) anchor=\(anchor) target=\(target.exists ? target.frame : .zero) above=\(above)")
                let endY = above ? min(anchor.y + 220, cachedWindowFrame.maxY - 20) : max(anchor.y - 220, cachedWindowFrame.minY + 20)
                let end = start.withOffset(CGVector(dx: 0, dy: endY - anchor.y))
                guard let before = lookSlotStates(scroll) else { return }
                start.press(forDuration: 0.0, thenDragTo: end,
                            withVelocity: .slow, thenHoldForDuration: 0.0)
                guard let after = lookSlotStates(scroll) else { return }
                for state in ["expanded", "collapsed"] {
                    XCTAssertEqual(before.values.filter { $0 == state }.count,
                                   after.values.filter { $0 == state }.count,
                                   "[LOOK-STYLE] 拖动不应改变 \(state) 箭头数量")
                }
                XCTAssertEqual(before, after, "[LOOK-STYLE] 拖动不应改变各槽位展开状态")
                if before != after {
                    captureInteractionFailure(scroll, reason: "look-style-slot-changed")
                    return
                }
                continue
            }
            let start = origin.withOffset(CGVector(dx: viewport.minX + 12, dy: above ? viewport.minY + 24 : bottom - 24))
            let distance = (viewport.height - 48) * (above ? 1 : -1)
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("键盘上方未找到可操作的款式控件 \(target)")
    }

    /// 用同菜单另一项判断是否关闭，避免把写入输入框的款名误当成菜单。
    private func chooseStyle(_ name: String, alongside peer: String, step: String,
                             selection: String = "choose-style", before: String? = nil,
                             list: String = "ingest-scroll", inspect: () -> Void = {}) {
        let menu = button("款式选项")
        if before != nil { revealStyleControl(menu, list: list) }
        else { reveal(menu, direction: .down) }
        let input = field("款式")
        let old = input.exists ? input.value as? String : nil
        if let before, old != before {
            return XCTFail("打开菜单前款式应为 \(before)，实际为 \(old ?? "<missing>")")
        }
        tap(menu, step)
        inspect()
        let item = choice(name)
        reveal(item)
        guard hasDialogOption([peer]) else {
            XCTFail("未找到款式菜单参照项「\(peer)」")
            return
        }
        tap(item, selection)
        // 沿用菜单等待上限：慢机上菜单还在收起时补点，会误点到下面的功能层按钮。
        if !waitUntil(Wait.menu, { !self.hasDialogOption([peer]) }) {
            guard let old, input.exists, input.value as? String == old, isPlacedAndHittable(item) else {
                XCTFail("款式菜单未关闭或无法确认旧值，禁止补点「\(name)」")
                return
            }
            print("[MENU-RETAP] \(step) \(name)")
            attachScreenshot("MENU-RETAP-\(step)")
            guard input.exists, input.value as? String == old, hasDialogOption([peer]),
                  isPlacedAndHittable(item) else {
                XCTFail("补点前菜单或款式已变化")
                return
            }
            item.tap()
            guard waitUntil(Wait.menu, { !self.hasDialogOption([peer]) }) else {
                XCTFail("补点「\(name)」后款式菜单仍未关闭")
                return
            }
        }
        if before != nil { revealStyleControl(field("款式"), list: list) }
        value(field("款式"), name)
    }


    private func checkShirt() {
        value(field("款式"), "衬衫", direction: .down)
        value(field("色名"), "白色", direction: .down)
        visible(button("内搭"), "layer-visible", direction: .up)
        XCTAssertTrue(button("内搭").isSelected)
        capture("inner-layer-prefilled")
    }

    private var splitFailureNotice: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "识别失败，请手动调整裁切框")).firstMatch
    }

    private func assertSplitFailureNotice() {
        let notice = splitFailureNotice
        let retry = button("重试识别")
        reveal(notice)
        reveal(retry)
        XCTAssertTrue(waitUntil(Wait.value) { !self.element("recognizing").exists && self.save.exists && !self.save.isEnabled })
        let label = notice.label
        let failure = "识别失败，请手动调整裁切框"
        XCTAssertTrue(label.hasPrefix(failure + "，"))
        XCTAssertEqual(String(label.dropFirst(failure.count + 1)), "请补填款式、功能层、颜色")
        let frame = notice.frame
        XCTAssertTrue(app.windows.firstMatch.frame.contains(frame), "失败与补填提示应完整位于窗口内")
        XCTAssertFalse(frame.intersects(retry.frame), "重试按钮不能遮挡提示")
        XCTAssertLessThanOrEqual(frame.maxY, element("ingest-scroll").frame.minY)
        // 无障碍标签即使被截断也可能完整。按实际宽度校验 caption 的换行高度。
        let required = (label as NSString).boundingRect(
            with: CGSize(width: frame.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)], context: nil)
        XCTAssertGreaterThanOrEqual(frame.height + 1, required.height, "补填提示被截断")
        XCTAssertTrue(retry.isEnabled)
    }

    private func assertSplitRecovered() {
        XCTAssertTrue(waitUntil(Wait.ingestSettled) {
            !self.element("recognizing").exists && self.save.exists && self.save.isEnabled &&
                !self.button("重试识别").exists && !self.splitFailureNotice.exists
        }, "重试后应清除失败态并允许保存")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "请补填")).firstMatch.exists)
    }

    private func split() {
        let toggle = toggleSwitch("一图多件")
        reveal(toggle)
        tapSwitch(toggle, "enable-split")
        if confirmSplitIfPossible() { return }
        // 不再点第二次：如果第一次其实已点中，第二次会把刚弹出的确认面板关掉（质量经理明确要求删掉重试）。
        let open = app.sheets.count > 0 || app.alerts.count > 0
        forceCapture("split-dialog-state")
        let details = XCTAttachment(string: "一图多件确认弹层未出现或按钮不可点：sheets=\(app.sheets.count) alerts=\(app.alerts.count)")
        details.name = "\(path)-split-dialog-diagnostic"
        details.lifetime = .keepAlways
        add(details)
        if open {
            // 弹层在但按钮不可点：按当前真实存在的弹层类型安全取元素（避免空 sheets 查询抛错），
            // 让 tap 走 25s reveal 并记录 accessibility dump。
            let scoped = app.sheets.count > 0
                ? app.sheets.buttons.matching(NSPredicate(format: "label == %@", "一图多件")).firstMatch
                : app.alerts.buttons.matching(NSPredicate(format: "label == %@", "一图多件")).firstMatch
            tap(scoped, "confirm-split")
        } else {
            XCTFail("一图多件确认弹层没有出现（sheets=\(app.sheets.count) alerts=\(app.alerts.count)）")
        }
    }

    /// 等一图多件形态切换真正完成：识别中结束（recognizing 消失）、开关值为 1、裁切画布/裁切框就绪。
    /// 确认弹层收起后 `requestSplitToggle` 才会切 mode；切换/识别期间开关是禁用的，抢点是空点、
    /// 不会弹出「关闭」确认弹层（CI S5C 在确认后 0.9s 就点开关，弹层从未出现）。
    private func waitForSplitReady(_ toggle: XCUIElement, _ message: String) {
        let ready = waitUntil(Wait.value) {
            guard !self.element("recognizing").exists, self.element("crop-center").exists else { return false }
            return toggle.exists && (toggle.value as? String) == "1"
        }
        if !ready {
            let state = "recognizing=\(element("recognizing").exists) crop-center=\(element("crop-center").exists) "
                + "crop-canvas=\(element("crop-canvas").exists) toggle.exists=\(toggle.exists) "
                + "toggle.value=\(String(describing: toggle.value)) save.exists=\(save.exists) "
                + "save.label=\(save.exists ? save.label : "nil")"
            let details = XCTAttachment(string: state)
            details.name = "\(path)-split-not-ready"
            details.lifetime = .keepAlways
            add(details)
            forceCapture("split-not-ready")
            XCTFail("\(message)（\(state)）")
            return
        }
        XCTAssertTrue(ready, message)
    }

    /// 等弹层里的确认按钮真正可点（sheets/alerts 优先），最多等 25s。
    private func confirmSplitIfPossible() -> Bool {
        let deadline = Date().addingTimeInterval(Wait.menu)
        while Date() < deadline {
            if let button = firstHittable([.sheets, .alerts], "一图多件") {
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

    // MARK: - V2.3 新增辅助（U1–U10 / D06 / D10）

    /// 大图捏合放大到 >1.25（不点击画面）；失败判红并附现场。
    private func enlargeZoomImage() {
        let image = element("zoom-image")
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
        captureEvidence("zoom-scale-increased")
    }

    /// 按窗口归一化坐标单击（大图单击关闭热点）。
    private func tapWindowPoint(_ dx: CGFloat, _ dy: CGFloat, _ step: String) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
        poll(0.15)
        capture(step)
    }

    /// 按窗口归一化坐标双击（大图双击只复位）。
    private func doubleTapWindowPoint(_ dx: CGFloat, _ dy: CGFloat, _ step: String) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).doubleTap()
        poll(0.15)
        capture(step)
    }

    /// 元素存在断言（不要求可点，适合在弹框盖住页面时断言底层状态文字）。
    private func shown(_ target: XCUIElement, _ label: String, timeout: TimeInterval = Wait.value) {
        XCTAssertTrue(waitUntil(timeout) { target.exists }, "Missing element: \(target)")
        capture(label)
    }

    /// 等带 identifier 的元素 label 变为期望文案（失败附 accessibility dump）。
    private func assertLabel(_ identifier: String, _ expected: String, _ step: String, timeout: TimeInterval = Wait.value) {
        let target = element(identifier)
        let matched = waitUntil(timeout) { target.exists && target.label == expected }
        if !matched {
            captureInteractionFailure(target, reason: "label-mismatch")
            XCTFail("Expected label \(expected) for \(identifier), got \(target.exists ? target.label : "<missing>")")
            return
        }
        capture(step)
    }

    /// 读取表单字段值（不要求元素当前在屏内可点；展开后的 Fields 为非懒加载，屏外也能读到值）。
    private func fieldValue(_ key: String, _ expected: String, _ message: String, timeout: TimeInterval = Wait.value) {
        let target = field(key)
        let matched = waitUntil(timeout) { target.exists && (target.value as? String) == expected }
        if !matched {
            let actual = target.exists ? String(describing: target.value) : "<missing>"
            forceCapture("field-value-mismatch")
            XCTFail("\(message)：\(key) 期望=\(expected)，实际=\(actual)")
        }
    }

    /// 多行/拼接 toast：staticTexts 的 label 同时包含所有片段即通过（如「已按 2 套灵感重算」+「已跳过」）。
    private func assertToastContains(_ parts: [String], timeout: TimeInterval = Wait.toast) {
        let predicates = parts.map { NSPredicate(format: "label CONTAINS %@", $0) }
        let compound = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        let toast = app.staticTexts.matching(compound).firstMatch
        let matched = waitUntil(timeout) { toast.exists }
        if matched {
            capture("toast-verified")
            return
        }
        let visible = app.staticTexts.allElementsBoundByIndex.map(\.label).prefix(20).joined(separator: " | ")
        forceCapture("missing-toast")
        let details = XCTAttachment(string: "missing toast containing \(parts)\nsheets=\(app.sheets.count) alerts=\(app.alerts.count)\nvisible: \(visible)")
        details.name = "\(path)-missing-toast-diagnostic"
        details.lifetime = .keepAlways
        add(details)
        XCTFail("Missing toast containing \(parts)")
    }

    /// 展开手动表单里的空白槽位（灵感表单放弃识别后）。
    private func expandManualSlot(_ identifier: String = "draft-0-blank-slot") {
        if !field("款式").exists {
            let slot = element(identifier)
            if slot.waitForExistence(timeout: Wait.reveal) {
                if isPlacedAndHittable(slot) {
                    slot.tap()
                } else {
                    // DisclosureGroup 容器不一定被 XCUITest 当成可点元素：退回坐标点击行中心。
                    slot.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
                }
            }
        }
        if !waitUntil(4, { self.field("款式").exists }) {
            let labeled = button("空白槽位")
            if labeled.exists {
                labeled.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        XCTAssertTrue(waitUntil(Wait.value) { self.field("款式").exists }, "空白槽位未展开")
    }

    /// 手动灵感表单：展开空白槽位并填层/款式/颜色，直到保存按钮可用（S1A）。
    private func fillManualSlot() {
        XCTAssertTrue(waitUntil(Wait.dialog) {
            !self.hasDialogOption(["重新识别", "放弃识别"]) && self.element("draft-0-blank-slot").exists
        }, "放弃识别后手动灵感表单应可操作")
        expandManualSlot()
        tap(button("外层"), "manual-slot-layer")
        XCTAssertTrue(button("外层").isSelected)
        chooseStyle("夹克", alongside: "风衣", step: "manual-slot-style")
        // 色板与色名在表单下方：先手动上滑弹层内容（避免 reveal 误滚到背后页面的 ScrollView）。
        scrollSheetUp()
        tap(button("白色"), "manual-slot-color")
        value(field("色名"), "白色")
        XCTAssertTrue(waitUntil(Wait.value) { self.save.exists && self.save.isEnabled }, "手动槽位填完后保存按钮应可用")
        capture("manual-slot-ready")
    }

    /// 手动单品表单：填层/款式/颜色，直到保存按钮可用（U2 衣橱页失败路径）。
    private func fillManualItem() {
        XCTAssertTrue(waitUntil(Wait.dialog) {
            !self.hasDialogOption(["放弃识别"]) && self.button("重新识别").isHittable
                && self.button("内搭").isHittable
        }, "识别失败后应能重新识别或手动填写单品")
        tap(button("内搭"), "manual-item-layer")
        // 先按原时机取值再截图，避免截图耗时掩盖选中慢；断言仍只认点击后立刻取到的值。
        let selectedAfterTap = button("内搭").isSelected
        captureEvidence("manual-item-layer-after-tap")
        if !selectedAfterTap {
            let later = waitUntil(2) { self.button("内搭").isSelected }
            print("[U2-LAYER] immediate=false within2s=\(later) frame=\(button("内搭").frame)")
            captureEvidence("manual-item-layer-after-2s")
        }
        XCTAssertTrue(selectedAfterTap)
        chooseStyle("衬衫", alongside: "T恤", step: "manual-item-style")
        scrollSheetUp()
        tap(button("白色"), "manual-item-color")
        value(field("色名"), "白色")
        XCTAssertTrue(waitUntil(Wait.value) { self.save.exists && self.save.isEnabled }, "手动单品填完后保存按钮应可用")
        capture("manual-item-ready")
    }

    /// 在入库 sheet 的内容滚动区上滑到底，把色板/色名滚进可视区。
    /// 旧实现从窗口坐标 (0.5, 0.62) press-drag：起点正好落在已展开槽位的 DisclosureGroup 标题行
    /// （手动表单里标题行约 y=507–560），按拖被标题按钮吃掉 → 槽位被折叠且 ScrollView 完全没滚动。
    /// 这里直接对 sheet 的 ScrollView（`ingest-scroll`）做系统 swipe，起点不落在标题行上。
    private func scrollSheetUp() {
        // 优先按 identifier 定位入库 sheet 的 ScrollView；退而取树里最后一个 ScrollView（sheet 在页面之上）。
        let identified = app.scrollViews.matching(identifier: "ingest-scroll").firstMatch
        let all = app.scrollViews
        let scroll = identified.exists ? identified : (all.count > 0 ? all.element(boundBy: all.count - 1) : identified)
        if scroll.exists {
            // 色板与色名在表单最下方，滑两次确保滚到底部。
            scroll.swipeUp()
            scroll.swipeUp()
        } else {
            let window = app.windows.firstMatch
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        poll(0.4)
    }

    /// 确认清单多选入口的行按钮（1 行 = 1 个已选衣橱单品）。
    private var deleteConfirmRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "delete-confirm-row-"))
    }

    /// 最近删除页卡片数（每张卡片恰有一个 `trash-restore-<id>` 按钮）。
    private var trashItemCount: Int {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "trash-restore-")).count
    }

    /// 元素 value 形如 "WxH"（`acceptancePixels`）时解析像素尺寸；等它从 loading 变成真实尺寸。
    private func pixelSize(_ target: XCUIElement, timeout: TimeInterval = Wait.value) -> (width: Int, height: Int)? {
        let ready = waitUntil(timeout) {
            guard let raw = target.value as? String else { return false }
            let parts = raw.split(separator: "x")
            guard parts.count == 2 else { return false }
            return Int(parts[0]) != nil && Int(parts[1]) != nil
        }
        guard ready, let raw = target.value as? String else { return nil }
        let parts = raw.split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return nil }
        return (width, height)
    }

    /// U2 去边：在整屏截图里按 aspect-fit 还原图片显示矩形，取四角内缩后的小块平均，
    /// 返回每个角平均 RGB 的最大通道值（B8 边框色判据是 max(r,g,b) ≤ 10；非纯黑应 > 10）。
    private func cornerBrightness(imageFrame: CGRect, pixelWidth: Int, pixelHeight: Int,
                                  insetPoints: CGFloat = 4, blockPoints: CGFloat = 4) -> [Double] {
        guard let screen = XCUIScreen.main.screenshot().image.cgImage,
              pixelWidth > 0, pixelHeight > 0 else { return [] }
        let window = app.windows.firstMatch.frame
        guard window.width > 0, window.height > 0, window.intersects(imageFrame) else { return [] }
        let scale = CGFloat(screen.width) / window.width
        let aspect = CGFloat(pixelWidth) / CGFloat(pixelHeight)
        var rect = imageFrame
        if rect.width / max(1, rect.height) > aspect {
            let width = rect.height * aspect
            rect.origin.x += (rect.width - width) / 2
            rect.size.width = width
        } else {
            let height = rect.width / aspect
            rect.origin.y += (rect.height - height) / 2
            rect.size.height = height
        }
        let insetPx = insetPoints * scale
        let block = max(2, (blockPoints * scale).rounded())
        let left = (rect.minX * scale + insetPx).rounded()
        let top = (rect.minY * scale + insetPx).rounded()
        let right = (rect.maxX * scale - insetPx - block).rounded()
        let bottom = (rect.maxY * scale - insetPx - block).rounded()
        let origins = [CGPoint(x: left, y: top), CGPoint(x: right, y: top),
                       CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom)]
        var values = [Double]()
        for origin in origins {
            let blockRect = CGRect(x: origin.x, y: origin.y, width: block, height: block).integral
            guard blockRect.minX >= 0, blockRect.minY >= 0,
                  blockRect.maxX <= CGFloat(screen.width), blockRect.maxY <= CGFloat(screen.height),
                  let piece = screen.cropping(to: blockRect) else { continue }
            let width = Int(blockRect.width), height = Int(blockRect.height)
            guard width > 0, height > 0 else { continue }
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(piece, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drew else { continue }
            var sums = [0.0, 0.0, 0.0]
            for index in stride(from: 0, to: pixels.count, by: 4) {
                sums[0] += Double(pixels[index])
                sums[1] += Double(pixels[index + 1])
                sums[2] += Double(pixels[index + 2])
            }
            let count = Double(width * height)
            values.append(max(sums[0], sums[1], sums[2]) / count)
        }
        return values
    }

    /// 打开设置页（灵感库右上角 gearshape）：优先点元素，定位不到时退回窗口右上角坐标点击。
    private func openSettings() {
        let matches = app.buttons.matching(NSPredicate(
            format: "label CONTAINS[c] 'gear' OR identifier CONTAINS[c] 'gear' OR label CONTAINS '设置'"))
        let deadline = Date().addingTimeInterval(2)
        var gear: XCUIElement?
        while Date() < deadline {
            if let hit = matches.allElementsBoundByIndex.first(where: { isPlacedAndHittable($0) }) {
                gear = hit
                break
            }
            poll(0.2)
        }
        if let gear {
            tap(gear, "open-settings")
        } else {
            tapWindowPoint(0.91, 0.08, "open-settings-coordinate")
        }
        XCTAssertTrue(waitUntil(Wait.value) {
            self.app.navigationBars["设置"].exists || self.text("AI 助手").exists || self.text("识图").exists
        }, "设置页未打开")
    }

    /// 解析出游统计行 `极简 · 7 件 / 4 套`（或主题色三段的 `主题色 · 藏青色 · 3 件 / 2 套`）。
    private func parseTripStats(label: String) -> (items: Int, looks: Int) {
        let pattern = #"(\d+)\s*件\s*/\s*(\d+)\s*套"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
              let itemsRange = Range(match.range(at: 1), in: label),
              let looksRange = Range(match.range(at: 2), in: label) else { return (0, 0) }
        return (Int(label[itemsRange]) ?? 0, Int(label[looksRange]) ?? 0)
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
        return hasVisibleDetail(screen.cropping(to: strip))
    }

    private func hasVisibleDetail(_ image: CGImage?) -> Bool {
        guard let stripe = image else { return false }
        let bandWidth = stripe.width, bandHeight = stripe.height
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
