import XCTest
import UIKit
@testable import OOTD

/// B9 单测：加号菜单文案（随页面变）、分类提示词口径、入库去向与失败态、拆多件往返与保存证据、
/// 连线形态/时限、本机多件平铺判定、素材三档写入失败清理。
///
/// 界面用例（U1/U2/U3 的可访问元素、提示条点击、关闭确认等）由 P7 写在 `AcceptanceTests`，
/// 这里只锁纯函数、纯状态机与可注入的 `Ingest`/`Catalog` 行为。
@MainActor
final class DestinationTests: XCTestCase {
    // MARK: - 菜单文案与去向标题（纯函数）

    func testMenuTitlesFollowPage() {
        let inspiration = AddPhotos.menuTitles(for: .look)
        XCTAssertEqual(inspiration.camera, "拍照")
        XCTAssertEqual(inspiration.library, "从相册选")

        let wardrobe = AddPhotos.menuTitles(for: .wardrobe)
        XCTAssertEqual(wardrobe.camera, "拍照")
        XCTAssertEqual(wardrobe.library, "从相册选")
    }

    func testAcceptanceMenuTitlesStayTestPhotos() {
        XCTAssertEqual(AddPhotos.acceptanceTitles(), ["测试图片 1", "测试图片 2", "测试图片 3"])
        XCTAssertEqual(AddPhotos.acceptanceTitles(count: 2), ["测试图片 1", "测试图片 2"])
        XCTAssertEqual(AddPhotos.acceptanceTitles(count: 0), [])
    }

    func testSheetDestinationTitles() {
        XCTAssertEqual(IngestDestination.look.title, "存进灵感库")
        XCTAssertEqual(IngestDestination.wardrobe.title, "存进衣橱")
    }

    // MARK: - 分类提示词

    func testClassifyPromptCoversLookItemMultiUnknown() {
        let prompt = VisionPrompt.classify
        XCTAssertTrue(prompt.contains("\"look\""))
        XCTAssertTrue(prompt.contains("\"item\""))
        XCTAssertTrue(prompt.contains("\"multi\""))
        XCTAssertTrue(prompt.contains("\"unknown\""))
        XCTAssertTrue(prompt.contains("有人物穿着的全身或半身成套穿搭为 look"), prompt)
        XCTAssertTrue(prompt.contains("没有人物的单件衣物平铺、挂拍或实拍为 item"), prompt)
        XCTAssertTrue(prompt.contains("没有人物的多件衣物平铺或合照为 multi"), prompt)
        XCTAssertTrue(prompt.contains("混合图或拿不准为 unknown"), prompt)
    }

    func testClassifyKindParsesMulti() {
        XCTAssertEqual(ClassifyKind(rawValue: "multi"), .multi)
        XCTAssertEqual(ClassifyKind(rawValue: "look"), .look)
        XCTAssertEqual(ClassifyKind(rawValue: "item"), .item)
        XCTAssertEqual(ClassifyKind(rawValue: "unknown"), .unknown)
    }

    // MARK: - 去向与失败态

    /// 灵感页：不调 classify、直接 recognizeLook；关掉拆多件后直接还原灵感表单（不是单品）。
    func testInspirationPageKeepsLookFormAndSplitOrigin() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let vision = DestinationVision(kind: .look)
        ingest.serviceOverride = vision
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())

        XCTAssertEqual(ingest.destination, .look)
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertFalse(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.slots.count, 2)
        var classifyCalls = await vision.classifyCalls
        XCTAssertEqual(classifyCalls, 0, "灵感页不再调用 classify")

        // 开启拆多件：来源记为 look，保存去向变衣橱。
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertEqual(ingest.splitOrigin, .look)
        XCTAssertTrue(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 2)

        // 再关掉：直接还原灵感表单，不能掉成单品、也不能重新识别。
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertNil(ingest.splitOrigin)
        XCTAssertFalse(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.slots.count, 2)
        let lookCalls = await vision.lookCalls
        XCTAssertEqual(lookCalls, 1, "关拆多件必须还原快照，不能再次 recognizeLook")
        classifyCalls = await vision.classifyCalls
        XCTAssertEqual(classifyCalls, 0)
    }

    /// 复审 ① 编辑往返：改过的季节/槽位在「开→关」后原样回来，再开也回到之前的裁切稿。
    func testSplitRoundTripKeepsEditsWithoutReRecognition() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let vision = DestinationVision(kind: .look)
        ingest.serviceOverride = vision
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())

        // 用户改季节与槽位（模型结果不该覆盖它们）。
        ingest.drafts[0].season = "winter"
        ingest.drafts[0].slots[0].style_type = "大衣"
        ingest.drafts[0].slots[0].color_name = "黑色"
        ingest.drafts[0].slots[0].color_hex = "#26262a"
        ingest.drafts[0].slots[0].slot_id = "edited-slot"

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        var multiCalls = await vision.multiCalls
        XCTAssertEqual(multiCalls, 1)

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertEqual(ingest.drafts[0].season, "winter", "季节必须保住")
        XCTAssertEqual(ingest.drafts[0].slots[0].style_type, "大衣", "槽位编辑必须保住")
        XCTAssertEqual(ingest.drafts[0].slots[0].slot_id, "edited-slot")
        let lookCalls = await vision.lookCalls
        XCTAssertEqual(lookCalls, 1, "还原不重新识别")

        // 再开：回到 multi 快照，不重新拆解。
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 2)
        multiCalls = await vision.multiCalls
        XCTAssertEqual(multiCalls, 1, "multi 快照直接还原，不重新 recognizeMulti")
    }

    /// 复审 ①「保存失败再关仍存灵感」：multi 保存失败后关掉拆多件，原灵感稿还在且能存进灵感库。
    func testSaveFailureThenSplitOffStillSavesInspiration() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")

        // 缺框必须先手动调整。再给两个在 300px 原图上仅宽 15px 的框，触发实际裁切失败。
        ingest.drafts[0].pieces[0].bbox = nil
        ingest.drafts[0].pieces[1].bbox = nil
        XCTAssertFalse(ingest.canSave)
        ingest.drafts[0].pieces[0].bbox = [0, 0, 0.05, 0.5]
        ingest.drafts[0].pieces[1].bbox = [0.5, 0, 0.05, 0.5]
        XCTAssertTrue(ingest.canSave)
        await ingest.save()
        XCTAssertFalse(ingest.notice.isEmpty, "保存失败要有提示")
        XCTAssertEqual(ingest.mode, "multi", "保存失败不能改变形态")
        XCTAssertFalse(ingest.drafts.isEmpty, "保存失败必须保留原稿")
        XCTAssertTrue(book.store.allLooks().isEmpty)
        XCTAssertTrue(book.store.wardrobeItems().isEmpty)

        // 关掉拆多件：还原灵感原稿，仍能按灵感保存。
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertFalse(ingest.savesToWardrobe)
        ingest.drafts[0].slots = ingest.drafts[0].slots.filter(\.valid)
        XCTAssertTrue(ingest.canSave)
        await ingest.save()
        XCTAssertEqual(book.store.allLooks().count, 1, "关掉拆分后仍存进灵感库")
        XCTAssertTrue(book.store.wardrobeItems().isEmpty)
    }

    /// 衣橱页单张直接识别单品，多件只有用户开启“一图多件”才执行。
    func testWardrobeSingleAndExplicitMulti() async throws {
        let itemBook = try makeBook()
        itemBook.ingest.serviceOverride = DestinationVision(kind: .item)
        itemBook.ingest.begin(destination: .wardrobe)
        await itemBook.ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(itemBook.ingest.mode, "quick")
        XCTAssertNil(itemBook.ingest.splitOrigin)
        XCTAssertFalse(itemBook.ingest.recognitionFailed)
        XCTAssertTrue(itemBook.ingest.savesToWardrobe)

        let multiBook = try makeBook()
        multiBook.ingest.serviceOverride = DestinationVision(kind: .multi)
        multiBook.ingest.begin(destination: .wardrobe)
        await multiBook.ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(multiBook.ingest.mode, "quick")
        let vision = DestinationVision(kind: .multi)
        multiBook.ingest.serviceOverride = vision
        let calls = await vision.classifyCalls
        XCTAssertEqual(calls, 0)
        await multiBook.ingest.toggleSplit()
        XCTAssertEqual(multiBook.ingest.mode, "multi")
        XCTAssertEqual(multiBook.ingest.drafts.first?.pieces.count, 2)
    }

    /// 衣橱页不再因分类 unknown 拦截，直接保留单品识别结果。
    func testWardrobeUnknownClassificationDoesNotBlockSingle() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .unknown)
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())

        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, "")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertFalse(ingest.drafts[0].recognitionFailed)


        ingest.drafts[0].item = try XCTUnwrap(manualItem())
        XCTAssertTrue(ingest.canSave)
        await ingest.save()
        XCTAssertEqual(book.store.wardrobeItems().count, 1)
        XCTAssertEqual(book.store.allLooks().count, 0)
        let saved = try XCTUnwrap(book.store.wardrobeItems().first)
        XCTAssertTrue(book.media.exists(saved.previewImagePath), "单品预览图必须真的落盘")
    }

    /// 灵感页 recognizeLook == nil：立即失败（不等超时）→ 放弃识别进灵感表单。
    func testInspirationFailureAbandonsIntoLookForm() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look, lookNil: true)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())

        XCTAssertTrue(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, "识别失败")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertTrue(ingest.drafts[0].recognitionFailed)
        XCTAssertFalse(ingest.drafts[0].enabled)
        XCTAssertTrue(ingest.drafts[0].slots.isEmpty)
        ingest.abandonRecognition()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertEqual(ingest.drafts.first?.slots.count, 1)
        XCTAssertFalse(ingest.savesToWardrobe)
    }

    /// S1B/S1A：灵感页首次 recognizeLook 为 nil 立即失败，重试成功后回到灵感表单。
    func testLookFirstNilFailsImmediatelyThenRetrySucceeds() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let vision = DestinationVision(kind: .look, failFirstLook: true)
        ingest.serviceOverride = vision
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())

        XCTAssertTrue(ingest.recognitionFailed, "首次 nil 必须立即弹失败态（不睡超时）")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertTrue(ingest.drafts[0].recognitionFailed)
        XCTAssertFalse(ingest.drafts[0].enabled)
        XCTAssertTrue(ingest.drafts[0].slots.isEmpty)

        await ingest.retryRecognition()
        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, "")
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertEqual(ingest.drafts.first?.slots.count, 2)
        let lookCalls = await vision.lookCalls
        XCTAssertEqual(lookCalls, 2)
    }

    /// 识图未开启（service == nil）：不算识别失败、不弹窗，直接进手动表单。
    func testMissingVisionGoesStraightToManualForm() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())

        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, Ingest.manualHint)
        XCTAssertEqual(ingest.mode, "quick")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertFalse(ingest.drafts[0].item.valid)
    }

    /// V2.3 返工 M8：灵感页不再运行本机多件平铺提示判断（识图关着走手动表单也不跑）。
    func testLookPageNoLongerRunsLocalSplitHintWithoutVision() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let detector = StubMultiFlatDetector(result: true)
        ingest.multiFlatDetector = detector
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.waitForSplitHint()

        XCTAssertFalse(ingest.recognitionFailed, "识图关着不算失败")
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertFalse(ingest.splitHint, "灵感页不再运行本机多件平铺提示")
        XCTAssertEqual(detector.calls, 0, "灵感页不应调用本机多件平铺检测器")
        XCTAssertFalse(ingest.savesToWardrobe, "提示条不自动改去向")

        // 忽略提示：只是收掉提示条，去向与形态不变。
        ingest.dismissSplitHint()
        XCTAssertFalse(ingest.splitHint)
        XCTAssertEqual(ingest.destination, .look)
        XCTAssertEqual(ingest.mode, "look")
    }

    /// V2.3 返工 M8：灵感页失败后「放弃识别」进手动表单也不再跑本机多件平铺提示判断。
    func testLookPageNoLongerRunsLocalSplitHintAfterAbandon() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look, lookNil: true)
        let detector = StubMultiFlatDetector(result: true)
        ingest.multiFlatDetector = detector
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertTrue(ingest.recognitionFailed)

        ingest.abandonRecognition()
        await ingest.waitForSplitHint()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertFalse(ingest.splitHint, "灵感页放弃识别进手动表单也不再运行本机提示")
        XCTAssertEqual(detector.calls, 0, "灵感页不应调用本机多件平铺检测器")
        XCTAssertEqual(ingest.destination, .look)
    }

    // MARK: - 保存证据（两库增量、文件、3 件、整单取消）

    /// 灵感库与衣橱各自的真实增量与文件：先存一套灵感，再存一件单品，互不串库。
    func testSavingWritesRealRowsAndFilesInBothLibraries() async throws {
        let book = try makeBook()
        let ingest = book.ingest

        ingest.serviceOverride = DestinationVision(kind: .look)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.save()
        XCTAssertEqual(book.store.allLooks().count, 1)
        XCTAssertEqual(book.store.wardrobeItems().count, 0)
        let look = try XCTUnwrap(book.store.allLooks().first)
        XCTAssertTrue(book.media.exists(look.coverImagePath))
        XCTAssertTrue(book.media.exists(look.previewImagePath))
        XCTAssertTrue(book.media.exists(look.thumbImagePath))

        ingest.serviceOverride = DestinationVision(kind: .item)
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.save()
        XCTAssertEqual(book.store.wardrobeItems().count, 1)
        XCTAssertEqual(book.store.allLooks().count, 1, "存单品不能动灵感库")
        let item = try XCTUnwrap(book.store.wardrobeItems().first)
        XCTAssertTrue(book.media.exists(item.originalImagePath))
        XCTAssertTrue(book.media.exists(item.thumbImagePath))
    }

    /// 衣橱页 multi（3 件）保存后真的落 3 件单品，且每件都有图。
    func testWardrobeMultiSavesThreePiecesIntoWardrobe() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .multi, multiPieces: 3)
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.mode, "quick")
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 3)
        XCTAssertTrue(ingest.canSave)

        await ingest.save()
        XCTAssertEqual(book.store.wardrobeItems().count, 3, "3 件拆解必须存 3 件")
        let ids = Set(book.store.wardrobeItems().map(\.id))
        XCTAssertEqual(ids.count, 3, "3 件必须是不同 id")
        for item in book.store.wardrobeItems() {
            XCTAssertTrue(book.media.exists(item.previewImagePath), "\(item.id) 预览图缺失")
        }
    }

    /// 重开「一图多件」走缓存时，图片和形态一次提交。先切形态后到图，中途会闪出单件表单。
    func testReopeningSplitCommitsImageWithMode() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .multi)
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "quick")

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertNotNil(ingest.image, "切回一图多件时图片应已就绪")
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 2)
    }

    /// 整单取消（重置）：草稿/快照/临时文件全部清掉，库里一条不留。
    func testWholeSheetCancelCleansDraftsAndTemporaryFiles() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertFalse(temporaryFiles(book).isEmpty, "入库会先落临时图")
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")

        ingest.reset()
        XCTAssertTrue(ingest.drafts.isEmpty)
        XCTAssertTrue(ingest.prepared.isEmpty)
        XCTAssertNil(ingest.splitOrigin)
        XCTAssertFalse(ingest.splitHint)
        XCTAssertEqual(ingest.mode, "")
        XCTAssertTrue(temporaryFiles(book).isEmpty, "整单取消必须清掉临时文件")
        XCTAssertTrue(book.store.allLooks().isEmpty)
        XCTAssertTrue(book.store.wardrobeItems().isEmpty)
    }

    /// D06 单测面：识别中 `preparing` 为真（可确认关闭），结束后为假。
    func testRecognitionKeepsSheetBusyWhileRunning() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look, lookDelayMs: 500)
        ingest.begin(destination: .look)
        let task = Task { await ingest.prepare([], camera: self.fakeCameraImage()) }

        let deadline = Date().addingTimeInterval(3)
        while !ingest.preparing && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(ingest.preparing, "识别期间必须处于 preparing（可确认关闭）")
        XCTAssertTrue(IngestFlowRules.canClose(preparing: ingest.preparing, saving: false))
        XCTAssertFalse(IngestFlowRules.canClose(preparing: false, saving: true))
        XCTAssertFalse(IngestFlowRules.canClose(preparing: true, saving: true))
        await task.value
        XCTAssertFalse(ingest.preparing)
        XCTAssertEqual(ingest.mode, "look")
    }

    #if DEBUG && targetEnvironment(simulator)
    func testLookPartialSaveThenManualRetryPreservesWholeDraft() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        book.showingIngest = true
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look, failFirstLook: true)
        let image = fakeCameraImage()
        await ingest.prepare([], camera: image, fixtureImages: [try XCTUnwrap(image.pngData()), Data()])
        XCTAssertEqual(ingest.queue.rows.count, 3)
        XCTAssertEqual(ingest.leftTitle, "还有 1 张识别失败，1 张载入失败")
        XCTAssertEqual(ingest.savableLooks.count, 1)
        XCTAssertEqual(ingest.duplicateCandidates().candidates.map(\.key), [ingest.drafts[1].id])
        ingest.manual(0)
        var draft = try XCTUnwrap(ingest.drafts.first)
        draft.season = "winter"
        draft.slots[0].style_type = "衬衫"
        ingest.update(draft)
        XCTAssertEqual(ingest.leftTitle, "还有 1 张载入失败，1 张没填完")
        XCTAssertEqual(ingest.duplicateCandidates().candidates.map(\.key), [ingest.drafts[1].id])
        await ingest.save()
        XCTAssertTrue(book.showingIngest)
        XCTAssertEqual(book.store.allLooks().count, 1)
        XCTAssertEqual(ingest.queue.rows.map(\.id), [0, 2])
        await ingest.save()
        XCTAssertEqual(book.store.allLooks().count, 1)
        ingest.retry(0)
        XCTAssertFalse(ingest.expanded.contains(0))
        let deadline = Date().addingTimeInterval(4)
        while ingest.preparing && Date() < deadline { await Task.yield() }
        XCTAssertEqual(ingest.queue[0], .ready)
        XCTAssertEqual(ingest.drafts[0].slots, draft.slots)
        XCTAssertEqual(ingest.drafts[0].season, "winter")
        XCTAssertEqual(ingest.drafts[0].missing, "请补全颜色、分层")
        XCTAssertNil(ingest.missingFields)
        draft = ingest.drafts[0]
        draft.slots[0].layer = "inner"
        draft.slots[0].color_name = "白色"
        draft.slots[0].color_hex = "#fbfaf7"
        ingest.update(draft)
        await ingest.save()
        XCTAssertEqual(book.store.allLooks().count, 2)
        XCTAssertEqual(ingest.queue.rows.map(\.id), [2])
        XCTAssertFalse(ingest.canSave)
        ingest.reset()
        XCTAssertTrue(temporaryFiles(book).isEmpty)
    }
    #endif

    private func fillFirstOfTwoSlots(_ ingest: Ingest) throws -> Ingest.Draft {
        ingest.manual(0)
        var draft = try XCTUnwrap(ingest.drafts.first)
        var empty = try XCTUnwrap(draft.slots.first)
        empty.localKey = "second-empty"
        draft.slots.append(empty)
        draft.slots[0].style_type = "衬衫"
        draft.slots[0].color_name = "白色"
        draft.slots[0].layer = "inner"
        ingest.update(draft)
        XCTAssertTrue(ingest.drafts[0].recognitionFailed)
        XCTAssertFalse(ingest.drafts[0].enabled)
        XCTAssertEqual(ingest.drafts[0].slots.count, 2)
        return draft
    }

    func testRemovingEmptySlotCompletesFailedLook() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look, lookNil: true)
        await ingest.prepare([], camera: fakeCameraImage())
        let draft = try fillFirstOfTwoSlots(ingest)
        XCTAssertFalse(ingest.canSave)
        ingest.removeSlot(draft.slots[1].selfKey, from: draft.id)
        XCTAssertEqual(ingest.queue[0], .ready)
        XCTAssertEqual(ingest.drafts[0].slots, [draft.slots[0]])
        XCTAssertFalse(ingest.drafts[0].recognitionFailed)
        XCTAssertTrue(ingest.drafts[0].enabled)
        XCTAssertTrue(ingest.canSave)
        XCTAssertEqual(ingest.failures, 0)
        XCTAssertEqual(ingest.leftTitle, "")
        ingest.removeSlot(draft.slots[0].selfKey, from: draft.id)
        XCTAssertFalse(ingest.drafts[0].enabled)
        XCTAssertFalse(ingest.canSave)
    }

    #if DEBUG && targetEnvironment(simulator)
    func testRemovingEmptySlotCompletesOnlyTargetLookInBatch() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look, failFirstLook: true)
        let image = fakeCameraImage()
        await ingest.prepare([], camera: image, fixtureImages: [try XCTUnwrap(image.pngData()), Data()])
        let other = try XCTUnwrap(ingest.drafts.last)
        let draft = try fillFirstOfTwoSlots(ingest)
        XCTAssertEqual(ingest.savableLooks.map(\.id), [other.id])
        XCTAssertEqual(ingest.leftTitle, "还有 1 张载入失败，1 张没填完")
        ingest.removeSlot(draft.slots[1].selfKey, from: draft.id)
        XCTAssertEqual(ingest.queue[0], .ready)
        XCTAssertFalse(ingest.drafts[0].recognitionFailed)
        XCTAssertTrue(ingest.drafts[0].enabled)
        XCTAssertEqual(ingest.drafts[0].slots, [draft.slots[0]])
        XCTAssertEqual(ingest.queue[1], .ready)
        XCTAssertEqual(ingest.drafts[1].slots, other.slots)
        XCTAssertEqual(ingest.drafts[1].season, other.season)
        XCTAssertEqual(ingest.queue[2], .loadFailed)
        XCTAssertEqual(ingest.savableLooks.map(\.id), [draft.id, other.id])
        XCTAssertTrue(ingest.canSave)
        XCTAssertEqual(ingest.failures, 1)
        XCTAssertEqual(ingest.leftTitle, "还有 1 张载入失败")
    }
    #endif

    func testLookOmissionHintFollowsAdoptedSlots() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look, failFirstLook: true, lookSourceCount: 3)
        await ingest.prepare([], camera: fakeCameraImage())
        let manual = try fillFirstOfTwoSlots(ingest)
        await ingest.retryRecognition()
        XCTAssertEqual(ingest.queue[0], .ready)
        XCTAssertEqual(ingest.drafts[0].slots, manual.slots)
        XCTAssertFalse(ingest.drafts[0].possibleOmissions)
        XCTAssertEqual(ingest.missingFields, "请补全款式、颜色、分层")

        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.drafts[0].slots.count, 2)
        XCTAssertTrue(ingest.drafts[0].possibleOmissions)
        XCTAssertEqual(ingest.missingFields, "可能有漏件")
    }

    func testFailedLookRetryKeepsAllSlotsAndManualCompletion() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look, lookNil: true)
        await ingest.prepare([], camera: fakeCameraImage())
        ingest.manual(0)
        var draft = try XCTUnwrap(ingest.drafts.first)
        draft.slots[0].color_name = "白色"
        ingest.update(draft)
        XCTAssertEqual(ingest.missingFields, "请补全款式、分层")
        await ingest.retryRecognition()
        XCTAssertEqual(ingest.drafts[0].slots, draft.slots)
        XCTAssertEqual(ingest.leftTitle, "还有 1 张没填完")
        ingest.manual(0)
        draft.slots[0].style_type = "衬衫"
        draft.slots[0].layer = "inner"
        ingest.update(draft)
        XCTAssertEqual(ingest.queue[0], .ready)
        XCTAssertTrue(ingest.canSave)
        XCTAssertEqual(ingest.leftTitle, "")
    }

    #if DEBUG && targetEnvironment(simulator)
    func testSkippingAllReadyLooksKeepsLoadFailureAvailableForRetry() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        book.showingIngest = true
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look)
        await ingest.prepare([], camera: fakeCameraImage(), fixtureImages: [Data()])
        let ready = try XCTUnwrap(ingest.savableLooks.first)
        XCTAssertEqual(ingest.leftTitle, "还有 1 张载入失败")
        await ingest.save(excluding: [ready.id])
        XCTAssertTrue(ingest.drafts.isEmpty)
        XCTAssertTrue(ingest.hasUploadContent)
        XCTAssertTrue(book.showingIngest)
        XCTAssertEqual(book.toast, "没有存入")
        XCTAssertEqual(ingest.queue.rows.map(\.id), [1])
        XCTAssertEqual(ingest.queue[1], .loadFailed)
        XCTAssertTrue(book.store.allLooks().isEmpty)
        XCTAssertTrue(temporaryFiles(book).isEmpty)
        ingest.retry(1)
        XCTAssertTrue(ingest.preparing)
        ingest.reset()
        XCTAssertFalse(ingest.hasUploadContent)
    }

    func testLookDuplicateSkipAndFailedWriteKeepDraftsForRetry() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let image = fakeCameraImage()
        ingest.serviceOverride = DestinationVision(kind: .look)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: image)
        await ingest.save()
        XCTAssertEqual(book.store.allLooks().count, 1)
        ingest.begin(destination: .look)
        let bytes = try XCTUnwrap(image.pngData())
        await ingest.prepare([], camera: image, fixtureImages: [bytes, bytes])
        XCTAssertEqual(ingest.drafts.count, 3)
        let input = ingest.duplicateCandidates()
        XCTAssertEqual(input.candidates.map(\.key), ingest.drafts.map(\.id))
        XCTAssertTrue(input.crops.isEmpty)
        XCTAssertTrue(input.candidates.allSatisfy { $0.similarReferences.isEmpty })
        let scan = await SamePhotoCheck.scan(input.candidates, crops: input.crops, against: input.existing)
        XCTAssertFalse(scan.failed)
        XCTAssertFalse(scan.timedOut)
        let first = ingest.drafts[0].id
        XCTAssertEqual(try XCTUnwrap(scan.matches[first]?.first?.reference), try XCTUnwrap(input.existing.first))
        let skipped: Set<String> = [first]
        XCTAssertEqual(ingest.lookIDsToSave(excluding: skipped).count, 2)
        XCTAssertEqual(ingest.lookIDsToSave(excluding: skipped), Set(ingest.drafts.dropFirst().map(\.id)))
        let preview = ingest.drafts[2].prepared.previewURL
        let original = try Data(contentsOf: preview)
        try FileManager.default.removeItem(at: preview)
        await ingest.save(excluding: skipped)
        XCTAssertEqual(ingest.notice, "保存失败，未写入任何内容")
        XCTAssertEqual(book.store.allLooks().count, 1)
        XCTAssertEqual(ingest.drafts.count, 3)
        try original.write(to: preview)
        await ingest.save(excluding: skipped)
        XCTAssertEqual(book.store.allLooks().count, 3)
        XCTAssertTrue(ingest.queue.rows.isEmpty)
        XCTAssertTrue(temporaryFiles(book).isEmpty)
    }
    #endif

    func testDiscardDuringLookRecognitionRejectsLateResult() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = DestinationVision(kind: .look, lookDelayMs: 500)
        let task = Task { await ingest.prepare([], camera: self.fakeCameraImage()) }
        let deadline = Date().addingTimeInterval(4)
        while ingest.queue[0] != .recognizing && Date() < deadline { await Task.yield() }
        XCTAssertEqual(ingest.queue[0], .recognizing)
        ingest.reset()
        await task.value
        XCTAssertTrue(ingest.queue.rows.isEmpty)
        XCTAssertTrue(ingest.drafts.isEmpty)
        XCTAssertTrue(temporaryFiles(book).isEmpty)
    }

    // MARK: - 连线形态与时限（复审 ③）

    func testAddPhotosLineStateReportsLineOnlyWhenDrawn() {
        let drawn = AddPhotosLineState(destination: 1, hasAnchors: true, reduceMotion: false)
        XCTAssertTrue(drawn.drawsLine)
        XCTAssertEqual(drawn.accessibilityValue, "line")
        XCTAssertEqual(drawn.label, "将存入衣橱")

        let missingAnchors = AddPhotosLineState(destination: 0, hasAnchors: false, reduceMotion: false)
        XCTAssertFalse(missingAnchors.drawsLine)
        XCTAssertEqual(missingAnchors.accessibilityValue, "highlight")
        XCTAssertEqual(missingAnchors.label, "将存入灵感库")

        let reduceMotion = AddPhotosLineState(destination: 1, hasAnchors: true, reduceMotion: true)
        XCTAssertFalse(reduceMotion.drawsLine)
        XCTAssertEqual(reduceMotion.accessibilityValue, "highlight")
    }

    /// 点加号后状态立刻置位（0.3s 内可观测），默认停留 ≤ 2.5s；到点自动清零。
    func testFlashAddingDestinationFollowsPageAndExpires() async throws {
        let book = try makeBook()
        XCTAssertEqual(book.addingLineDuration, 2, "默认停留约 2 秒（验收 2.5s 内消失）")
        book.tab = 1
        book.flashAddingDestination()
        XCTAssertEqual(book.addingDestination, 1, "衣橱页必须指向衣橱")

        book.addingLineDuration = 0.05
        book.flashAddingDestination()
        XCTAssertEqual(book.addingDestination, 1)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(book.addingDestination, "停留结束后自动清零")

        book.tab = 0
        book.flashAddingDestination()
        XCTAssertEqual(book.addingDestination, 0, "灵感页必须指向灵感库")
        book.clearAddingDestination()
        XCTAssertNil(book.addingDestination, "打开入库/离开底栏立即收线")
    }

    // MARK: - 本机多件平铺判定（复审 ②）

    func testForegroundBoxesRespectMaskStrideAndSparseLabels() {
        let bytes: [UInt8] = [0, 7, 7, 0, 99, 99,
                              1, 0, 7, 0, 99, 99]
        bytes.withUnsafeBufferPointer { labels in
            let boxes = ForegroundGeometry.boxes(labels: labels, width: 4, height: 2, bytesPerRow: 6)
            XCTAssertEqual(boxes, [CGRect(x: 0, y: 0.5, width: 0.25, height: 0.5),
                                   CGRect(x: 0.25, y: 0, width: 0.5, height: 1)])
            XCTAssertTrue(ForegroundGeometry.boxes(labels: labels, width: 4, height: 3, bytesPerRow: 6).isEmpty)
            XCTAssertTrue(ForegroundGeometry.boxes(labels: labels, width: 4, height: 2, bytesPerRow: 3).isEmpty)
        }
    }

    func testOnlyNearbySimilarFootwearIsPairedOnce() {
        let left = CGRect(x: 0, y: 0.2, width: 0.1, height: 0.3)
        let right = left.offsetBy(dx: 0.12, dy: 0)
        let far = left.offsetBy(dx: 0.7, dy: 0)
        let small = CGRect(x: 0.1, y: 0.2, width: 0.04, height: 0.08)
        let boxes = [left, right, far, small]
        XCTAssertEqual(ForegroundGeometry.pairingShoes(boxes, footwear: [0, 2, 3]), boxes)
        XCTAssertEqual(ForegroundGeometry.pairingShoes(boxes, footwear: [0, 1, 2, 3]),
                       [left.union(right), far, small])
    }

    func testMultiFlatGeometryCountsIndependentClusters() {
        let left = CGRect(x: 0.02, y: 0.1, width: 0.2, height: 0.2)
        let right = CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.2)
        // 远离：两个独立簇 → 多件平铺。
        XCTAssertEqual(MultiFlatGeometry.independentClusterCount([left, right]), 2)
        XCTAssertTrue(MultiFlatGeometry.isMultiFlat([left, right]))

        // 重叠：并成一簇 → 不是多件平铺（不能靠「一个簇里两个框」判 true）。
        let overlapping = CGRect(x: 0.1, y: 0.15, width: 0.2, height: 0.2)
        XCTAssertEqual(MultiFlatGeometry.independentClusterCount([left, overlapping]), 1)
        XCTAssertFalse(MultiFlatGeometry.isMultiFlat([left, overlapping]))

        // 链式相邻（间隙 < 2%）：仍算同一簇。
        let touching = CGRect(x: left.maxX + 0.005, y: 0.1, width: 0.2, height: 0.2)
        XCTAssertEqual(MultiFlatGeometry.independentClusterCount([left, touching]), 1)

        // 三框：两框重叠成一簇 + 一框独立 → 2 簇。
        XCTAssertEqual(MultiFlatGeometry.independentClusterCount([left, overlapping, right]), 2)

        XCTAssertEqual(MultiFlatGeometry.independentClusterCount([]), 0)
        XCTAssertEqual(MultiFlatGeometry.independentClusterCount([left]), 1)
        XCTAssertFalse(MultiFlatGeometry.isMultiFlat([]))
    }

    // MARK: - 素材三档写入（复审 ④）

    /// 第二档写失败必须抛错，并清掉第一档已写的临时文件（不能留下半截素材/断链）。
    func testMediaStagingCleansUpWhenSecondTierFails() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fitd-stage-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var written = [URL]()
        var calls = 0

        XCTAssertThrowsError(try MediaStaging.stage(id: "seed",
                                                    data: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                                                    write: { data, suffix in
            calls += 1
            if calls == 2 { throw AppFailure.storage }
            let url = dir.appendingPathComponent("seed-" + suffix + ".jpg")
            try data.write(to: url)
            written.append(url)
            return url
        }, cleanup: { urls in
            urls.forEach { try? FileManager.default.removeItem(at: $0) }
        }, finalize: { prepared in
            MediaPaths(original: prepared.originalURL.path,
                       preview: prepared.previewURL.path,
                       thumb: prepared.thumbURL.path)
        }))

        XCTAssertEqual(calls, 2, "第二档失败应立即抛错")
        XCTAssertEqual(written.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: written[0].path),
                       "第一档临时文件必须被清理")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 0)
    }

    // MARK: - 保存事务：整批回滚 / 重试 / 无误删（复审 ①）

    /// 落盘中途失败（第二件 stage 抛错）→ 整批回滚 → 重试：无重复、无孤图、草稿原稿还在。
    func testCaptureServiceStageFailureRollsBackThenRetry() throws {
        let book = try makeBook()
        let capture = CaptureService(store: book.store, media: book.media)
        let photo = try preparedPhoto(book)
        let pieces = threePieces()

        XCTAssertThrowsError(try capture.savePieces(pieces, from: photo,
                                                    fault: CaptureService.FaultInjection(step: .stage, index: 1))) { error in
            XCTAssertEqual(error as? AppFailure, AppFailure.storage, "落盘失败是存储错误，不是 crop_failed")
        }
        XCTAssertTrue(book.store.wardrobeItems().isEmpty, "整批回滚：一件都不留")
        XCTAssertEqual(fileCounts(book), ["originals": 0, "previews": 0, "thumbs": 0], "无孤图")
        XCTAssertTrue(book.media.exists(book.media.relativePath(for: photo.originalURL)),
                      "表单原稿必须还在（失败可重试）")

        let retry = try capture.savePieces(pieces, from: photo)
        XCTAssertEqual(retry.ids.count, 3, "重试存 3 件")
        XCTAssertEqual(Set(retry.ids).count, 3, "3 件 id 不重复")
        XCTAssertEqual(book.store.wardrobeItems().count, 3, "回读库里正好 3 件（无重复）")
        XCTAssertEqual(fileCounts(book), ["originals": 3, "previews": 3, "thumbs": 3], "3 件各三档文件、无孤图")
    }

    /// 插库失败（第二件 insert 抛错）→ 整批回滚 → 重试：库里不会出现「半批 + 重试重复」。
    func testCaptureServiceInsertFailureRollsBackThenRetry() throws {
        let book = try makeBook()
        let capture = CaptureService(store: book.store, media: book.media)
        let photo = try preparedPhoto(book)
        let pieces = threePieces()

        XCTAssertThrowsError(try capture.savePieces(pieces, from: photo,
                                                    fault: CaptureService.FaultInjection(step: .insert, index: 1))) { error in
            XCTAssertEqual(error as? AppFailure, AppFailure.storage)
        }
        XCTAssertTrue(book.store.wardrobeItems().isEmpty, "插库失败不允许留下第一件")
        XCTAssertEqual(fileCounts(book), ["originals": 0, "previews": 0, "thumbs": 0])

        _ = try capture.savePieces(pieces, from: photo)
        XCTAssertEqual(book.store.wardrobeItems().count, 3, "重试后正好 3 件")
        XCTAssertEqual(fileCounts(book), ["originals": 3, "previews": 3, "thumbs": 3])
    }

    func testIncompleteFieldsCannotBeSavedThroughCaptureService() throws {
        let book = try makeBook()
        let capture = CaptureService(store: book.store, media: book.media)
        let photo = try preparedPhoto(book)
        var partial = try XCTUnwrap(manualItem())
        partial.color_name = ""
        partial.color_hex = nil
        XCTAssertThrowsError(try capture.saveItem(partial, from: photo))
        let valid = Garment(layer: "outer", style_type: "风衣", color_name: "卡其色")
        let empty = Garment(layer: "", style_type: "", color_name: "黑色")
        XCTAssertThrowsError(try capture.saveLook(slots: [valid, empty], season: "winter", from: photo))
        XCTAssertTrue(book.store.wardrobeItems().isEmpty)
        XCTAssertTrue(book.store.allLooks().isEmpty)
    }

    /// 单件与灵感路径同样补偿：插库失败 → 无行、无图、原稿可重试。
    func testCaptureServiceItemAndLookRollback() throws {
        let book = try makeBook()
        let capture = CaptureService(store: book.store, media: book.media)
        let item = try XCTUnwrap(manualItem())
        let itemPhoto = try preparedPhoto(book)

        XCTAssertThrowsError(try capture.saveItem(item, from: itemPhoto,
                                                  fault: CaptureService.FaultInjection(step: .insert, index: 0))) { error in
            XCTAssertEqual(error as? AppFailure, AppFailure.storage)
        }
        XCTAssertTrue(book.store.wardrobeItems().isEmpty)
        XCTAssertEqual(fileCounts(book), ["originals": 0, "previews": 0, "thumbs": 0])
        XCTAssertTrue(book.media.exists(book.media.relativePath(for: itemPhoto.originalURL)),
                      "单品原稿必须还在")
        _ = try capture.saveItem(item, from: itemPhoto)
        XCTAssertEqual(book.store.wardrobeItems().count, 1, "单品重试成功")
        XCTAssertEqual(fileCounts(book), ["originals": 1, "previews": 1, "thumbs": 1])

        var slot = Garment.blank
        slot.localKey = "slot-look"
        slot.layer = "outer"
        slot.style_type = "大衣"
        slot.fit = "宽松"
        slot.color_name = "黑色"
        slot.color_hex = "#26262a"
        let lookPhoto = try preparedPhoto(book)
        XCTAssertThrowsError(try capture.saveLook(slots: [slot], season: "spring_autumn",
                                                 from: lookPhoto,
                                                 fault: CaptureService.FaultInjection(step: .insert, index: 0))) { error in
            XCTAssertEqual(error as? AppFailure, AppFailure.storage)
        }
        XCTAssertTrue(book.store.allLooks().isEmpty, "灵感插库失败不留行")
        XCTAssertEqual(fileCounts(book), ["originals": 1, "previews": 1, "thumbs": 1], "只保留已成功的单品")
        XCTAssertTrue(book.media.exists(book.media.relativePath(for: lookPhoto.originalURL)),
                      "灵感原稿必须还在")
        _ = try capture.saveLook(slots: [slot], season: "spring_autumn", from: lookPhoto)
        XCTAssertEqual(book.store.allLooks().count, 1)
        XCTAssertEqual(fileCounts(book), ["originals": 2, "previews": 2, "thumbs": 2])
    }

    /// 整单回滚只删本批：用户原有单品与图片一个都不能动（无误删）。
    func testRollbackKeepsPreExistingRowsAndFiles() throws {
        let book = try makeBook()
        let capture = CaptureService(store: book.store, media: book.media)
        let item = try XCTUnwrap(manualItem())
        _ = try capture.saveItem(item, from: try preparedPhoto(book))
        let before = fileCounts(book)
        XCTAssertEqual(before, ["originals": 1, "previews": 1, "thumbs": 1])

        let photo = try preparedPhoto(book)
        let first = try capture.saveItem(item, from: photo)
        let second = try capture.saveItem(item, from: photo)
        let residuals = capture.rollback([
            CaptureService.CapturedRow(kind: .item, ids: [first]),
            CaptureService.CapturedRow(kind: .item, ids: [second]),
        ])
        XCTAssertTrue(residuals.isEmpty, "回滚应全部清干净：\(residuals)")
        XCTAssertEqual(book.store.wardrobeItems().count, 1, "用户原有单品还在（无误删）")
        XCTAssertEqual(fileCounts(book), before, "用户原有图片还在（无误删）")
    }

    /// Ingest 整单原子：两行保存时第二行失败，第一行也要回滚；草稿保留可重试。
    func testIngestSaveIsAtomicAcrossDraftsAndKeepsDraft() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .item)
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())
        ingest.drafts[0].item = try XCTUnwrap(manualItem())

        let missing = URL(fileURLWithPath: "/nonexistent/fitd-\(UUID().uuidString).jpg")
        var broken = Ingest.Draft(id: "broken",
                                  prepared: PreparedPhoto(id: "broken",
                                                          originalURL: missing,
                                                          previewURL: missing,
                                                          thumbURL: missing),
                                  season: "spring_autumn")
        broken.item = try XCTUnwrap(manualItem())
        ingest.drafts.append(broken)

        await ingest.save()
        XCTAssertEqual(book.store.wardrobeItems().count, 0, "整单原子：第一件已落也要回滚")
        XCTAssertEqual(fileCounts(book), ["originals": 0, "previews": 0, "thumbs": 0], "无半批文件")
        XCTAssertFalse(ingest.drafts.isEmpty, "保存失败必须保留草稿")
        XCTAssertTrue(ingest.notice.contains("未写入"), "失败文案要说清没写入：\(ingest.notice)")

        ingest.drafts = [ingest.drafts[0]]
        await ingest.save()
        XCTAssertEqual(book.store.wardrobeItems().count, 1, "回滚保稿后重试能成功")
        XCTAssertEqual(fileCounts(book), ["originals": 1, "previews": 1, "thumbs": 1])
    }

    // MARK: - 拆分失败重试 / 无服务阻断（复审 ②③）

    func testRetrySplitReplacesFallbackAndClearsBothNotices() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let vision = DestinationVision(kind: .item, multiNilFirst: true)
        ingest.serviceOverride = vision
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.notice, "识别失败，请手动调整裁切框")
        XCTAssertEqual(ingest.missingFields, "请补填款式、功能层、颜色")
        XCTAssertFalse(ingest.canSave)

        await ingest.retrySplitRecognition()
        let calls = await vision.multiCalls
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(ingest.splitRecognitionFailed)
        XCTAssertTrue(ingest.notice.isEmpty)
        XCTAssertNil(ingest.missingFields)
        XCTAssertEqual(ingest.drafts.first?.pieces.map(\.title), ["藏青色夹克", "牛仔蓝牛仔裤"])
        XCTAssertTrue(ingest.canSave)
    }

    /// 拆多件识别失败 → 关掉再打开必须重新识别（不能还原失败缓存/脏快照）。
    func testSplitRecognitionFailureInvalidatesCacheSoReopenRetries() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let vision = DestinationVision(kind: .look, multiNilFirst: true)
        ingest.serviceOverride = vision
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.mode, "look")

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertTrue(ingest.splitRecognitionFailed, "首次拆多件识别失败")
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 1, "失败给一块占位裁切框")
        var multiCalls = await vision.multiCalls
        XCTAssertEqual(multiCalls, 1)

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look", "关掉回灵感表单")
        XCTAssertFalse(ingest.splitRecognitionFailed)

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertFalse(ingest.splitRecognitionFailed, "第二次必须重新识别并成功")
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 2)
        multiCalls = await vision.multiCalls
        XCTAssertEqual(multiCalls, 2, "失败缓存作废后确实重试了识别")
    }

    /// 识图未开启时点拆多件：明确提示、不改形态/来源/草稿（复审 ③）。
    func testNoServiceSplitIsBlockedWithNotice() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.mode, "look")
        let slotCount = ingest.drafts.first?.slots.count

        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look", "无服务不允许进拆多件")
        XCTAssertEqual(ingest.notice, Ingest.manualHint)
        XCTAssertNil(ingest.splitOrigin)
        XCTAssertFalse(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.slots.count, slotCount, "原稿不变")
    }

    /// 空白手填 → 放弃识别 → 拆多件往返 → 保存：季节与槽位原样落库、去向只进灵感库（复审 ②）。
    func testManualBlankDraftRoundTripKeepsSeasonAndSlots() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look, lookNil: true)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertTrue(ingest.recognitionFailed)
        ingest.abandonRecognition()
        XCTAssertEqual(ingest.mode, "look")

        // 手填一个槽位 + 改季节。
        var slot = Garment.blank
        slot.localKey = "manual-slot"
        slot.layers = nil
        slot.layer = "inner"
        slot.style_type = "衬衫"
        slot.fit = "修身"
        slot.color_name = "白色"
        slot.color_hex = "#fbfaf7"
        ingest.drafts[0].slots = [slot]
        ingest.drafts[0].season = "winter"
        XCTAssertTrue(ingest.canSave)

        // 拆多件开关往返：手填的槽位/季节必须原样回来（不重新识别覆盖）。
        ingest.serviceOverride = DestinationVision(kind: .look)
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertEqual(ingest.drafts[0].season, "winter")
        XCTAssertEqual(ingest.drafts[0].slots.first?.style_type, "衬衫")
        XCTAssertEqual(ingest.drafts[0].slots.first?.fit, "修身")

        await ingest.save()
        XCTAssertEqual(book.store.allLooks().count, 1)
        XCTAssertTrue(book.store.wardrobeItems().isEmpty, "灵感去向只进灵感库")
        let saved = try XCTUnwrap(book.store.allLooks().first)
        XCTAssertEqual(saved.season, "winter", "手填季节要落库")
        XCTAssertEqual(saved.slots.count, 1)
        XCTAssertEqual(saved.slots.first?.styleType, "衬衫")
        XCTAssertEqual(saved.slots.first?.fit, "修身")
    }

    // MARK: - 夹具（复审 ⑤）

    /// 锁图实返字节与文件一致；目录/文件异常必须明确失败，不静默换图。
    func testFixtureLibraryPinnedBytesAndExplicitFailures() throws {
        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("FITDUITests/SyntheticFixtures", isDirectory: true)
        let group1 = try Data(contentsOf: fixtures.appendingPathComponent("group_01.jpg"))
        let group2 = try Data(contentsOf: fixtures.appendingPathComponent("group_02.jpg"))
        let border = try Data(contentsOf: fixtures.appendingPathComponent("border_01.jpg"))
        XCTAssertNotEqual(group1, group2, "两张锁图不能相同")

        XCTAssertEqual(try FixtureLibrary.photos(1, scenario: "multi", directory: fixtures.path).first,
                       group1, "multi 实返 == group_01.jpg")
        XCTAssertEqual(try FixtureLibrary.photos(1, scenario: "multi-delete", directory: fixtures.path).first,
                       group2, "multi-delete 实返 == group_02.jpg")
        XCTAssertEqual(try FixtureLibrary.photos(1, scenario: "border", directory: fixtures.path).first,
                       border, "border 实返 == border_01.jpg")
        XCTAssertFalse(try FixtureLibrary.photos(2, scenario: "look", directory: fixtures.path).isEmpty,
                       "前缀场景取到真实字节")

        XCTAssertThrowsError(try FixtureLibrary.photos(1, scenario: "multi", directory: "")) { error in
            XCTAssertEqual(error as? FixtureLibrary.Failure,
                           FixtureLibrary.Failure.missingDirectory("\(FixtureLibrary.environmentKey) 未设置"))
        }
        XCTAssertThrowsError(try FixtureLibrary.photos(1, scenario: "multi",
                                                       directory: "/nonexistent/fitd-fixtures")) { error in
            XCTAssertEqual(error as? FixtureLibrary.Failure,
                           FixtureLibrary.Failure.missingDirectory("/nonexistent/fitd-fixtures"),
                           "不存在的目录必须报 missingDirectory")
        }

        // 目录里只有 group_01：multi-delete 必须明确报缺 group_02，不能凑合取别的图。
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("fitd-fixtures-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try group1.write(to: temp.appendingPathComponent("group_01.jpg"))
        XCTAssertThrowsError(try FixtureLibrary.photos(1, scenario: "multi-delete", directory: temp.path)) { error in
            XCTAssertEqual(error as? FixtureLibrary.Failure, FixtureLibrary.Failure.missingFile("group_02.jpg"))
        }
        XCTAssertEqual(try FixtureLibrary.photos(1, scenario: "multi", directory: temp.path).first, group1,
                       "同目录 multi 仍取 group_01 真实字节")
        try? FileManager.default.removeItem(at: temp)
    }

    #if DEBUG && targetEnvironment(simulator)

    /// 复审 ④：`multi` / `multi-delete` 锁 group_01 / group_02（两张图必须不同），
    /// 且种子库里的图片路径是真的存在的文件（不允许断链）。
    func testAcceptanceFixturePinsGroupImagesAndSeedsRealMedia() throws {
        XCTAssertEqual(AcceptanceFixture.pinnedFixtureNames(for: "multi"), ["group_01.jpg"])
        XCTAssertEqual(AcceptanceFixture.pinnedFixtureNames(for: "multi-delete"), ["group_02.jpg"])
        XCTAssertEqual(AcceptanceFixture.pinnedFixtureNames(for: "border"), ["border_01.jpg"])
        XCTAssertTrue(AcceptanceFixture.pinnedFixtureNames(for: "look").isEmpty)

        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("FITDUITests/SyntheticFixtures", isDirectory: true)
        let group1 = fixtures.appendingPathComponent("group_01.jpg")
        let group2 = fixtures.appendingPathComponent("group_02.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: group1.path), "缺少 group_01.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: group2.path), "缺少 group_02.jpg")
        let data1 = try Data(contentsOf: group1)
        let data2 = try Data(contentsOf: group2)
        XCTAssertFalse(data1.isEmpty)
        XCTAssertFalse(data2.isEmpty)
        XCTAssertNotEqual(data1, data2, "multi 与 multi-delete 不能锁到同一张图")

        let book = AcceptanceFixture.catalog("multi-delete")
        XCTAssertEqual(book.store.wardrobeItems().count, 5, "multi-delete 预置 5 件衣橱")
        for item in book.store.wardrobeItems() {
            XCTAssertTrue(book.media.exists(item.originalImagePath), "\(item.id) 原图断链")
            XCTAssertTrue(book.media.exists(item.previewImagePath), "\(item.id) 预览断链")
            XCTAssertTrue(book.media.exists(item.thumbImagePath), "\(item.id) 缩略图断链")
        }
    }

    func testAcceptanceFixtureTrashSeedHasTwoItemsWithThreeAndTwentyDaysLeft() throws {
        let book = AcceptanceFixture.catalog("trash-seed")
        let trash = try book.store.trashItems()
        XCTAssertEqual(trash.count, 2)
        let days = trash.map { $0.daysLeft() }.sorted()
        XCTAssertEqual(days, [3, 20])
        XCTAssertEqual(book.store.wardrobeItems().count, 5)
        XCTAssertEqual(book.store.allLooks().count, 2)
    }

    #endif

    // MARK: - 验收保存失败注入（P7 U13）

    /// 环境变量名与语义必须和 P7 U13 的约定逐字一致；非法值一律不注入。
    func testSaveFailureInjectionParsing() {
        XCTAssertEqual(AcceptanceSaveFailureHook.kindKey, "FITD_ACCEPTANCE_SAVE_FAIL_KIND")
        XCTAssertEqual(AcceptanceSaveFailureHook.atKey, "FITD_ACCEPTANCE_SAVE_FAIL_AT")

        // 仅验收模式：普通启动/单测进程永不注入。
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: "stage", at: "1", isAcceptanceMode: false))
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: "insert", at: "1", isAcceptanceMode: false))

        // 正常值：kind 去空白/大小写不敏感；AT 缺省 1 = 第二件。
        XCTAssertEqual(IngestFlowRules.saveFailureInjection(kind: " stage ", at: nil, isAcceptanceMode: true),
                       IngestFlowRules.AcceptanceSaveFailureSpec(step: .stage, pieceIndex: 1))
        XCTAssertEqual(IngestFlowRules.saveFailureInjection(kind: "INSERT", at: "0", isAcceptanceMode: true),
                       IngestFlowRules.AcceptanceSaveFailureSpec(step: .insert, pieceIndex: 0))
        XCTAssertEqual(IngestFlowRules.saveFailureInjection(kind: "insert", at: "2", isAcceptanceMode: true),
                       IngestFlowRules.AcceptanceSaveFailureSpec(step: .insert, pieceIndex: 2))

        // 非法/缺失：不注入（宁可不失败，也不误伤正常保存）。
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: nil, at: "1", isAcceptanceMode: true))
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: "", at: "1", isAcceptanceMode: true))
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: "bogus", at: "1", isAcceptanceMode: true))
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: "stage", at: "x", isAcceptanceMode: true))
        XCTAssertNil(IngestFlowRules.saveFailureInjection(kind: "stage", at: "-1", isAcceptanceMode: true))
    }

    /// 解析结果映射到 `CaptureService` 注入：stage/insert + 件下标（U13 第二件 = 1）。
    func testSaveFailureHookMapsToCaptureInjection() {
        XCTAssertEqual(AcceptanceSaveFailureHook.fault(from: IngestFlowRules.AcceptanceSaveFailureSpec(step: .stage, pieceIndex: 1)),
                       CaptureService.FaultInjection(step: .stage, index: 1))
        XCTAssertEqual(AcceptanceSaveFailureHook.fault(from: IngestFlowRules.AcceptanceSaveFailureSpec(step: .insert, pieceIndex: 1)),
                       CaptureService.FaultInjection(step: .insert, index: 1))
    }

    /// 一次性语义：第一次调用就消耗；非验收模式不注入；未设置环境变量不注入；重试（第二次调用）不再注入。
    func testSaveFailureHookResolveIsAcceptanceOnlyAndOneShot() {
        let environment = [AcceptanceSaveFailureHook.kindKey: "stage",
                           AcceptanceSaveFailureHook.atKey: "1"]

        var consumed = false
        XCTAssertNil(AcceptanceSaveFailureHook.resolve(environment: environment,
                                                       isAcceptanceMode: false,
                                                       consumed: &consumed),
                     "非验收模式即使设了变量也不注入")
        XCTAssertTrue(consumed, "第一次调用即消耗，避免泄漏到后续保存")
        XCTAssertNil(AcceptanceSaveFailureHook.resolve(environment: environment,
                                                       isAcceptanceMode: true,
                                                       consumed: &consumed),
                     "已消耗后重试不再注入（U13 重试必须成功）")

        var fresh = false
        XCTAssertEqual(AcceptanceSaveFailureHook.resolve(environment: environment,
                                                         isAcceptanceMode: true,
                                                         consumed: &fresh),
                       CaptureService.FaultInjection(step: .stage, index: 1))
        XCTAssertTrue(fresh)
        XCTAssertNil(AcceptanceSaveFailureHook.resolve(environment: environment,
                                                       isAcceptanceMode: true,
                                                       consumed: &fresh))

        var untouched = false
        XCTAssertNil(AcceptanceSaveFailureHook.resolve(environment: [:],
                                                       isAcceptanceMode: true,
                                                       consumed: &untouched),
                     "未设置环境变量默认不注入")
        XCTAssertTrue(untouched)
    }

    /// 本测试进程没有 `--fitd-ui-acceptance`：钩子必须恒为 nil（正常使用零影响）。
    func testSaveFailureHookIsInertOutsideAcceptanceMode() {
        XCTAssertNil(AcceptanceSaveFailureHook.consume())
        XCTAssertNil(AcceptanceSaveFailureHook.consume())
    }

    // MARK: - 帮助

    private func makeBook() throws -> Catalog {
        let root = URL.temporaryDirectory
            .appendingPathComponent("fitd-destination-" + UUID().uuidString.lowercased())
        let media = MediaStore(root: root)
        try media.prepare()
        return Catalog(store: try LocalStore.inMemory(media: media), media: media)
    }

    private func temporaryFiles(_ book: Catalog) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: book.media.tmpRoot.path)) ?? []
    }

    /// 三档正式媒体目录里的文件数（确认「无孤图 / 无误删」）。
    private func fileCounts(_ book: Catalog) -> [String: Int] {
        var counts = [String: Int]()
        for name in ["originals", "previews", "thumbs"] {
            let directory = book.media.mediaRoot.appendingPathComponent(name)
            counts[name] = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.count ?? 0
        }
        return counts
    }

    private func preparedPhoto(_ book: Catalog) throws -> PreparedPhoto {
        try ImagePipeline.prepare(image: fakeCameraImage(), store: book.media)
    }

    /// 3 件：外/下/配饰，bbox 在 300×400 图上都大于裁切最小边 16。
    private func threePieces() -> [Garment] {
        var outer = Garment.blank
        outer.layers = ["outer"]
        outer.style_type = "夹克"
        outer.fit = "宽松"
        outer.color_name = "藏青色"
        outer.color_hex = "#2a3854"
        outer.bbox = [0.10, 0.10, 0.70, 0.35]

        var bottom = Garment.blank
        bottom.layers = ["bottom"]
        bottom.style_type = "牛仔裤"
        bottom.fit = "直筒"
        bottom.color_name = "牛仔蓝"
        bottom.color_hex = "#5f82aa"
        bottom.bbox = [0.10, 0.55, 0.70, 0.35]

        var accessory = Garment.blank
        accessory.layers = ["accessory"]
        accessory.style_type = "围巾"
        accessory.fit = "常规"
        accessory.color_name = "黑色"
        accessory.color_hex = "#26262a"
        accessory.bbox = [0.62, 0.55, 0.20, 0.20]

        return [outer, bottom, accessory]
    }

    private func manualItem() -> Garment? {
        var item = Garment.blank
        item.layers = ["inner"]
        item.style_type = "衬衫"
        item.fit = "常规"
        item.color_name = "白色"
        item.color_hex = "#fbfaf7"
        return item
    }

    private func fakeCameraImage() -> UIImage {
        // 300×400：拆多件最小一块（0.2×0.2）也有 60×80 像素，高于裁切最小边 16。
        let size = CGSize(width: 300, height: 400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
}

/// 可注入的识图替身：可造「服务在但识别不出来」「首次 nil」「慢识别」「N 件拆解」。
private actor DestinationVision: VisionService {
    let kind: ClassifyKind
    let lookNil: Bool
    let failFirstLook: Bool
    let multiNilFirst: Bool
    let multiPieces: Int
    let lookDelayMs: Int
    let lookSourceCount: Int

    private(set) var classifyCalls = 0
    private(set) var lookCalls = 0
    private(set) var multiCalls = 0

    init(kind: ClassifyKind,
         lookNil: Bool = false,
         failFirstLook: Bool = false,
         multiNilFirst: Bool = false,
         multiPieces: Int = 2,
         lookDelayMs: Int = 0,
         lookSourceCount: Int = 0) {
        self.kind = kind
        self.lookNil = lookNil
        self.failFirstLook = failFirstLook
        self.multiNilFirst = multiNilFirst
        self.multiPieces = multiPieces
        self.lookDelayMs = lookDelayMs
        self.lookSourceCount = lookSourceCount
    }

    func classify(imageData: Data) async -> ClassifyKind {
        classifyCalls += 1
        return kind
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色",
                          colorHex: "#fbfaf7", layers: ["inner"])
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        multiCalls += 1
        if multiNilFirst, multiCalls == 1 { return nil }
        let pieces = [
            RecognizedPiece(layers: ["outer"], styleType: "夹克", fit: "宽松", colorName: "藏青色",
                            colorHex: "#2a3854", bbox: [0.12, 0.1, 0.70, 0.35]),
            RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "直筒", colorName: "牛仔蓝",
                            colorHex: "#5f82aa", bbox: [0.12, 0.55, 0.70, 0.35]),
            RecognizedPiece(layers: ["accessory"], styleType: "围巾", fit: "常规", colorName: "黑色",
                            colorHex: "#26262a", bbox: [0.60, 0.55, 0.20, 0.20]),
        ]
        return Array(pieces.prefix(max(1, min(pieces.count, multiPieces))))
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        lookCalls += 1
        if lookDelayMs > 0 {
            try? await Task.sleep(nanoseconds: UInt64(lookDelayMs) * 1_000_000)
        }
        if lookNil { return nil }
        if failFirstLook, lookCalls == 1 { return nil }
        return RecognizedLook(season: "spring_autumn", slots: [
            RecognizedSlot(layer: "outer", styleType: "夹克", fit: "宽松",
                           colorName: "藏青色", colorHex: "#2a3854"),
            RecognizedSlot(layer: "inner", styleType: "衬衫", fit: "常规",
                           colorName: "白色", colorHex: "#fbfaf7"),
        ], sourceCount: lookSourceCount)
    }

    func testConnection() async -> VisionTestResult { .ok }
}

/// 本机多件平铺检测替身：固定返回给定结果，并记录被调用次数（验证灵感页不再触发判断）。
private final class StubMultiFlatDetector: LocalMultiFlatDetector, @unchecked Sendable {
    let result: Bool
    private let lock = NSLock()
    private var count = 0

    init(result: Bool) { self.result = result }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func isMultiFlat(imageData: Data) async -> Bool {
        lock.lock()
        count += 1
        lock.unlock()
        return result
    }
}
