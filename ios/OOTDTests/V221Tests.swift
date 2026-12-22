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
        XCTAssertEqual(ingest.missingFields, "请补填款式、功能层")
        ingest.drafts[0].slots[0].style_type = "衬衫"
        XCTAssertEqual(ingest.missingFields, "请补填功能层")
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
            static var timeout = false
            static var choice: String?
            static var replies = [String]()
            static var requestCount = 0
            static var seconds: TimeInterval = 0
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.requestCount += 1
                Self.lastURL = request.url
                Self.seconds = request.timeoutInterval
                if Self.timeout {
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
                let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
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
        try checkRequest("glm-4v-flash")
        _ = await client.recognizePhotoDelete(imageData: image)
        try checkRequest("glm-4v-flash")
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
        let complete = await client.recognizeLook(imageData: image)
        XCTAssertEqual(Capture.requestCount, 6)
        XCTAssertEqual(complete?.slots.map(\.layer), ["bottom", "mid"])
        XCTAssertEqual(complete?.possibleOmissions, false)
        try checkRequest("glm-4v-flash", prompt: VisionPrompt.missingUpper)
        Capture.replies = [lower, lower]
        let incomplete = await client.recognizeLook(imageData: image)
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
        let pending = await client.recognizeLook(imageData: image)
        XCTAssertEqual(pending?.slots.map(\.layer), ["bottom",""])
        XCTAssertEqual(pending?.possibleOmissions, false)
        XCTAssertEqual(Capture.requestCount, 11)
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
        for preset in VisionProviderPreset.all {
            let custom = CloudVisionClient(config: VisionConfig(enabled: true, provider: preset.id,
                baseURL: preset.baseURL, model: "custom", apiKey: "sk-test"), session: session)
            XCTAssertFalse(custom.usesPresetRouting)
            _ = await custom.recognizeMulti(imageData: image)
            try checkRequest("custom", prompt: VisionPrompt.legacyMulti)
            _ = await custom.recognizeSingle(imageData: image)
            try checkRequest("custom", prompt: VisionPrompt.legacySingle)
            XCTAssertEqual(Capture.lastURL?.host, URL(string: preset.baseURL)?.host)
            Capture.lastBody = nil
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
