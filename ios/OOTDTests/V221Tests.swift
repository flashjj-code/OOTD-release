import XCTest
import UIKit
import ImageIO
@testable import OOTD

/// V2.2.1 回归：识别失败/重试/放弃、识图未开手动兜底、款式按层建议、保存成功关窗、
/// 拆多件、灵感列表清晰度、移除槽位、全屏手势边界与 glm-4v-flash 请求契约。
final class V221Tests: XCTestCase {
    private final class MockVision: VisionService {
        let kind: ClassifyKind
        let garment: RecognizedGarment?
        let pieces: [RecognizedPiece]
        let look: RecognizedLook?
        init(kind: ClassifyKind, garment: RecognizedGarment?, pieces: [RecognizedPiece] = [], look: RecognizedLook? = nil) {
            self.kind = kind
            self.garment = garment
            self.pieces = pieces
            self.look = look
        }
        func classify(imageData: Data) async -> ClassifyKind { kind }
        func recognizeSingle(imageData: Data) async -> RecognizedGarment? { garment }
        func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? { pieces }
        func recognizeLook(imageData: Data) async -> RecognizedLook? { look }
        func testConnection() async -> VisionTestResult { .ok }
    }

    private var mock: MockVision {
        MockVision(kind: .item,
                   garment: RecognizedGarment(styleType: "衬衫", fit: "常规",
                                              colorName: "白色", colorHex: "#fbfaf7",
                                              layers: ["inner"]))
    }

    private var splitMock: MockVision {
        MockVision(kind: .item,
                   garment: nil,
                   pieces: [
                       RecognizedPiece(layers: ["outer"], styleType: "夹克", fit: "常规",
                                       colorName: "黑色", colorHex: "#26262a",
                                       bbox: [0.1, 0.1, 0.8, 0.5]),
                       RecognizedPiece(layers: ["bottom"], styleType: "休闲裤", fit: "宽松",
                                       colorName: "深棕色", colorHex: "#5c4031",
                                       bbox: [0.1, 0.55, 0.8, 0.4]),
                   ])
    }

    /// 记录请求次数，用来确认没有多余上传。
    private final class CountingVision: VisionService, @unchecked Sendable {
        var pieces: [RecognizedPiece]?
        private(set) var singles = 0
        private(set) var multis = 0
        func classify(imageData: Data) async -> ClassifyKind { .item }
        func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
            singles += 1
            return RecognizedGarment(styleType:"衬衫",fit:"",colorName:"白色",colorHex:"#fbfaf7",layers:["inner"])
        }
        func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
            multis += 1
            return pieces
        }
        func recognizeLook(imageData: Data) async -> RecognizedLook? { nil }
        func testConnection() async -> VisionTestResult { .ok }
    }

    /// 一张已数完件数、可以直接摆状态的照片。
    @MainActor
    private func countedImport(_ service: CountingVision,
                               recount: @escaping @MainActor (Data) async -> Int? = { _ in nil })
        async -> (model: WardrobeImport, photo: ImportPhoto) {
        let url = URL(fileURLWithPath:"/offline")
        let model = WardrobeImport([PreparedPhoto(id:"test",originalURL:url,previewURL:url,thumbURL:url)],
                                   service:service,readPreview:{ _ in nil },recount:recount)
        model.start()
        while model.counting { await Task.yield() }
        let photo = model.photos[0]
        photo.review = WardrobeReview(image:Data([1]),service:service,
            detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] },recount:nil)
        return (model,photo)
    }

    private func splitPiece(_ style: String, _ color: String, _ layer: String) -> RecognizedPiece {
        RecognizedPiece(layers:[layer],styleType:style,fit:"",colorName:color,colorHex:"#123456",bbox:[0,0,1,1])
    }

    /// 已拆成两件：外套和长裤。
    @MainActor
    private func showSplit(_ photo: ImportPhoto) {
        let rects = [CGRect(x:0.1,y:0.1,width:0.4,height:0.4),CGRect(x:0.5,y:0.1,width:0.4,height:0.8)]
        photo.boxes = rects.map { ImportPhoto.piece(box:$0) }
        photo.fillBox(RecognizedGarment(styleType:"外套",fit:"",colorName:"黑色",colorHex:"#000000",layers:["outer"]),at:0)
        photo.fillBox(RecognizedGarment(styleType:"长裤",fit:"",colorName:"蓝色",colorHex:"#0000ff",layers:["bottom"]),at:1)
        photo.expected = 2
        photo.initialBoxCount = 2
        photo.split = true
        photo.splitReady = true
        photo.phase = .ready
    }

    @MainActor
    func testRecheckKeepsHandEditsAndSendsOnce() async {
        let service = CountingVision()
        var counts = 0
        let (model,photo) = await countedImport(service) { _ in
            counts += 1
            return 2
        }
        showSplit(photo)
        let keys = photo.boxes.map(\.selfKey), boxes = photo.boxes.map(\.bbox)
        var edited = photo.boxes[0]
        edited.layers = ["mid"]
        photo.updateBox(edited,key:keys[0])
        service.pieces = [splitPiece("大衣","灰色","outer"),splitPiece("牛仔裤","蓝色","bottom")]
        model.recheck(photo)
        model.recheck(photo)
        XCTAssertTrue(photo.rechecking)
        while model.busy { await Task.yield() }
        XCTAssertEqual(counts,1)
        XCTAssertEqual(service.multis,1)
        XCTAssertEqual(service.singles,0)
        XCTAssertEqual(photo.phase,.ready)
        XCTAssertTrue(photo.split)
        XCTAssertFalse(photo.rechecking)
        XCTAssertFalse(photo.recheckFailed)
        XCTAssertEqual(photo.boxes.map(\.selfKey),keys)
        XCTAssertEqual(photo.boxes.map(\.bbox),boxes)
        XCTAssertEqual(photo.boxes.map(\.style_type),["大衣","牛仔裤"])
        XCTAssertEqual(photo.boxes.map(\.layers),[["mid"],["bottom"]])

        // 整次没有结果时，原来的内容照常可存，之后还能再试。
        let before = photo.boxes
        service.pieces = nil
        model.recheck(photo)
        while model.busy { await Task.yield() }
        XCTAssertEqual(photo.phase,.ready)
        XCTAssertEqual(photo.boxes,before)
        XCTAssertTrue(photo.recheckFailed)
        XCTAssertFalse(photo.missing)
        XCTAssertEqual(model.validCount,2)

        // 只有一件没有结果时，另一件照常更新。
        service.pieces = [splitPiece("风衣","灰色","outer")]
        model.recheck(photo)
        while model.busy { await Task.yield() }
        XCTAssertEqual(photo.boxes.map(\.style_type),["风衣","牛仔裤"])
        XCTAssertTrue(photo.recheckFailed)
        XCTAssertTrue(photo.failedKeys.isEmpty)
        XCTAssertTrue(photo.dirty.isEmpty)
        XCTAssertEqual(counts,3)
    }

    @MainActor
    func testRecheckCountingOneTurnsBackIntoSingle() async {
        let service = CountingVision()
        let (model,photo) = await countedImport(service) { _ in 1 }
        // 原单件还在：直接用，不再上传。
        let original = Garment(layers:["mid"],style_type:"开衫",color_name:"米色")
        photo.one = original
        showSplit(photo)
        model.recheck(photo)
        while model.busy { await Task.yield() }
        XCTAssertFalse(photo.split)
        XCTAssertFalse(photo.rechecking)
        XCTAssertEqual(photo.phase,.ready)
        XCTAssertEqual(photo.one,original)
        XCTAssertEqual(service.singles + service.multis,0)
        // 拆分件的内容不留到下次拆分，框的位置还在。
        XCTAssertTrue(photo.boxes.allSatisfy { !Garment.filled($0.style_type) && $0.bbox?.count == 4 })

        // 没有原单件：只做一次单件识别。
        photo.one = nil
        showSplit(photo)
        model.recheck(photo)
        while model.busy { await Task.yield() }
        XCTAssertFalse(photo.split)
        XCTAssertEqual(photo.phase,.ready)
        XCTAssertEqual(photo.one?.style_type,"衬衫")
        XCTAssertFalse(photo.checkCount)
        XCTAssertEqual(service.singles,1)
        XCTAssertEqual(service.multis,0)

        // 已经存过其中一件：剩下的框仍指原来那件，不变回单件。
        service.pieces = [splitPiece("大衣","灰色","outer"),splitPiece("牛仔裤","蓝色","bottom")]
        showSplit(photo)
        photo.savedCount = 1
        model.recheck(photo)
        while model.busy { await Task.yield() }
        XCTAssertTrue(photo.split)
        XCTAssertEqual(service.multis,1)
    }

    @MainActor
    func testConfirmingOneBoxTurnsBackIntoSingle() async {
        let service = CountingVision()
        let (model,photo) = await countedImport(service)
        let original = Garment(layers:["mid"],style_type:"开衫",color_name:"米色")
        photo.one = original
        photo.split = false
        photo.phase = .ready
        photo.boxes = [ImportPhoto.piece(box:CGRect(x:0,y:0,width:1,height:1))]
        model.editSplit(photo)
        XCTAssertEqual(photo.phase,.pending)
        model.confirm(photo)
        XCTAssertFalse(photo.split)
        XCTAssertEqual(photo.phase,.ready)
        XCTAssertEqual(photo.one,original)
        XCTAssertEqual(service.singles + service.multis,0)

        photo.one = nil
        photo.split = true
        photo.phase = .pending
        model.confirm(photo)
        while model.busy { await Task.yield() }
        XCTAssertFalse(photo.split)
        XCTAssertEqual(photo.one?.style_type,"衬衫")
        XCTAssertEqual(service.singles,1)
        XCTAssertEqual(service.multis,0)
    }

    @MainActor
    func testLeavingManualSplitRestoresWithoutUpload() async {
        let service = CountingVision()
        let (model,photo) = await countedImport(service)
        let original = Garment(layers:["mid"],style_type:"开衫",color_name:"米色")
        let box = ImportPhoto.piece(box:CGRect(x:0,y:0,width:1,height:1))
        for (phase,one) in [(ImportPhoto.Phase.ready,Optional(original)),(.failed,nil)] {
            photo.one = one
            photo.split = false
            photo.phase = phase
            photo.boxes = [box]
            photo.expected = 1
            photo.initialBoxCount = 1
            model.editSplit(photo)
            XCTAssertTrue(photo.split)
            photo.boxes.append(ImportPhoto.piece(box:CGRect(x:0,y:0,width:0.5,height:0.5)))
            photo.dirty.insert(box.selfKey)
            model.cancelSplit(photo)
            XCTAssertFalse(photo.split)
            XCTAssertEqual(photo.phase,phase)
            XCTAssertEqual(photo.one,one)
            XCTAssertEqual(photo.boxes,[box])
            XCTAssertTrue(photo.dirty.isEmpty)
            XCTAssertTrue(model.pending.isEmpty)
        }
        XCTAssertFalse(model.busy)
        XCTAssertEqual(service.singles + service.multis,0)

        // 原来没数过件数：换回本机数出的框，临时画的不留。
        await photo.review?.prepare()
        photo.split = false
        photo.phase = .failed
        photo.boxes = []
        photo.expected = 0
        photo.initialBoxCount = 0
        model.editSplit(photo)
        photo.boxes = [box,ImportPhoto.piece(box:CGRect(x:0,y:0,width:0.5,height:0.5))]
        model.cancelSplit(photo)
        XCTAssertEqual(photo.boxes.map(\.bbox),[[0,0,1,1]])
        XCTAssertEqual(photo.expected,1)
        photo.review = WardrobeReview(image:Data([1]),service:service,detect:{ _ in [] },recount:nil)
        await photo.review?.prepare()
        photo.boxes = []
        photo.expected = 0
        photo.phase = .failed
        model.editSplit(photo)
        photo.boxes = [box]
        model.cancelSplit(photo)
        XCTAssertTrue(photo.boxes.isEmpty)
        XCTAssertEqual(service.singles + service.multis,0)

        // 「一图多件」「重新拆分」进来时返回不变。
        showSplit(photo)
        photo.phase = .pending
        model.cancelSplit(photo)
        XCTAssertTrue(photo.split)
        XCTAssertEqual(photo.phase,.pending)
    }

    /// 识别失败（重复失败到可放弃）：真实 prepare 入口 → 重试仍失败 → 放弃识别进手动表单。
    @MainActor
    func testRecognitionFailureRetryAndAbandon() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = MockVision(kind: .unknown, garment: nil)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.recognitionAttempts, 0)
        XCTAssertEqual(ingest.recognitionProblem, "单品识别失败，请重试或手动填写")
        XCTAssertFalse(ingest.recognitionFailed, "单品失败保留可手填草稿")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertTrue(ingest.drafts[0].enabled)
        ingest.abandonRecognition()
        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, "")
        XCTAssertEqual(ingest.drafts.count, 1, "放弃识别后进手动表单")
        XCTAssertEqual(ingest.mode, "quick")
    }

    /// 识图未开启：恢复旧能力，look 给 blankSlot，单品留空字段，仍可手动保存。
    @MainActor
    func testStartWithoutVisionCreatesManualDrafts() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.recognitionProblem, "识图未开启，请在设置里开启识图",
                       "prepare 阶段就能发现识图未开，不用等到识别失败")
        // 灵感页去向：识图未开启直接给空灵感表单（一个未填的槽位）。
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.recognitionProblem, "识图未开启，请在设置里开启识图")
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertEqual(ingest.drafts[0].slots.count, 1)
        XCTAssertFalse(ingest.drafts[0].slots[0].valid, "blankSlot 应保持未填完整")

        // 衣橱页去向：识图未开启直接给空单品表单。
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.recognitionProblem, "识图未开启，请在设置里开启识图")
        XCTAssertEqual(ingest.mode, "quick")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertFalse(ingest.drafts[0].item.valid)
    }

    @MainActor
    func testOrderedPlaceholdersExistBeforePreparationAndClearOnDiscard() throws {
        let book = try makeBook()
        book.tab = 1
        book.beginIngest(photoCount: 4)
        XCTAssertTrue(book.showingIngest)
        XCTAssertEqual(book.ingest.loadingCount, 4)
        XCTAssertFalse(book.ingest.canSave)
        book.ingest.reset()
        XCTAssertEqual(book.ingest.loadingCount, 0)
    }

    @MainActor
    func testSettingsResumeAndSingleRetryKeepManualInput() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        await ingest.prepare([], camera: fakeCameraImage())
        var draft = try XCTUnwrap(ingest.drafts.first)
        draft.item.style_type = "外套"
        ingest.update(draft)
        ingest.serviceOverride = MockVision(kind: .item, garment: nil)
        await ingest.resumeAfterSettings()
        XCTAssertTrue(ingest.drafts[0].recognitionFailed)
        XCTAssertEqual(ingest.drafts[0].item.style_type, "外套")
        let counter = CountingVision()
        ingest.serviceOverride = counter
        await ingest.retryItem(draft.id)
        XCTAssertEqual(counter.singles, 1)
        XCTAssertEqual(ingest.drafts[0].prepared, draft.prepared)
        XCTAssertEqual(ingest.drafts[0].item.style_type, "外套")
        XCTAssertEqual(ingest.drafts[0].item.color_name, "白色")
        XCTAssertFalse(ingest.preparing)
        XCTAssertEqual(ingest.recognitionFailures, 0)
        await ingest.retryItem(draft.id)
        XCTAssertEqual(counter.singles, 1)
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testRetryOnlyRequestedLegacyRow() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = MockVision(kind: .item, garment: nil)
        let photo = fakeCameraImage()
        await ingest.prepare([], camera: photo, fixtureImages: [try XCTUnwrap(photo.pngData())])
        XCTAssertEqual(ingest.drafts.map(\.position), [0, 1])
        let first = try XCTUnwrap(ingest.drafts.first)
        let second = try XCTUnwrap(ingest.drafts.last)
        let counter = CountingVision()
        ingest.serviceOverride = counter
        await ingest.retryItem(second.id)
        XCTAssertEqual(counter.singles, 1)
        XCTAssertEqual(ingest.drafts.map(\.id), [first.id, second.id])
        XCTAssertTrue(ingest.drafts[0].recognitionFailed)
        XCTAssertTrue(ingest.drafts[1].item.valid)
        XCTAssertEqual(ingest.recognitionFailures, 1)
        XCTAssertFalse(ingest.canSave)
    }
    #endif

    @MainActor
    func testRecognitionOverlapsSecondCountAndCancellation() async throws {
        let service = CountingVision()
        let sources = ["a", "b"].map { id in
            let url = URL(fileURLWithPath: "/" + id)
            return PreparedPhoto(id: id, originalURL: url, previewURL: url, thumbURL: url)
        }
        var release: CheckedContinuation<Data?, Never>?
        let batch = WardrobeImport(sources, service: service, readPreview: { url in
            if url.lastPathComponent == "a" { return Data([1]) }
            return await withCheckedContinuation { release = $0 }
        }, makeReview: { data in
            WardrobeReview(image: data, service: service, detect: { _ in [CGRect(x: 0, y: 0, width: 1, height: 1)] }, delay: .zero, recount: nil)
        })
        batch.start()
        for _ in 0..<200 where release == nil || batch.photos[0].phase != .ready {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotNil(release)
        XCTAssertEqual(batch.photos[0].phase, .ready)
        XCTAssertEqual(service.singles, 1)
        XCTAssertTrue(batch.busy)
        batch.cancel()
        release?.resume(returning: Data([2]))
        await Task.yield()
        XCTAssertEqual(service.singles, 1)
        XCTAssertNil(batch.photos[1].review)
    }

    @MainActor
    func testMockRecognitionFillsQuickDraft() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = mock
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.retryRecognition()
        XCTAssertEqual(ingest.recognitionProblem, "")
        XCTAssertEqual(ingest.mode, "quick")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertTrue(ingest.drafts[0].item.valid)
    }

    @MainActor
    func testMixedImportRemindsAboutZeroBoxesAndKeepsIncompleteRows() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = mock
        await ingest.prepare([], camera:fakeCameraImage())
        let photo = try XCTUnwrap(ingest.prepared.first)
        let model = WardrobeImport([photo,photo],service:mock)
        let first = model.photos[0]
        let second = model.photos[1]
        first.split = true
        first.phase = .pending
        second.phase = .ready
        second.one = ingest.drafts[0].item
        XCTAssertEqual(model.reminder, "还有 1 张没拆分")
        XCTAssertEqual(model.validCount, 1)
        model.confirm(first)
        XCTAssertEqual(first.phase, .pending)
        first.boxes = [ImportPhoto.piece(box:CGRect(x:0,y:0,width:0.5,height:1))]
        first.phase = .ready
        XCTAssertEqual(model.reminder, "还有 1 件没填完")
        first.phase = .failed
        XCTAssertEqual(model.reminder, "还有 1 张识别失败")
        XCTAssertEqual(model.validCount, 1)
    }

    @MainActor
    func testLastToggleOwnsFailedPreviewRetry() async throws {
        let book = try makeBook()
        book.ingest.serviceOverride = mock
        await book.ingest.prepare([],camera:fakeCameraImage())
        let source = try XCTUnwrap(book.ingest.prepared.first)
        var reads = 0
        var resume: CheckedContinuation<Data?,Never>?
        let model = WardrobeImport([source],service:mock,readPreview:{ _ in
            reads += 1
            if reads == 1 { return nil }
            return await withCheckedContinuation { resume = $0 }
        })
        defer { model.cancel() }
        let photo = model.photos[0]
        model.start()
        for _ in 0..<100 where model.counting { await Task.yield() }
        XCTAssertEqual(photo.phase,.failed)
        photo.one = Garment.blank
        photo.one?.style_type = "手填"
        photo.manualSingle = true
        model.toggle(photo)
        for _ in 0..<100 where resume == nil { await Task.yield() }
        let finish = try XCTUnwrap(resume)
        model.toggle(photo)
        finish.resume(returning:fakeCameraImage().jpegData(compressionQuality:0.8))
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(photo.split)
        XCTAssertEqual(photo.phase,.failed)
        XCTAssertEqual(photo.one?.style_type,"手填")
        XCTAssertNil(photo.review)
        XCTAssertEqual(reads,2)
    }

    @MainActor
    func testManualDraftRetryAndReturningFromSplit() async throws {
        let book = try makeBook()
        let service = mock
        book.ingest.serviceOverride = service
        await book.ingest.prepare([],camera:fakeCameraImage())
        let source = try XCTUnwrap(book.ingest.prepared.first)
        let model = WardrobeImport([source],service:service,readPreview:{ _ in nil })
        model.start()
        while model.counting { await Task.yield() }
        let photo = model.photos[0]
        for viaToggle in [false,true] {
            for field in 0...5 {
                photo.review = WardrobeReview(image:Data([1]),service:service,
                    detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] },recount:nil)
                photo.phase = .failed
                photo.split = false
                photo.manualSingle = true
                var draft = Garment.blank
                switch field {
                case 1: draft.style_type = "夹克"
                case 2: draft.color_name = "红色"
                case 3: draft.layers = ["mid"]
                case 4: draft.color_hex = "#ffeeff"
                case 5: draft.style_type = "夹克"; draft.style_type = "  "
                default: break
                }
                photo.one = draft
                if viaToggle { model.toggle(photo); model.toggle(photo) }
                else { model.retry(photo) }
                while model.busy { await Task.yield() }
                if field == 0 || field == 5 {
                    XCTAssertEqual(photo.phase,.ready)
                    XCTAssertEqual(photo.one?.style_type,"衬衫")
                } else { XCTAssertEqual(photo.one,draft) }
            }
        }
    }

    @MainActor
    func testManualBoxSurvivesConfirmationUntilMovedAgain() {
        let url = URL(fileURLWithPath: "/offline")
        let photo = ImportPhoto(PreparedPhoto(id:"test",originalURL:url,previewURL:url,thumbURL:url))
        let rect = CGRect(x:0,y:0,width:1,height:1)
        photo.boxes = [ImportPhoto.piece(box:rect), ImportPhoto.piece(box:rect)]
        let key = photo.boxes[0].selfKey, other = photo.boxes[1].selfKey
        photo.failedKeys = [key,other]
        photo.dirty = [key,other]
        var draft = photo.boxes[0]
        draft.style_type = "衬衫"
        photo.updateBox(draft,key:key)
        XCTAssertEqual(photo.failedKeys,[key,other])
        XCTAssertEqual(photo.dirty,[key,other])
        XCTAssertEqual(photo.cropIndices,[0,1])
        // 没拖过框时沿用原规则，已填的款式不重发，仍可点「重试」。
        photo.dirty = []
        XCTAssertEqual(photo.cropIndices,[1])
        photo.dirty = [key,other]
        draft.color_name = "白色"
        draft.layers = ["inner"]
        photo.updateBox(draft,key:key)
        XCTAssertEqual(photo.failedKeys,[other])
        XCTAssertEqual(photo.dirty,[other])
        XCTAssertEqual(photo.boxes[0],draft)
        XCTAssertEqual(photo.cropIndices,[1])
        photo.dirty.insert(key)
        XCTAssertEqual(photo.cropIndices,[0,1])
    }

    @MainActor
    func testRecognitionFillsOnlyFieldsNotEnteredByHand() {
        let url = URL(fileURLWithPath: "/offline")
        func make() -> (photo: ImportPhoto, key: String) {
            let photo = ImportPhoto(PreparedPhoto(id:"test",originalURL:url,previewURL:url,thumbURL:url))
            photo.boxes = [ImportPhoto.piece(box:CGRect(x:0,y:0,width:1,height:1))]
            photo.failedKeys = [photo.boxes[0].selfKey]
            return (photo,photo.boxes[0].selfKey)
        }
        func value(_ style:String,_ color:String,_ hex:String,_ layers:[String]) -> RecognizedGarment {
            RecognizedGarment(styleType:style,fit:"",colorName:color,colorHex:hex,layers:layers)
        }
        let coat = value("大衣","黑色","#000000",["outer"])
        let empty = value("","","",[])

        // 手填完整后再拖框：全部保留，模型没有答案也不算失败。
        let (moved,movedKey) = make()
        var draft = moved.boxes[0]
        draft.style_type = "开衫"
        draft.color_name = "米色"
        draft.color_hex = "#eeeecc"
        draft.layers = ["mid"]
        moved.updateBox(draft,key:movedKey)
        for answer in [coat,empty,nil] {
            moved.dirty = [movedKey]
            moved.fillBox(answer,at:0)
            XCTAssertEqual(moved.boxes[0],draft)
            XCTAssertTrue(moved.failedKeys.isEmpty)
        }

        // 只填一半：保留款式，补上颜色和分层。
        let (half,halfKey) = make()
        draft = half.boxes[0]
        draft.style_type = "开衫"
        half.updateBox(draft,key:halfKey)
        half.dirty = [halfKey]
        half.fillBox(coat,at:0)
        XCTAssertEqual(half.boxes[0].style_type,"开衫")
        XCTAssertEqual(half.boxes[0].color_name,"黑色")
        XCTAssertEqual(half.boxes[0].layers,["outer"])
        XCTAssertTrue(half.failedKeys.isEmpty)

        // 主动重试：模型缺款式时仍算失败，补到款式后其余手填内容不变。
        let (retry,retryKey) = make()
        draft = retry.boxes[0]
        draft.color_name = "米色"
        draft.layers = ["mid"]
        retry.updateBox(draft,key:retryKey)
        retry.retryKey = retryKey
        XCTAssertEqual(retry.cropIndices,[0])
        retry.fillBox(value("","黑色","#000000",["outer"]),at:0)
        XCTAssertEqual(retry.boxes[0].color_name,"米色")
        XCTAssertEqual(retry.failedKeys,[retryKey])
        retry.fillBox(coat,at:0)
        XCTAssertEqual(retry.boxes[0].style_type,"大衣")
        XCTAssertEqual(retry.boxes[0].color_name,"米色")
        XCTAssertEqual(retry.boxes[0].layers,["mid"])
        XCTAssertTrue(retry.failedKeys.isEmpty)

        // 没手改过的模型结果，拖框后仍会更新，但空值不覆盖。
        let (model,modelKey) = make()
        model.fillBox(coat,at:0)
        model.dirty = [modelKey]
        model.fillBox(value("衬衫","白色","#ffffff",["inner"]),at:0)
        XCTAssertEqual(model.boxes[0].title,"白色衬衫")
        model.fillBox(empty,at:0)
        XCTAssertEqual(model.boxes[0].title,"白色衬衫")
        XCTAssertEqual(model.boxes[0].layers,["inner"])
    }

    @MainActor
    func testBoxShortageSurvivesReopeningAndSwitchingModes() async throws {
        let book = try makeBook()
        book.ingest.serviceOverride = mock
        await book.ingest.prepare([],camera:fakeCameraImage())
        let model = WardrobeImport([try XCTUnwrap(book.ingest.prepared.first)],service:mock)
        let photo = model.photos[0]
        photo.review = WardrobeReview(image:Data([1]),service:mock,detect:{ _ in [] },recount:nil)
        photo.one = Garment(layers:["inner"],style_type:"衬衫",color_name:"白色")
        photo.split = true
        photo.phase = .pending
        photo.expected = 2
        photo.initialBoxCount = 1
        let rect = CGRect(x:0,y:0,width:1,height:1)
        photo.boxes = [ImportPhoto.piece(box:rect)]
        photo.boxes.append(ImportPhoto.piece(box:rect))
        photo.removeBox(at:1)
        model.toggle(photo)
        model.toggle(photo)
        model.editSplit(photo)
        XCTAssertEqual(photo.remaining,2)
        XCTAssertTrue(photo.missing)
        XCTAssertEqual(SplitLayout.hint(expected:photo.remaining,boxes:1),"还差 1 件没框")
        photo.boxes.append(ImportPhoto.piece(box:rect))
        model.remove(photo,at:1)
        XCTAssertTrue(photo.missing)
        photo.expected = 3
        photo.initialBoxCount = 2
        photo.savedCount = 1
        photo.boxes.append(ImportPhoto.piece(box:rect))
        XCTAssertEqual(photo.remaining,2)
        XCTAssertFalse(photo.missing)
    }

    @MainActor
    func testThirteenBoxesStayPendingUntilReduced() async throws {
        let book = try makeBook()
        book.ingest.serviceOverride = mock
        await book.ingest.prepare([],camera:fakeCameraImage())
        let source = try XCTUnwrap(book.ingest.prepared.first)
        let model = WardrobeImport([source],service:mock)
        let photo = model.photos[0]
        photo.phase = .pending
        photo.split = true
        photo.initialBoxCount = 13
        photo.expected = 13
        photo.boxes = (0..<13).map { _ in ImportPhoto.piece(box:CGRect(x:0,y:0,width:1,height:1)) }
        model.confirm(photo)
        XCTAssertEqual(photo.phase,.pending)
        model.remove(photo,at:0)
        XCTAssertEqual(photo.remaining,12)
        XCTAssertFalse(photo.missing)
        XCTAssertNil(SplitLayout.hint(expected:photo.remaining,boxes:photo.boxes.count))
        model.confirm(photo)
        XCTAssertEqual(photo.phase,.queued)
    }

    @MainActor
    func testRecognizedLayersSurviveQuickSplitAndRestore() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let rows: [[String: Any]] = EngineLayers.all.map { key in
            ["style": "基本款", "color": "黑色", "layer": key, "bbox": [0, 0, 1, 1]]
        }
        let pieces = try XCTUnwrap(sanitizePieces(["pieces": rows]))
        let single = try XCTUnwrap(sanitizeGarment(rows[3]))
        ingest.serviceOverride = MockVision(kind: .item, garment: single, pieces: pieces)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.drafts.first?.item.layers, ["bottom"])
        await ingest.toggleSplit()
        let split = try XCTUnwrap(ingest.drafts.first)
        XCTAssertEqual(split.pieces.compactMap(\.layers), EngineLayers.all.map { [$0] })
        XCTAssertTrue(split.pieces.allSatisfy { $0.layer == nil })
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.drafts.first?.item.layers, ["bottom"])
    }

    @MainActor
    func testLayerHintFollowsActiveDraftAndDoesNotBlockSaving() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let row: [String:Any] = ["style":"衬衫","layer":"outer","color":"白色","bbox":[0,0,1,1]]
        ingest.serviceOverride = MockVision(kind:.item, garment:sanitizeGarment(row),
                                            pieces:try XCTUnwrap(sanitizePieces(["pieces":[row]])))
        await ingest.prepare([], camera:fakeCameraImage())
        XCTAssertTrue(ingest.canSave)
        XCTAssertEqual(ingest.drafts[0].item.needsLayerConfirmation, true)
        ingest.drafts[0].item.layers = ["inner"]
        XCTAssertNil(ingest.drafts[0].item.needsLayerConfirmation)
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.drafts[0].pieces.first?.needsLayerConfirmation, true)
        XCTAssertTrue(ingest.canSave)
        await ingest.toggleSplit()
        XCTAssertNil(ingest.drafts[0].item.needsLayerConfirmation)
    }

    @MainActor
    func testUnnamedDraftMustBeCompletedBeforeSave() async throws {
        let book = try makeBook()
        let one = try XCTUnwrap(sanitizeGarment(["style_type": "", "layer": "bottom", "color": "浅蓝色"]))
        let ingest = book.ingest
        ingest.serviceOverride = MockVision(kind: .item, garment: one)
        await ingest.prepare([], camera: fakeCameraImage())
        let draft = try XCTUnwrap(ingest.drafts.first)
        XCTAssertEqual(draft.item.layers, ["bottom"])
        XCTAssertEqual(draft.item.color_name, "浅蓝色")
        XCTAssertFalse(ingest.canSave)
        ingest.drafts[0].item.style_type = "短裤"
        XCTAssertTrue(ingest.canSave)
    }

    @MainActor
    func testLookEmptyTemplateIsNotAnOmission() async throws {
        let book = try makeBook()
        let look = try XCTUnwrap(sanitizeLook(["slots": [
            ["layer":"bottom"], ["style":"衬衫","layer":"inner","color":"白色"]
        ]]))
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = MockVision(kind: .look, garment: nil, look: look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertNil(ingest.missingFields)
        XCTAssertTrue(ingest.canSave)
        let text = #"{"slots":[{"layer":"inner","style":"衬衫","style":"衬衫","color":"白色"}]}"#
        let loss = try XCTUnwrap(CloudVisionClient.parseModelObject(text).flatMap(sanitizeLook))
        ingest.begin(destination: .look)
        ingest.serviceOverride = MockVision(kind: .look, garment: nil, look: loss)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.missingFields, "可能有漏件")
        XCTAssertTrue(ingest.canSave)
    }

    @MainActor
    func testColorOnlyLookNeedsStyleAndActualLayer() async throws {
        let book = try makeBook()
        let look = try XCTUnwrap(sanitizeLook(["slots": [["style_type": "", "color": "白色"]]]))
        let ingest = book.ingest
        ingest.begin(destination: .look)
        ingest.serviceOverride = MockVision(kind: .look, garment: nil, look: look)
        await ingest.prepare([], camera: fakeCameraImage())
        let slot = try XCTUnwrap(ingest.drafts.first?.slots.first)
        XCTAssertEqual(slot.layer, "")
        XCTAssertNil(slot.layers)
        XCTAssertFalse(ingest.canSave)
        XCTAssertEqual(ingest.missingFields, "请补全款式、分层")
        ingest.drafts[0].slots[0].style_type = "衬衫"
        XCTAssertEqual(ingest.missingFields, "请补全分层")
        XCTAssertFalse(ingest.canSave)
        ingest.drafts[0].slots[0].layer = "inner"
        XCTAssertTrue(ingest.canSave)
    }

    @MainActor
    func testManualLayerAndMissingCropBlockSaveUntilEdited() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let raw = ["style": "基本款", "color": "白色", "layer": "unknown"]
        let one = try XCTUnwrap(sanitizeGarment(raw))
        let pieces = try XCTUnwrap(sanitizePieces(["pieces": [raw]]))
        ingest.serviceOverride = MockVision(kind: .item, garment: one, pieces: pieces)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertFalse(ingest.canSave)
        let draft = try XCTUnwrap(ingest.drafts.first)
        XCTAssertFalse(draft.recognitionFailed)
        XCTAssertEqual(draft.item.style_type, "基本款")
        XCTAssertEqual(draft.item.layers, [])
        XCTAssertNil(ingest.missingFields)
        ingest.drafts[0].usesPresetRouting = true
        XCTAssertEqual(ingest.missingFields, "请补填功能层")
        ingest.drafts[0].item.layers = ["inner"]
        XCTAssertNil(ingest.missingFields)
        ingest.drafts[0].item.style_type = ""
        XCTAssertEqual(ingest.missingFields, "请补填款式")
        ingest.drafts[0].item.style_type = "基本款"
        XCTAssertTrue(ingest.canSave)
        await ingest.toggleSplit()
        let piece = try XCTUnwrap(ingest.drafts.first?.pieces.first)
        XCTAssertNil(piece.bbox)
        ingest.drafts[0].pieces[0].layers = ["inner"]
        XCTAssertFalse(ingest.canSave)
        ingest.drafts[0].pieces[0].bbox = CropBox.move([], corner: 4, dx: 0.05, dy: 0)
        XCTAssertTrue(ingest.canSave)
    }

    @MainActor
    func testToggleSplitUsesRecognizedPieces() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = mock
        await ingest.prepare([], camera: fakeCameraImage())
        await ingest.retryRecognition()
        XCTAssertEqual(ingest.mode, "quick")
        ingest.serviceOverride = splitMock
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertEqual(ingest.drafts[0].pieces.count, 2)
        XCTAssertTrue(ingest.drafts[0].pieces.allSatisfy(\.valid))
        XCTAssertTrue(ingest.canSave)
    }

    @MainActor
    func testStyleSuggestionsFollowLayerKeepHistoryAndFallBack() throws {
        let book = try makeBook()
        let historicalStyle = "拼接立领斗篷"
        XCTAssertFalse(Catalog.layerStyleSuggestions.values.joined().contains(historicalStyle))
        XCTAssertFalse(book.styles(for: ["outer"]).contains(historicalStyle))
        XCTAssertFalse(book.styles(for: nil).contains(historicalStyle))
        try book.store.insertItem(ItemDraft(id: "style-outer",
                                            styleType: historicalStyle,
                                            fit: "常规",
                                            layers: ["outer"],
                                            colorName: "黑色",
                                            colorHex: "#26262a",
                                            originalImagePath: "Media/originals/style-outer.jpg",
                                            previewImagePath: "Media/previews/style-outer.jpg",
                                            thumbImagePath: "Media/thumbs/style-outer.jpg"))
        book.reload()
        XCTAssertEqual(Set(Catalog.layerStyleSuggestions.keys),
                       Set(EngineLayers.all), "suggestions 必须覆盖全部 7 层")
        let outer = book.styles(for: ["outer"])
        XCTAssertTrue(outer.contains("大衣"))
        XCTAssertTrue(outer.contains(historicalStyle))
        XCTAssertFalse(outer.contains("休闲裤"))
        let bottom = book.styles(for: ["bottom"])
        XCTAssertTrue(bottom.contains("休闲裤"))
        XCTAssertFalse(bottom.contains(historicalStyle))
        XCTAssertEqual(book.styles(for: nil), book.options.styles)
        XCTAssertEqual(book.styles(for: ["missing-layer"]), book.options.styles)
    }

    @MainActor
    func testRemoveLastLookSlotDisablesRowAndKeepsUnsavedState() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        var slot = Garment.blank
        slot.localKey = "slot-1"
        slot.layers = nil
        slot.layer = "inner"
        slot.style_type = "衬衫"
        slot.fit = "常规"
        slot.color_name = "白色"
        slot.color_hex = "#fbfaf7"
        ingest.drafts[0].slots = [slot]
        XCTAssertTrue(ingest.drafts[0].enabled)
        XCTAssertTrue(ingest.drafts[0].slots[0].valid)
        let draftID = ingest.drafts[0].id
        XCTAssertTrue(ingest.canSave)
        ingest.removeSlot(slot.selfKey, from: draftID)
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertEqual(ingest.drafts.first?.id, draftID)
        XCTAssertEqual(ingest.drafts.first?.slots.count, 0)
        XCTAssertEqual(ingest.drafts.first?.enabled, false)
        XCTAssertFalse(ingest.canSave)
        XCTAssertTrue(book.store.allLooks().isEmpty)
    }

    @MainActor
    func testSaveSuccessClosesIngestSheet() async throws {
        let book = try makeBook()
        book.showingIngest = true
        let ingest = book.ingest
        await ingest.prepare([], camera: fakeCameraImage())
        ingest.mode = "quick"
        var item = Garment.blank
        item.layers = ["inner"]
        item.style_type = "衬衫"
        item.fit = "常规"
        item.color_name = "白色"
        item.color_hex = "#fbfaf7"
        var draft = Ingest.Draft(id: "manual",
                                 prepared: try XCTUnwrap(ingest.firstPreparedPhoto()),
                                 season: "spring_autumn")
        draft.item = item
        ingest.drafts = [draft]
        await ingest.save()
        XCTAssertFalse(book.showingIngest)
        XCTAssertTrue(ingest.drafts.isEmpty)
        XCTAssertEqual(book.store.wardrobeItems().count, 1)
    }

    /// look 模式保存成功同样自动关窗并落库；放弃路径 reset 后可重新 start/toggleSplit。
    @MainActor
    func testLookSaveClosesSheetAndAbandonPathReenters() async throws {
        let book = try makeBook()
        book.showingIngest = true
        let ingest = book.ingest
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.mode, "look")
        var slot = Garment.blank
        slot.localKey = "slot-save"
        slot.layers = nil
        slot.layer = "inner"
        slot.style_type = "衬衫"
        slot.fit = "常规"
        slot.color_name = "白色"
        slot.color_hex = "#fbfaf7"
        ingest.drafts[0].slots = [slot]
        await ingest.save()
        XCTAssertFalse(book.showingIngest)
        XCTAssertEqual(book.store.allLooks().count, 1)

        ingest.reset()
        XCTAssertTrue(ingest.drafts.isEmpty)
        XCTAssertTrue(ingest.prepared.isEmpty)
        ingest.begin(destination: .wardrobe)
        ingest.serviceOverride = mock
        await ingest.prepare([], camera: fakeCameraImage())
        XCTAssertEqual(ingest.mode, "quick")
        ingest.serviceOverride = splitMock
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertEqual(ingest.drafts[0].pieces.count, 2)
    }

    @MainActor
    func testCutoutOnlyInvalidatesItsOwnImage() throws {
        let book = try makeBook()
        for id in ["one", "two"] {
            try book.store.insertItem(ItemDraft(id: id, styleType: "衬衫", fit: "常规", layers: ["inner"],
                colorName: "白色", colorHex: "#fbfaf7", originalImagePath: "Media/originals/\(id).jpg",
                previewImagePath: "Media/previews/\(id).jpg", thumbImagePath: "Media/thumbs/\(id).jpg"))
        }
        book.refreshWardrobe()
        let path = "Media/cutouts/one.png"
        let old = book.imageKey(path)
        let other = book.imageKey("Media/previews/two.jpg")
        try book.store.setCutout(id: "one", cutoutImagePath: path, status: "done")
        book.cutouts.onItemChanged?("one")
        XCTAssertNotEqual(book.imageKey(path), old)
        XCTAssertEqual(book.imageKey("Media/previews/two.jpg"), other)
        XCTAssertEqual(book.updatedPaths(["Media/previews/one.jpg"]).first, path)
        XCTAssertEqual(book.clothes.first { $0.id == "one" }?.paths.first, path)
    }

    @MainActor
    func testDetailAllowsTakingAnAutomaticMatchButProtectsAnotherSlotsManualChoice() throws {
        let book = try makeBook()
        try book.store.insertItem(ItemDraft(id: "shirt", styleType: "衬衫", fit: "常规", layers: ["inner"],
            colorName: "白色", colorHex: "#fbfaf7", originalImagePath: "Media/originals/shirt.jpg",
            previewImagePath: "Media/previews/shirt.jpg", thumbImagePath: "Media/thumbs/shirt.jpg"))
        let paths = try writeFakeLook(book.media)
        let slots = ["first", "second"].map { id in
            SlotDraft(id: id, layer: "inner", styleType: "衬衫", fit: "常规",
                      colorName: "白色", colorHex: "#fbfaf7")
        }
        try book.store.insertLook(LookDraft(id: "look", season: "summer", coverImagePath: paths.original,
            previewImagePath: paths.preview, thumbImagePath: paths.thumb, slots: slots))

        let automatic = try XCTUnwrap(book.detail(lookId: "look"))
        let original = try XCTUnwrap(automatic.matches.first { $0.item?.id == "shirt" })
        let target = try XCTUnwrap(automatic.matches.first { $0.item == nil })
        let available = try XCTUnwrap(target.candidates.first { $0.id == "shirt" })
        XCTAssertTrue(available.occupied)
        XCTAssertFalse(available.isDisabled)

        try book.setOverride(slotId: target.id, itemId: available.id)
        let manual = try XCTUnwrap(book.detail(lookId: "look"))
        let selected = try XCTUnwrap(manual.matches.first { $0.id == target.id })
        XCTAssertEqual(selected.item?.id, "shirt")
        let own = try XCTUnwrap(selected.candidates.first { $0.id == "shirt" })
        XCTAssertFalse(own.occupied)
        XCTAssertFalse(own.isDisabled)
        let other = try XCTUnwrap(manual.matches.first { $0.id == original.id })
        let reserved = try XCTUnwrap(other.candidates.first { $0.id == "shirt" })
        XCTAssertTrue(reserved.occupied)
        XCTAssertTrue(reserved.isDisabled)
    }

    @MainActor
    func testRapidSeasonChangeThenDeleteRefreshesOnce() async throws {
        let book = try makeBook()
        for id in ["summer", "winter", "winter2"] {
            let paths = try writeFakeLook(book.media)
            try book.store.insertLook(LookDraft(id: id, season: id == "summer" ? "summer" : "winter",
                coverImagePath: paths.original, previewImagePath: paths.preview, thumbImagePath: paths.thumb,
                slots: [SlotDraft(id: "slot-" + id, layer: "inner", styleType: "衬衫", fit: "常规",
                                  colorName: "白色", colorHex: "#fbfaf7")]))
        }
        book.choose("summer")
        book.choose("winter")
        book.choose("summer")
        book.choose("winter")
        let expected: Set<String> = ["winter", "winter2"]
        XCTAssertEqual(Set(book.looks.map(\.id)), expected)
        XCTAssertTrue(book.looks.allSatisfy { $0.counts.miss == 0 })
        for _ in 0..<200 where book.looks.contains(where: { $0.counts.miss == 0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(Set(book.looks.map(\.id)), expected)
        XCTAssertTrue(book.looks.allSatisfy { $0.counts.miss == 1 })
        book.refreshLooks()
        XCTAssertTrue(book.looks.allSatisfy { $0.counts.miss == 1 })
        book.lookSelection = expected
        let before = book.revision
        XCTAssertEqual(book.deleteLooks(Array(expected)), 0)
        XCTAssertEqual(book.revision, before + 1)
        XCTAssertTrue(book.lookSelection.isEmpty)
        XCTAssertTrue(book.looks.isEmpty)
        XCTAssertNotNil(book.store.look(id: "summer"))
    }

    /// 列表用 preview、缩略图真实更小；Catalog.image 按 displayScale 出图并标对 scale。
    @MainActor
    func testLookLibraryUsesPreviewAndScaledImage() async throws {
        let book = try makeBook()
        let paths = try writeFakeLook(book.media)
        try book.store.insertLook(LookDraft(id: "look-clear",
                                            season: "spring_autumn",
                                            coverImagePath: paths.original,
                                            previewImagePath: paths.preview,
                                            thumbImagePath: paths.thumb,
                                            slots: [SlotDraft(id: "slot-clear",
                                                              layer: "inner",
                                                              styleType: "衬衫",
                                                              fit: "常规",
                                                              colorName: "白色",
                                                              colorHex: "#fbfaf7")]))
        book.refreshLooks()
        XCTAssertEqual(book.looks.first?.preview_image_path, paths.preview)
        let previewPixels = try imageSize(at: book.media.url(for: paths.preview))
        let thumbPixels = try imageSize(at: book.media.url(for: paths.thumb))
        XCTAssertGreaterThan(previewPixels.width, thumbPixels.width)

        let image = try await requireImage(book.image(paths: [paths.preview], scale: 3))
        XCTAssertEqual(image.scale, 3)
        let scaled = try requireCG(image)
        let sourceLong = Int(max(previewPixels.width, previewPixels.height))
        XCTAssertEqual(sourceLong, 880)
        XCTAssertEqual(max(scaled.width, scaled.height), min(sourceLong, 800 * 3))
    }

    @MainActor
    func testZoomMathClampAndOriginalLoad() async throws {
        let book = try makeBook()
        let paths = try writeFakeLook(book.media)
        let payload = ZoomPhoto(paths: [paths.original, paths.preview], label: "测试大图")
        XCTAssertEqual(ZoomMath.clampScale(2, 3), 6)
        XCTAssertEqual(ZoomMath.clampScale(3, 3), 6)
        XCTAssertEqual(ZoomMath.clampOffset(CGSize(width: 9999, height: -9999), scale: 2).width, 240)
        XCTAssertEqual(ZoomMath.clampOffset(CGSize(width: 9999, height: -9999), scale: 2).height, -240)
        XCTAssertEqual(ZoomMath.clampOffset(CGSize(width: 10, height: -10), scale: 1), .zero)
        let original = try await requireImage(book.image(paths: payload.paths, edge: 1800, scale: 3))
        let scaled = try requireCG(original)
        let sourceSize = try imageSize(at: book.media.url(for: paths.original))
        let sourceLong = Int(max(sourceSize.width, sourceSize.height))
        XCTAssertEqual(max(scaled.width, scaled.height), min(sourceLong, 1800 * 3))
        let fallback = try await requireImage(book.image(paths: ["missing.jpg", paths.preview], edge: 1800, scale: 3))
        let fallbackPixels = try requireCG(fallback)
        XCTAssertEqual(max(fallbackPixels.width, fallbackPixels.height), 880)
        XCTAssertEqual(original.accessibilityLabel, nil)
        XCTAssertEqual(payload.label, "测试大图")
    }

    @MainActor
    func testCloudRequestTargetsZhipuGlm4vFlashAndDropsKeyEcho() async throws {
        final class Capture: URLProtocol {
            static var lastBody: Data?
            static var lastURL: URL?
            static var echoKey = false
            static var wrapped = false
            static var status = 200
            static var rateLimitedAt: ContinuousClock.Instant?
            static var lastStart: ContinuousClock.Instant?
            static var timeout = false
            static var timeoutsLeft = 0
            static var choice: String?
            static var replies = [String]()
            static var requestCount = 0
            static var seconds: TimeInterval = 0
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.lastStart = .now
                Self.requestCount += 1
                Self.lastURL = request.url
                Self.seconds = request.timeoutInterval
                if Self.timeout || Self.timeoutsLeft > 0 {
                    if Self.timeoutsLeft > 0 { Self.timeoutsLeft -= 1 }
                    client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }
                Self.lastBody = Self.body(of: request)
                var garment: [String: Any] = [
                    "style_type": "衬衫", "color_name": "白色", "color_hex": "#fbfaf7", "layers": ["inner"],
                ]
                if Self.echoKey { garment["key"] = "sk-test" }
                if Self.wrapped {
                    garment["bbox"] = [0, 0, 1, 1]
                    garment = ["pieces": [[:], garment]]
                }
                let content = String(decoding: try! JSONSerialization.data(withJSONObject: garment), as: UTF8.self)
                let answer = Self.replies.isEmpty ? (Self.choice ?? content) : Self.replies.removeFirst()
                let data = try! JSONSerialization.data(withJSONObject: [
                    "model": "glm-4.1v-thinking-flash",
                    "choices": [["finish_reason": "stop", "message": ["content": answer]]]
                ])
                let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil,
                                               headerFields: Self.status == 429 ? ["Retry-After": "1"] : nil)!
                if Self.status == 429 { Self.rateLimitedAt = .now }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
            private static func body(of request: URLRequest) -> Data? {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return nil }
                stream.open()
                defer { stream.close() }
                var data = Data()
                let size = 64 * 1024
                let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
                defer { buffer.deallocate() }
                while stream.hasBytesAvailable {
                    let read = stream.read(buffer, maxLength: size)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                return data
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Capture.self]
        let session = URLSession(configuration: configuration)
        let client = CloudVisionClient(config: VisionConfig(enabled: true,
                                                            provider: "zhipu",
                                                            baseURL: "https://open.bigmodel.cn/api/paas/v4",
                                                            model: "glm-4v-flash",
                                                            apiKey: "sk-test"),
                                        session: session)
        let image = try XCTUnwrap(fakeCameraImage().jpegData(compressionQuality: 0.9))
        let garment = await client.recognizeSingle(imageData: image)
        XCTAssertEqual(garment?.styleType, "衬衫")
        XCTAssertEqual(Capture.lastURL?.absoluteString, "https://open.bigmodel.cn/api/paas/v4/chat/completions")
        let body = try XCTUnwrap(Capture.lastBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "glm-4v-flash")
        let messages = object["messages"] as? [[String: Any]]
        let content = messages?.first?["content"] as? [[String: Any]]
        let imageURL = content?.first(where: { $0["type"] as? String == "image_url" })?["image_url"] as? [String: String]
        XCTAssertTrue(imageURL?["url"]?.hasPrefix("data:image/jpeg;base64,") == true)

        Capture.wrapped = true
        defer { Capture.wrapped = false }
        func checkRequest(_ model: String, first: String = "text", prompt: String? = nil) throws {
            let data = try XCTUnwrap(Capture.lastBody)
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(root["model"] as? String, model)
            let messages = root["messages"] as? [[String: Any]]
            let parts = messages?.first?["content"] as? [[String: Any]]
            XCTAssertEqual(parts?.first?["type"] as? String, first)
            if let prompt { XCTAssertEqual(parts?.first?["text"] as? String, prompt) }
            XCTAssertEqual(Capture.seconds, 25)
        }
        _ = await client.recognizeLook(imageData: image)
        try checkRequest("glm-4.1v-thinking-flash",first:"image_url")
        Capture.requestCount = 0
        Capture.timeoutsLeft = 2
        Capture.replies = [#"{"season":"winter","slots":[{"style":"毛衣","layer":"mid","color":"白色"}]}"#]
        let fallback = await client.recognizeLook(imageData:image)
        XCTAssertEqual(Capture.requestCount,3)
        XCTAssertEqual(fallback?.season,"winter")
        XCTAssertEqual(fallback?.slots.first?.styleType,"毛衣")
        try checkRequest("glm-4v-flash",prompt:VisionPrompt.look)
        func fallbackLook() async -> RecognizedLook? {
            guard let primary = await client.initialLook(image) else { return nil }
            return await client.completeLook(primary,imageData:image)
        }
        _ = await client.recognizePhotoDelete(imageData: image)
        try checkRequest("glm-4v-flash")
        // 件数定夺用思考模型的拆件提示，不用计数提示。
        _ = await client.wardrobeCount(image, thinking: true)
        try checkRequest("glm-4.1v-thinking-flash", first: "image_url")
        XCTAssertTrue(String(decoding: Capture.lastBody ?? Data(), as: UTF8.self).contains("bbox_2d"))
        let unnamed = #"{"pieces":[{"layer":"bottom","color":"蓝色","bbox":[0,0,1,1]}]}"#
        let lower = #"{"slots":[{"style":"短裤","layer":"bottom","color":"黑色"}]}"#
        Capture.requestCount = 0
        Capture.replies = [unnamed, #"{"pieces":[{"style_type":"牛仔裤","bbox":[0,0,1000,1000]}]}"#]
        let filled = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(Capture.requestCount, 2)
        XCTAssertEqual(filled?.first?.styleType, "牛仔裤")
        try checkRequest("glm-4.1v-thinking-flash", first: "image_url")
        Capture.replies = [unnamed, "无结果"]
        let partial = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(Capture.requestCount, 4)
        XCTAssertEqual(partial?.first?.styleType, "")
        Capture.replies = [lower, #"{"slots":[{"style":"卫衣","layer":"outer","color":"白色"}]}"#]
        let complete = await fallbackLook()
        XCTAssertEqual(Capture.requestCount, 6)
        XCTAssertEqual(complete?.slots.map(\.layer), ["bottom", "mid"])
        XCTAssertEqual(complete?.possibleOmissions, false)
        try checkRequest("glm-4v-flash", prompt: VisionPrompt.missingUpper)
        Capture.replies = [lower, lower]
        let incomplete = await fallbackLook()
        XCTAssertEqual(incomplete?.slots.count, 1)
        XCTAssertEqual(incomplete?.possibleOmissions, true)
        XCTAssertEqual(Capture.requestCount, 8)
        Capture.replies = [unnamed]
        _ = await client.recognizePhotoDelete(imageData: image)
        XCTAssertEqual(Capture.requestCount, 9)
        Capture.replies = [#"{"pieces":[{"color":"白色","layer":"inner"}]}"#]
        let unlocated = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(unlocated?.first?.styleType, "")
        XCTAssertEqual(Capture.requestCount, 10)
        Capture.replies = [#"{"slots":[{"style":"短裤","layer":"bottom","color":"黑色"},{"style":"短袖上衣","layer":"上装","color":"白色"}]}"#]
        let pending = await fallbackLook()
        XCTAssertEqual(pending?.slots.map(\.layer), ["bottom",""])
        XCTAssertEqual(pending?.possibleOmissions, false)
        XCTAssertEqual(Capture.requestCount, 11)
        let open = #"{"slots":[{"layer":"mid","style":"开衫","color":"灰色"}]}"#
        let inner = #"{"slots":[{"layer":"inner","style":"T恤","color":"白色"}]}"#
        Capture.requestCount = 0
        Capture.replies = [open, inner]
        let layered = await fallbackLook()
        XCTAssertEqual(layered?.slots.map(\.styleType), ["开衫","T恤"])
        XCTAssertEqual(Capture.requestCount, 2)
        try checkRequest("glm-4v-flash", prompt: VisionPrompt.missingInner)
        let pair = #"[{"style":"衬衫","bbox_2d":[0,0,400,900]},{"style":"裤子","bbox_2d":[500,0,950,900]}]"#
        Capture.requestCount = 0
        Capture.replies = [pair + " [0,0,400,900] " + pair + " " + pair]
        let repeated = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(repeated?.map(\.sourceCount), [2, 2])
        XCTAssertEqual(Capture.requestCount, 1)
        // 皮鞋对象缺少左花括号，只剩孤立框，重问仍少一件时保留漏件提示。
        let missingBrace = #""style_type":"皮鞋","color_name":"黑色","layer":"shoes","bbox_2d":[700,0,950,400]}"#
        let separate = pair.dropFirst().dropLast().replacingOccurrences(of: "},{", with: "}\n{")
        for first in [pair, separate] {
            Capture.requestCount = 0
            Capture.replies = [first + "\n" + missingBrace, pair]
            let damaged = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(damaged?.map(\.sourceCount), [3, 3])
            XCTAssertEqual(Capture.requestCount, 2)
        }
        let damagedArray = String(pair.dropLast()) + "," + missingBrace + "]"
        for first in [damagedArray, "```json\n" + damagedArray + "\n```"] {
            Capture.requestCount = 0
            Capture.replies = [first, pair]
            let repaired = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(repaired?.map(\.sourceCount), [3, 3])
            XCTAssertEqual(Capture.requestCount, 2)
        }
        // 坐标先出现，且同一件衣物只能抵掉一个坐标。
        let listed = "[[0,0,400,900],[500,0,950,900]"
        for extra in ["", ",[700,0,950,400]", ",[0,0,400,900]"] {
            Capture.requestCount = 0
            Capture.replies = [listed + extra + "]\n" + pair, pair]
            let parsed = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(parsed?.map(\.sourceCount), extra.isEmpty ? [2, 2] : [3, 3])
            XCTAssertEqual(Capture.requestCount, extra.isEmpty ? 1 : 2)
        }
        // 不靠额外噪声触发重问。两个有效容器，以及一个数组里的完整周期，都应只计一组。
        Capture.requestCount = 0
        Capture.replies = [pair + "\n" + pair]
        let repeatedContainers = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(repeatedContainers?.map(\.sourceCount), [2, 2])
        XCTAssertEqual(Capture.requestCount, 1)

        let trio = #"{"style":"直筒裤","bbox_2d":[0,57,583,637]},{"style":"休闲鞋","bbox_2d":[158,640,786,957]},{"style":"手提包","bbox_2d":[593,176,986,528]}"#
        for first in ["", #"[{"style":"衬衫"},{}]"#] {
            Capture.requestCount = 0
            Capture.replies = [first, "[\(trio),\(trio)]"]
            let retryGroup = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(retryGroup?.map(\.sourceCount), [3, 3, 3])
            XCTAssertEqual(Capture.requestCount, 2)
        }
        let narrower = trio.replacingOccurrences(of: "786,957", with: "674,957")
        Capture.requestCount = 0
        Capture.replies = ["[\(narrower),\(trio),\(trio)]"]
        let repeatedRows = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(repeatedRows?.map(\.styleType), ["直筒裤", "休闲鞋", "手提包"])
        XCTAssertEqual(repeatedRows?.map(\.sourceCount), [3, 3, 3])
        XCTAssertEqual(Capture.requestCount, 1)

        let twins = #"[{"style":"衬衫","color":"白色","bbox_2d":[0,0,400,900]},{"style":"衬衫","color":"白色","bbox_2d":[500,0,950,900]}]"#
        Capture.replies = [twins]
        let distinct = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(distinct?.map(\.sourceCount), [2, 2])

        let five = #"[{"style":"衬衫"},{"style":"鞋"},{"color":"蓝色","bbox_2d":[0,0,300,300]},{"layer":"bag","bbox_2d":[600,600,800,800]},{}]"#
        Capture.replies = [five, "[\(trio)]"]
        let shorter = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(shorter?.map(\.sourceCount), [5, 5, 5])
        let shirt = #"{"style":"衬衫","bbox_2d":[0,0,400,900]}"#
        let overlap = shirt.replacingOccurrences(of: "400,900", with: "390,900")
        Capture.replies = ["[\(shirt),\(overlap),{}]", "[\(shirt)]"]
        let collapsed = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(collapsed?.map(\.sourceCount), [3, 3])
        Capture.requestCount = 0
        Capture.replies = ["[\(shirt),\(overlap)]"]
        let nearCopies = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(nearCopies?.count, 2)
        XCTAssertEqual(RecognizedPiece.hasLikelyDuplicate(nearCopies ?? []), true)
        XCTAssertEqual(RecognizedPiece.hasLikelyDuplicate(distinct ?? []), false)
        XCTAssertEqual(Capture.requestCount, 1)

        let brokenShoe = #"{"style":"皮鞋,"bbox_2d":[0,900,500,990]}"#
        Capture.replies = [pair + "\n" + brokenShoe, pair]
        let repairedPair = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(repairedPair?.map(\.sourceCount), [3, 3])
        let ordered = trio.components(separatedBy: "},{")
        for length in [7, 8, 13, 14] {
            let sequence = (0..<length).map { ordered[$0 % 3].trimmingCharacters(in: CharacterSet(charactersIn: "{}")) }
            let cut = "[{" + sequence.joined(separator: "},{") + "},"
            Capture.replies = [cut, "[\(trio)]"]
            let recovered = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(recovered?.map(\.styleType), ["直筒裤", "休闲鞋", "手提包"])
        }

        Capture.replies = ["{}", "{}"]
        let emptySplit = await client.recognizeMulti(imageData: image)
        XCTAssertNil(emptySplit)
        XCTAssertEqual(client.lastFailureStage, .parse)
        Capture.replies = ["{}"]
        let emptyDelete = await client.recognizePhotoDelete(imageData: image)
        XCTAssertNil(emptyDelete)
        XCTAssertEqual(client.lastFailureStage, .validation)

        let damaged = #"{"pieces":[{"style":"衬衫","color":"白色","layer":"inner"},{}]}"#
        let better = #"{"pieces":[{"style":"mini skirt","color":"蓝色"},{"style":"sun hat","color":"白色"}]}"#
        for first in ["", "{broken", damaged, #"{"pieces":[{"layer":"inner"},{"layer":"bottom"}]}"#] {
            Capture.requestCount = 0
            Capture.replies = [first, better]
            let result = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(result?.map(\.styleType), ["短裙", "遮阳帽"])
            XCTAssertEqual(Capture.requestCount, 2)
        }
        for second in ["", damaged, unnamed] {
            Capture.requestCount = 0
            Capture.replies = [damaged, second]
            let kept = await client.recognizeMulti(imageData: image)
            XCTAssertEqual(kept?.map(\.styleType), ["衬衫"])
            XCTAssertEqual(kept?.first?.sourceCount, 2)
            XCTAssertEqual(Capture.requestCount, 2)
        }
        Capture.requestCount = 0
        Capture.replies = ["", unnamed]
        let retryDraft = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(retryDraft?.first?.styleType, "")
        XCTAssertEqual(Capture.requestCount, 2)

        Capture.requestCount = 0
        Capture.replies = [better]
        let photoForDisplay = await client.recognizePhotoDelete(imageData: image)
        XCTAssertEqual(photoForDisplay?.first?.styleType, "mini skirt")
        XCTAssertEqual(photoForDisplay?.first?.photoDisplayStyle, "短裙")
        XCTAssertEqual(Capture.requestCount, 1)
        Capture.replies = [""]
        let failedPhoto = await client.recognizePhotoDelete(imageData: image)
        XCTAssertNil(failedPhoto)
        XCTAssertEqual(Capture.requestCount, 2)
        Capture.timeout = true
        let timedOut = await client.recognizeMulti(imageData: image)
        XCTAssertNil(timedOut)
        XCTAssertEqual(client.lastFailureStage, .timeout)
        XCTAssertEqual(Capture.requestCount, 3)
        let isolated = client.forBatchPhoto()
        let invalid = await isolated.recognizeMulti(imageData: Data())
        XCTAssertNil(invalid)
        XCTAssertEqual(isolated.lastFailureStage, .parse)
        XCTAssertEqual(client.lastFailureStage, .timeout)
        let batch = try XCTUnwrap(PhotoDeleteBatch(images:[image],items:[],service:client))
        await batch.run()
        XCTAssertEqual(batch.states,[.failed(.timeout)])
        XCTAssertEqual(Capture.requestCount,5)
        Capture.timeout = false
        let otherImage = try XCTUnwrap(fakeCameraImage().jpegData(compressionQuality: 0.6))
        Capture.status = 429
        await batch.retry(0)
        XCTAssertEqual(batch.states, [.failed(.network)])
        XCTAssertEqual(client.lastFailureStage, .timeout)
        XCTAssertEqual(isolated.lastFailureStage, .parse)
        XCTAssertEqual(Capture.requestCount, 6, "限流不应走超时重试")
        XCTAssertTrue(batch.selectedIDs.isEmpty)
        Capture.status = 200
        // 检查请求发出时间，避免把响应耗时算作冷却。
        Capture.replies = [better]
        let otherPhoto = client.forBatchPhoto()
        let otherResult = await otherPhoto.recognizeMulti(imageData: otherImage)
        XCTAssertEqual(otherResult?.map(\.styleType), ["短裙", "遮阳帽"])
        XCTAssertEqual(Capture.requestCount, 7)
        let limitedAt = try XCTUnwrap(Capture.rateLimitedAt)
        let nextStart = try XCTUnwrap(Capture.lastStart)
        XCTAssertGreaterThanOrEqual(limitedAt.duration(to: nextStart), .seconds(1))
        Capture.choice = #"{"match":2}"#
        let confirmed = await client.confirmPhoto(jpeg: image, ids: ["a", "b"])
        XCTAssertEqual(confirmed, "b")
        try checkRequest("glm-4.1v-thinking-flash", first: "image_url")
        Capture.lastBody = nil
        let cancelled = Task { () -> String? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await client.confirmPhoto(jpeg: image, ids: ["a", "b"])
        }
        let choice = await cancelled.value
        XCTAssertNil(choice)
        XCTAssertNil(Capture.lastBody)
        Capture.status = 429
        let limited = await client.confirmPhoto(jpeg: image, ids: ["a", "b"])
        XCTAssertNil(limited)
        Capture.status = 200
        Capture.timeout = true
        let expired = await client.confirmPhoto(jpeg: image, ids: ["a", "b"])
        XCTAssertNil(expired)
        Capture.timeout = false
        Capture.choice = nil
        Capture.replies = [pair, "{}", "[]"]
        let total = await client.wardrobePieceCount(image)
        XCTAssertEqual(total, 2)
        try checkRequest("glm-4v-flash", prompt: VisionPrompt.count)
        let badCount = await client.wardrobePieceCount(image)
        let emptyCount = await client.wardrobePieceCount(image)
        XCTAssertNil(badCount)
        XCTAssertNil(emptyCount)
        for preset in VisionProviderPreset.all {
            let custom = CloudVisionClient(config: VisionConfig(enabled: true, provider: preset.id,
                baseURL: preset.baseURL, model: "custom", apiKey: "sk-test"), session: session)
            XCTAssertFalse(custom.usesPresetRouting)
            Capture.requestCount = 0
            Capture.replies = [""]
            _ = await custom.recognizeMulti(imageData: image)
            XCTAssertEqual(Capture.requestCount, 1)
            try checkRequest("custom", prompt: VisionPrompt.legacyMulti)
            Capture.replies = ["{}", "{}"]
            let emptyCustom = await custom.recognizeMulti(imageData: image)
            XCTAssertNil(emptyCustom)
            XCTAssertEqual(custom.lastFailureStage, .validation)
            let emptyPhoto = await custom.recognizePhotoDelete(imageData: image)
            XCTAssertNil(emptyPhoto)
            XCTAssertEqual(custom.lastFailureStage, .validation)
            _ = await custom.recognizeSingle(imageData: image)
            try checkRequest("custom", prompt: VisionPrompt.legacySingle)
            XCTAssertEqual(Capture.lastURL?.host, URL(string: preset.baseURL)?.host)
            Capture.lastBody = nil
            let skippedCount = await custom.wardrobePieceCount(image)
            XCTAssertNil(skippedCount)
            XCTAssertNil(Capture.lastBody)
            let skipped = await custom.confirmPhoto(jpeg: image, ids: ["a"])
            XCTAssertNil(skipped)
            XCTAssertNil(Capture.lastBody)
        }
        for preset in [VisionProviderPreset.bailian, .zhipu] {
            let model = preset.id == "zhipu" ? "glm-4.1v-thinking-flash" : "qwen-vl-plus"
            let other = CloudVisionClient(config: VisionConfig(enabled: true, provider: preset.id,
                baseURL: preset.baseURL, model: model, apiKey: "sk-test"), session: session)
            Capture.requestCount = 0
            Capture.replies = [lower, unnamed]
            let legacyLook = await other.recognizeLook(imageData: image)
            _ = await other.recognizeMulti(imageData: image)
            XCTAssertEqual(legacyLook?.possibleOmissions, false)
            XCTAssertEqual(Capture.requestCount, 2)
            for raw in [#"{"pieces":[{"style":"衬衫","layer":"inner","color_name":["白色"],"color_hex":["ffffff"]}]}"#,
                        #"{"pieces":[{"style":"衬衫","layer":"inner"}]}"#,
                        #"{{"pieces":[{"style":"衬衫","layer":"inner","color":"白色"}]}}"#] {
                Capture.choice = raw
                let single = await other.recognizeSingle(imageData:image)
                let multi = await other.recognizeMulti(imageData:image)
                let look = await other.recognizeLook(imageData:image)
                XCTAssertNil(single)
                XCTAssertNil(multi)
                XCTAssertNil(look)
            }
            for coat in [#"{"style":"大衣","layer":"outer","color":"黑色","bbox":[0,0,400,1000]}"#,
                         #"{"style":"大衣","layer":"上衣","color":"黑色","bbox":[0,0,0.4,1]}"#] {
                Capture.choice = #"[\#(coat),{"style":"牛仔裤","layer":"bottom","color":"黑色","bbox":[0.5,0,0.5,1]}]"#
                let response = await other.recognizePhotoDelete(imageData: image)
                XCTAssertEqual(response?.map(\.styleType), ["牛仔裤"])
                XCTAssertEqual(response?.first?.sourceCount, 0)
                try checkRequest(model, prompt: VisionPrompt.legacyMulti)
            }
        }
        Capture.choice = #"[{"style":"","layer":"outer","color":"黑色"},{"style":"牛仔裤","layer":"outer","color":"黑色","bbox":[500,0,900,1000]}]"#
        let photo = await client.recognizePhotoDelete(imageData: image)
        let outfit = await client.recognizeLook(imageData: image)
        XCTAssertEqual(photo?.map(\.styleType), ["","牛仔裤"])
        XCTAssertEqual(outfit?.slots.map(\.styleType), ["","牛仔裤"])
        XCTAssertEqual(photo?.last?.sourceCount, 2)
        XCTAssertTrue(photo?.allSatisfy { !$0.needsLayerConfirmation } == true)
        XCTAssertEqual(photo?.last?.layers, ["bottom"])
        XCTAssertEqual(outfit?.slots.last?.needsLayerConfirmation, true)
        let split = await client.recognizeMulti(imageData: image)
        XCTAssertEqual(split?.last?.needsLayerConfirmation, true)
        Capture.choice = nil
        let pieces = await client.recognizeMulti(imageData: image)
        try checkRequest("glm-4.1v-thinking-flash", first: "image_url")
        let single = await client.recognizeSingle(imageData: image)
        XCTAssertEqual(pieces?.count, 1)
        XCTAssertEqual(single?.styleType, "衬衫")
        XCTAssertEqual(single?.layers, pieces?.first?.layers)
        XCTAssertEqual(single?.colorName, pieces?.first?.colorName)
        let book = try makeBook()
        book.ingest.serviceOverride = client
        await book.ingest.prepare([], camera: try XCTUnwrap(UIImage(data: image)))
        XCTAssertEqual(book.ingest.mode, "quick")
        XCTAssertEqual(book.ingest.drafts.count, 1)
        let draft = try XCTUnwrap(book.ingest.drafts.first)
        XCTAssertFalse(draft.recognitionFailed)
        XCTAssertTrue(draft.pieces.isEmpty)
        XCTAssertNil(draft.item.bbox)
        XCTAssertTrue(book.ingest.canSave)

        Capture.wrapped = false
        Capture.echoKey = true
        let echoed = await client.recognizeSingle(imageData: image)
        XCTAssertNil(echoed, "回包包含密钥时整单丢弃")
        Capture.echoKey = false
    }

    // MARK: - 帮助

    @MainActor
    private func makeBook() throws -> Catalog {
        let root = URL.temporaryDirectory
            .appendingPathComponent("ootd-v221-" + UUID().uuidString.lowercased())
        let media = MediaStore(root: root)
        try media.prepare()
        return Catalog(store: try LocalStore.inMemory(media: media), media: media)
    }

    @MainActor
    private func fakeCameraImage() -> UIImage {
        let size = CGSize(width: 60, height: 80)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    @MainActor
    private func writeFakeLook(_ media: MediaStore) throws -> MediaPaths {
        let previewImage = try renderedJPEG(CGSize(width: 660, height: 880), quality: 0.82)
        let thumbImage = try renderedJPEG(CGSize(width: 240, height: 320), quality: 0.78)
        let originalImage = try renderedJPEG(CGSize(width: 1600, height: 2133), quality: 0.9)
        let original = try media.writeTempJPEG(originalImage, prefix: "look-original")
        let preview = try media.writeTempJPEG(previewImage, prefix: "look-preview")
        let thumb = try media.writeTempJPEG(thumbImage, prefix: "look-thumb")
        return MediaPaths(original: media.relativePath(for: original),
                          preview: media.relativePath(for: preview),
                          thumb: media.relativePath(for: thumb))
    }

    private func renderedJPEG(_ size: CGSize, quality: CGFloat) throws -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: quality) { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return try XCTUnwrap(data)
    }

    private func imageSize(at url: URL) throws -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppFailure.invalid
        }
        return CGSize(width: image.width, height: image.height)
    }

    private func requireImage(_ value: UIImage?) throws -> UIImage {
        try XCTUnwrap(value)
    }

    private func requireCG(_ image: UIImage) throws -> CGImage {
        try XCTUnwrap(image.cgImage)
    }
}
