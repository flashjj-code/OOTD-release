import AppIntents
import UIKit
import XCTest
@testable import OOTD

// V2.3 P2 AIScenarioTests（规格 3.5 / 附录 C / 附录 F）
//
// - 场景 A–G 全部走 `Intent.perform()`（未启用 3.5 的降级方案）；下一步入参只取上一步返回的 JSON。
// - 存储：内存库 + `AppStore.shared.injected`（`AIServiceProvider.app` 指向 `AppStore.shared`）。
// - C 场景主路径用内置合成 JPEG（白底/合照），不依赖私有真图；私有 testdata 只在环境变量/本地提供时运行，
//   缺失按 `XCTSkip("private testdata unavailable")` 跳过；仓库内不提交任何私图。
// - 场景 A–G 逐场景开关关闭：`testReadDisabledBlocksScenarioReadsButAllowsWrites` /
//   `testWriteDisabledBlocksScenarioWritesButAllowsReads`。
// - B2 分类失败（含超时）回退单件、真实失败/总超时清理：`testCDefaultClassifyFailureFallsBackToSingle` /
//   `testCRecognitionFailureAndTimeoutCleanup`。
// - 跨季 lookId：`testCrossSeasonLookIds`；重复快照冲突：`testSnapshotConflictRejectsWholeBatch`；
//   附录 C 缺省/边界/枚举/返回字段/错误码：`testAppendixC*`。

// MARK: - 场景夹具与辅助

/// C 场景用的可控假识别：分类、单件、整套、多件与各调用延迟都可注入（覆盖 B2 的失败/超时/回退分支）。
struct ScenarioVision: VisionService {
    static let defaultSingle = RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色",
                                                 colorHex: "#fbfaf7", layers: ["inner"])
    static let defaultLook = RecognizedLook(season: nil, slots: [
        RecognizedSlot(layer: "outer", styleType: "大衣", fit: "宽松", colorName: "黑色", colorHex: "#26262a"),
        RecognizedSlot(layer: "inner", styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7")
    ])
    static let defaultMulti: [RecognizedPiece] = [
        RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "宽松", colorName: "黑色",
                        colorHex: "#26262a", bbox: [0.05, 0.05, 0.30, 0.40]),
        RecognizedPiece(layers: ["inner"], styleType: "衬衫", fit: "常规", colorName: "白色",
                        colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.30, 0.40]),
        RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "常规", colorName: "牛仔蓝",
                        colorHex: "#5f82aa", bbox: [0.65, 0.05, 0.30, 0.40])
    ]

    var kind: ClassifyKind = .look
    var single: RecognizedGarment? = ScenarioVision.defaultSingle
    var look: RecognizedLook? = ScenarioVision.defaultLook
    var multi: [RecognizedPiece]? = ScenarioVision.defaultMulti
    var classifyDelay: Duration = .zero
    var singleDelay: Duration = .zero
    var lookDelay: Duration = .zero
    var multiDelay: Duration = .zero

    func classify(imageData: Data) async -> ClassifyKind {
        try? await Task.sleep(for: classifyDelay)
        return kind
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        try? await Task.sleep(for: singleDelay)
        return single
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        try? await Task.sleep(for: multiDelay)
        return multi
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        try? await Task.sleep(for: lookDelay)
        return look
    }

    func testConnection() async -> VisionTestResult { .unsupported }
}

@MainActor
private func coat(_ id: String) -> ItemDraft {
    ItemDraft(id: id, styleType: "大衣", fit: "宽松", layers: ["outer"], colorName: "黑色", colorHex: "#26262a",
              originalImagePath: MediaStore.originalRelativePath(id: id), previewImagePath: MediaStore.previewRelativePath(id: id),
              thumbImagePath: MediaStore.thumbRelativePath(id: id), cutoutStatus: "fallback")
}

/// 让 `AIServiceProvider` 走 `AppStore.shared.injected`（与生产单例路径一致），退出时恢复注入状态。
@MainActor
private func withSharedInjection(_ store: LocalStore, _ body: @MainActor () async throws -> Void) async throws {
    let shared = AppStore.shared
    let previousInjected = shared.injected
    shared.injected = store
    AIServiceProvider.app = shared
    defer {
        shared.injected = previousInjected
        AIServiceProvider.app = shared
    }
    try await body()
}

@MainActor
private func scenario(_ body: @MainActor (LocalStore, IntentFile) async throws -> Void) async throws {
    try await withAI { store, file in
        try await withSharedInjection(store) {
            switches(store)
            for id in ["A", "B"] {
                let item = try store.insertItem(coat(id))
                for path in [item.originalImagePath, item.previewImagePath, item.thumbImagePath] {
                    try file.data.write(to: store.media.url(for: path))
                }
            }
            for entry in ColorEngine.orderedPalette where entry.name != "黑色" {
                var draft = coat(entry.name)
                draft.layers = ["inner"]
                draft.colorName = entry.name
                draft.colorHex = entry.hex
                try store.insertItem(draft)
            }
            func slot(_ layer: String, _ mode: SlotOverride = .auto) -> SlotDraft {
                SlotDraft(id: UUID().uuidString, layer: layer, styleType: "大衣", fit: "宽松",
                          colorName: "黑色", colorHex: "#26262a", override: mode)
            }
            for season in seasons {
                let sets = [[slot("outer", .manual("A")), slot("outer")], [slot("outer")],
                            [slot("outer"), slot("bag")], [slot("bag")]]
                for (i, slots) in sets.enumerated() {
                    try store.insertLook(LookDraft(id: season + "-\(i)", season: season, coverImagePath: "",
                                                   previewImagePath: "", thumbImagePath: "", slots: slots))
                }
            }
            try await body(store, file)
        }
    }
}

@MainActor
private func checkPicture(_ id: String, preview: Bool = false) async throws {
    let bytes = try await imageBytes(kind: .garment, id: id, size: preview ? .preview : nil)
    XCTAssertTrue(bytes.data.starts(with: [0xff, 0xd8]))
    let image = try XCTUnwrap(UIImage(data: bytes.data)?.cgImage)
    XCTAssertLessThanOrEqual(max(image.width, image.height), preview ? 1200 : 320)
}

@MainActor
private func imageBytes(kind: ImageKindOption, id: String, size: ImageSizeOption? = nil) async throws -> IntentFile {
    var action = OOTDGetImageIntent()
    action.kind = kind
    action.id = id
    if let size { action.size = size }
    let result = try await action.perform()
    return try XCTUnwrap(result.value)
}

private func syntheticJPEG(width: CGFloat, height: CGFloat, quality: CGFloat = 0.92,
                           _ draw: (UIGraphicsImageRendererContext) -> Void) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        .jpegData(withCompressionQuality: quality, actions: draw)
}

/// 测试库的完整指纹（库字段 + 回收站 + 媒体文件）：用于断言被拒写时库与文件完全不变。
private struct StoreFingerprint: Equatable {
    var items: [String]
    var looks: [String]
    var trash: [String]
    var media: [String]
}

@MainActor
private func fingerprint(_ store: LocalStore) throws -> StoreFingerprint {
    StoreFingerprint(
        items: try store.aiItems().map {
            "\($0.id)|\($0.styleType)|\($0.colorName)|\($0.colorHex)|\($0.layers.joined(separator: ","))|\($0.fit)|\($0.originalImagePath)|\($0.previewImagePath)|\($0.thumbImagePath)|\($0.cutoutStatus)"
        },
        looks: try store.aiLooks().map {
            "\($0.id)|\($0.season)|" + $0.slots.map {
                "\($0.id):\($0.layer):\($0.styleType):\($0.colorName):\($0.overrideModeRaw):\($0.overrideItemId ?? "")"
            }.joined(separator: ",")
        },
        trash: try store.trashItems().map {
            "\($0.id)|\($0.deletedAt.timeIntervalSince1970)|\($0.autoPurgeAt.timeIntervalSince1970)|\($0.source)"
        },
        media: try mediaFiles(store)
    )
}

private func expectFields(_ object: AIObject, _ keys: Set<String>, _ label: String,
                          file: StaticString = #filePath, line: UInt = #line) {
    let missing = keys.subtracting(object.keys)
    XCTAssertTrue(missing.isEmpty, "\(label) 缺少字段：\(missing.sorted())", file: file, line: line)
}

/// 取 JPEG 解码后的一个像素 RGB（用于白底图「白底像素不被误裁/涂黑」断言）。
private func scenarioRGB(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    let sample = try XCTUnwrap(image.cropping(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)))
    var bytes = [UInt8](repeating: 0, count: 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                              bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                  CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return Array(bytes.prefix(3))
}

/// 私有 testdata 根目录：环境变量优先（`OOTD_PRIVATE_TESTDATA` → `OOTD_REAL_VISION_FIXTURES_DIR`），
/// 再回退到仓库内公开夹具 `RealVisionFixtures`。测试不在仓库里提交任何私图。
@MainActor
private func privateTestdataRoots() -> [URL] {
    let environment = ProcessInfo.processInfo.environment
    var roots = [URL]()
    for key in ["OOTD_PRIVATE_TESTDATA", "OOTD_REAL_VISION_FIXTURES_DIR"] {
        if let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            roots.append(URL(fileURLWithPath: value, isDirectory: true))
        }
    }
    roots.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("RealVisionFixtures", isDirectory: true))
    return roots
}

@MainActor
private func privateTestdataData(_ relativePaths: [String]) -> Data? {
    for root in privateTestdataRoots() {
        for relative in relativePaths {
            let url = root.appendingPathComponent(relative)
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
    }
    return nil
}

// MARK: - AIScenarioTests

final class AIScenarioTests: XCTestCase {
    @MainActor func testAWeather() async throws {
        try await scenario { _, _ in
            var rec = OOTDRecommendOutfitIntent()
            rec.season = .winter
            let outfits = try rows(response(await rec.perform().value), "outfits")
            XCTAssertEqual(outfits.compactMap { $0["lookId"] as? String }, ["winter-0", "winter-1", "winter-2"])
            let first = try XCTUnwrap(outfits.first)
            let id = try XCTUnwrap(first["lookId"] as? String)
            rec.limit = 1
            let one = try rows(response(await rec.perform().value), "outfits")
            XCTAssertEqual(one.count, 1)
            XCTAssertEqual(one.first?["lookId"] as? String, id)
            var detail = OOTDGetLookIntent()
            detail.lookId = id
            let result = try response(await detail.perform().value)
            let slots = try rows(XCTUnwrap(result["look"] as? AIObject), "slots")
            let items = try rows(first, "items")
            XCTAssertEqual(slots.count, items.count)
            XCTAssertEqual(slots.compactMap { $0["itemId"] as? String }, items.compactMap { $0["itemId"] as? String })
            let item = try XCTUnwrap(slots.first?["itemId"] as? String)
            try await checkPicture(item)
            try await checkPicture(item, preview: true)
            var list = OOTDListWardrobeIntent()
            list.layer = .outer
            let clothes = try rows(response(await list.perform().value), "items")
            XCTAssertTrue(clothes.allSatisfy { ($0["layers"] as? [String])?.contains("outer") == true })
            rec.tendency = .theme
            _ = try response(await rec.perform().value, error: "invalid_parameter")
            rec.themeColor = "unknown"
            let failure = try response(await rec.perform().value, error: "invalid_parameter")
            XCTAssertNotNil((failure["data"] as? AIObject)?["availableColorGroups"])
            rec.themeColor = try XCTUnwrap(clothes.first?["colorGroup"] as? String)
            let themed = try rows(response(await rec.perform().value), "outfits")
            XCTAssertEqual(themed.first?["lookId"] as? String, id)
        }
    }

    @MainActor func testBInspiration() async throws {
        try await scenario { _, file in
            let list = OOTDListLooksIntent()
            let before = try response(await list.perform().value)
            let total = try XCTUnwrap(before["total"] as? Int)
            XCTAssertEqual(total, 12)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            let saved = try response(await save.perform().value)
            XCTAssertGreaterThanOrEqual(try rows(saved, "slots").count, 2)
            var detail = OOTDGetLookIntent()
            detail.lookId = try XCTUnwrap(saved["lookId"] as? String)
            let result = try response(await detail.perform().value)
            XCTAssertEqual((result["look"] as? AIObject)?["season"] as? String, "winter")
            let after = try response(await list.perform().value)
            XCTAssertEqual(after["total"] as? Int, total + 1)
            // 显式 season 覆盖设置季度。
            var summer = OOTDSaveInspirationIntent()
            summer.image = file
            summer.season = .summer
            let savedSummer = try response(await summer.perform().value)
            detail.lookId = try XCTUnwrap(savedSummer["lookId"] as? String)
            let summerLook = try response(await detail.perform().value)
            XCTAssertEqual((summerLook["look"] as? AIObject)?["season"] as? String, "summer")
            let current = try response(await list.perform().value)
            XCTAssertEqual(current["total"] as? Int, total + 2)
        }
    }

    /// 附录 F B 失败路径：改动关 / 识图失败 / 单次超时 / 总超时都保持灵感总数不变且无临时文件残留。
    @MainActor func testBInspirationFailuresKeepTotalAndCleanTemporary() async throws {
        try await scenario { store, file in
            let list = OOTDListLooksIntent()
            let beforeData = try response(await list.perform().value)
            let total = try XCTUnwrap(beforeData["total"] as? Int)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            let mediaBefore = try mediaFiles(store)
            // 改动关 → write_disabled，total 不变，文件不变。
            switches(store, read: true, write: false)
            _ = try response(await save.perform().value, error: "write_disabled")
            let totalAfterDisabled = try response(await list.perform().value)["total"] as? Int
            XCTAssertEqual(totalAfterDisabled, total)
            XCTAssertEqual(try mediaFiles(store), mediaBefore)
            // 查看关不影响写开关：读被拒但写仍放行（写成功后恢复场景）。
            switches(store, read: false, write: true)
            let written = try response(await save.perform().value)
            XCTAssertNotNil(written["lookId"] as? String)
            _ = try response(await list.perform().value, error: "read_disabled")
            let nextTotal = total + 1
            switches(store, read: true, write: true)
            let totalAfterWrite = try response(await list.perform().value)["total"] as? Int
            XCTAssertEqual(totalAfterWrite, nextTotal)
            let mediaAfterWrite = try mediaFiles(store)
            // 识图失败（无服务 / Fixture 置 nil）→ vision_failed，total 不变、无临时文件。
            AIServiceProvider.vision = { _ in nil }
            _ = try response(await save.perform().value, error: "vision_failed")
            let totalAfterVisionNil = try response(await list.perform().value)["total"] as? Int
            XCTAssertEqual(totalAfterVisionNil, nextTotal)
            XCTAssertEqual(try mediaFiles(store), mediaAfterWrite)
            // 单次识别预算超时 → vision_failed「识别超时」，total 不变、无临时文件。
            AIServiceProvider.vision = { _ in ScenarioVision(lookDelay: .seconds(3)) }
            AIServiceProvider.callBudget = .milliseconds(20)
            let slow = try response(await save.perform().value, error: "vision_failed")
            XCTAssertEqual(slow["message"] as? String, "识别超时")
            let totalAfterCallTimeout = try response(await list.perform().value)["total"] as? Int
            XCTAssertEqual(totalAfterCallTimeout, nextTotal)
            XCTAssertEqual(try mediaFiles(store), mediaAfterWrite)
            // 总预算超时 → vision_failed「识别超时」，total 不变、无临时文件。
            AIServiceProvider.callBudget = .seconds(12)
            AIServiceProvider.totalBudget = .milliseconds(20)
            let totalSlow = try response(await save.perform().value, error: "vision_failed")
            XCTAssertEqual(totalSlow["message"] as? String, "识别超时")
            let totalAfterTotalTimeout = try response(await list.perform().value)["total"] as? Int
            XCTAssertEqual(totalAfterTotalTimeout, nextTotal)
            XCTAssertEqual(try mediaFiles(store), mediaAfterWrite)
            AIServiceProvider.totalBudget = .seconds(25)
        }
    }

    @MainActor func testCAdd() async throws {
        try await scenario { store, file in
            var list = OOTDListWardrobeIntent()
            list.query = "白色衬衫"
            let before = try response(await list.perform().value)
            let n = try XCTUnwrap(before["total"] as? Int)
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = false
            let single = try response(await add.perform().value)
            let id = try XCTUnwrap(rows(single, "items").first?["id"] as? String)
            let after = try response(await list.perform().value)
            XCTAssertEqual(after["total"] as? Int, n + 1)
            XCTAssertTrue(try rows(after, "items").contains { $0["id"] as? String == id })
            try await checkPicture(id)
            // 缺省 split + classify 为 look（有人物整套）→ 按单件存 1 件。
            add.split = nil
            let worn = try response(await add.perform().value)
            XCTAssertEqual(worn["count"] as? Int, 1)
            // layer / fit 只对单件生效。
            add.split = false
            add.layer = .shoes
            add.fit = "覆盖"
            let overridden = try response(await add.perform().value)
            let overriddenItem = try XCTUnwrap(rows(overridden, "items").first)
            XCTAssertEqual(overriddenItem["layers"] as? [String], ["shoes"])
            XCTAssertEqual(overriddenItem["fit"] as? String, "覆盖")
            XCTAssertNotNil(store.item(id: try XCTUnwrap(overriddenItem["id"] as? String)))
            // 显式 split=true 忽略 layer/fit，存 3 件。
            add.layer = .shoes
            add.fit = "覆盖"
            add.split = true
            try await self.checkGroup(add)
        }
    }

    @MainActor func testV24DuplicateTimeoutStillReturnsSavedItem() async throws {
        try await scenario { store, file in
            defer { AICaptureTestHooks.beforeDuplicateCheck = nil }
            AICaptureTestHooks.beforeDuplicateCheck = { try? await Task.sleep(for: .seconds(10)) }
            AIServiceProvider.vision = { _ in ScenarioVision() }
            let service = try AIServiceProvider.service(write: true)
            let before = store.wardrobeItems().count
            let (response, message) = try await service.saveWardrobeItem(file.data, split: false, fit: nil, layer: nil)
            XCTAssertEqual(store.wardrobeItems().count, before + 1)
            XCTAssertEqual(response["count"] as? Int, 1)
            XCTAssertNil(response["duplicates"])
            XCTAssertTrue(message.contains("没能检查是否重复"))
        }
    }

    @MainActor func testLayerHintsOnlyForSavedItems() async throws {
        try await scenario { _, file in
            var single = ScenarioVision.defaultSingle
            single.needsLayerConfirmation = true
            var multi = ScenarioVision.defaultMulti
            multi[0].bbox = []
            multi[0].needsLayerConfirmation = true
            multi[1].needsLayerConfirmation = true
            var look = ScenarioVision.defaultLook
            look.slots[0].colorName = ""
            look.slots[0].needsLayerConfirmation = true
            look.slots[1].needsLayerConfirmation = true
            let fixture = ScenarioVision(single:single, look:look, multi:multi)
            AIServiceProvider.vision = { _ in fixture }
            let service = try AIServiceProvider.service(write:true)
            let (_, one) = try await service.saveWardrobeItem(file.data, split:false, fit:nil, layer:nil)
            let (_, many) = try await service.saveWardrobeItem(file.data, split:true, fit:nil, layer:nil)
            let (_, outfit) = try await service.saveInspiration(file.data, season:nil)
            for text in [one, many, outfit] {
                XCTAssertTrue(text.contains("第1件衬衫"))
                XCTAssertFalse(text.contains("大衣"))
            }
            XCTAssertTrue(outfit.contains("跳过 1 件"))
        }
    }

    @MainActor func testFollowUpTimeoutSavesCompletePrimaryItemsAndWarns() async throws {
        final class DelayedReply: URLProtocol {
            static var first = ""
            static var firstModel: String?
            static var requests = [TimeInterval]()
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.requests.append(request.timeoutInterval)
                // 只交付首问。补问一直等到快捷指令的剩余时间耗尽。
                guard Self.requests.count == 1 else { return }
                let stream = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
                stream.open()
                defer { stream.close() }
                let body = try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
                Self.firstModel = body?["model"] as? String
                // 4.1V 首问在整个调用时限内无响应。
                guard Self.firstModel != "glm-4.1v-thinking-flash" || Self.first.contains("pieces") else { return }
                let data = try! JSONSerialization.data(withJSONObject: [
                    "choices": [["message": ["content": Self.first]]]
                ])
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
        try await scenario { store, file in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [DelayedReply.self]
            let session = URLSession(configuration: configuration)
            let preset = VisionProviderPreset.zhipu
            let config = VisionConfig(enabled: true, provider: preset.id, baseURL: preset.baseURL,
                                      model: preset.model, apiKey: "test-placeholder")
            let previous = AIServiceProvider.callBudget
            defer {
                session.invalidateAndCancel()
                AIServiceProvider.callBudget = previous
            }
            AIServiceProvider.callBudget = .seconds(2)
            AIServiceProvider.vision = { _ in CloudVisionClient(config: config, session: session) }
            let service = try AIServiceProvider.service(write: true)
            DelayedReply.first = #"{"slots":[{"style":"短裤","layer":"bottom","color":"黑色"}]}"#
            DelayedReply.requests = []
            let (look, notice) = try await service.saveInspiration(file.data, season: nil)
            let id = try XCTUnwrap(look["lookId"] as? String)
            XCTAssertEqual(DelayedReply.firstModel, "glm-4v-flash")
            XCTAssertEqual(store.look(id: id)?.slots.map(\.styleType), ["短裤"])
            XCTAssertTrue(notice.contains("可能有漏件"))
            XCTAssertEqual(DelayedReply.requests.count, 2)
            XCTAssertLessThanOrEqual(try XCTUnwrap(DelayedReply.requests.last), 2)

            DelayedReply.first = #"{"pieces":[{"style":"衬衫","layer":"inner","color":"白色","bbox":[0,0,0.5,1]},{"layer":"bottom","color":"蓝色","bbox":[0.5,0,0.5,1]}]}"#
            DelayedReply.requests = []
            let (items, warning) = try await service.saveWardrobeItem(file.data, split: true, fit: nil, layer: nil)
            XCTAssertEqual(items["count"] as? Int, 1)
            let itemID = try XCTUnwrap((items["items"] as? [AIObject])?.first?["id"] as? String)
            XCTAssertEqual(store.item(id: itemID)?.styleType, "衬衫")
            XCTAssertTrue(warning.contains("可能有漏件"))
            XCTAssertEqual(DelayedReply.requests.count, 2)
            XCTAssertLessThanOrEqual(try XCTUnwrap(DelayedReply.requests.last), 2)

            DelayedReply.first = #"{"pieces":[{"style":"短裙","layer":"bottom","color":"黑色","bbox":[0,0,0.5,1]},{}]}"#
            DelayedReply.requests = []
            let (partial, message) = try await service.saveWardrobeItem(file.data, split: true, fit: nil, layer: nil)
            XCTAssertEqual(partial["count"] as? Int, 1)
            XCTAssertTrue(message.contains("可能有漏件"))
            XCTAssertEqual(DelayedReply.requests.count, 2)
            XCTAssertLessThanOrEqual(try XCTUnwrap(DelayedReply.requests.last), 2)
        }
    }

    @MainActor func testDuplicateOutfitSavedOnlyOnce() async throws {
        try await scenario { store, file in
            let text = #"{"season":"summer","slots":[{"layer":"inner","style_type":"T恤","color_name":"白色"},{"layer":"bottom","style_type":"西裤","color_name":"黑色"}]}"#
            let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(text + "\n" + text, look: true))
            let look = try XCTUnwrap(sanitizeLook(raw))
            AIServiceProvider.vision = { _ in ScenarioVision(look: look) }
            let service = try AIServiceProvider.service(write: true)
            let (object, message) = try await service.saveInspiration(file.data, season: nil)
            let id = try XCTUnwrap(object["lookId"] as? String)
            XCTAssertEqual(store.look(id: id)?.slots.count, 2)
            XCTAssertFalse(message.contains("可能有漏件"))
            XCTAssertFalse(message.contains("跳过"))
        }
    }

    @MainActor func testInspirationSavesCompleteSlotsOnly() async throws {
        try await scenario { store, file in
            let partial = RecognizedSlot(layer: "bottom", styleType: "西裤", fit: "", colorName: "", colorHex: "")
            let complete = ScenarioVision.defaultLook.slots[0]
            AIServiceProvider.vision = { _ in ScenarioVision(look: RecognizedLook(season: nil, slots: [partial, complete])) }
            let service = try AIServiceProvider.service(write: true)
            let (object, message) = try await service.saveInspiration(file.data, season: nil)
            let id = try XCTUnwrap(object["lookId"] as? String)
            XCTAssertEqual(store.look(id: id)?.slots.count, 1)
            XCTAssertTrue(message.contains("跳过 1 件"))
            XCTAssertTrue(message.contains("App 内补充"))
            AIServiceProvider.vision = { _ in ScenarioVision(look: RecognizedLook(season: nil, slots: [partial])) }
            do {
                _ = try await service.saveInspiration(file.data, season: nil)
                XCTFail("全不完整必须失败")
            } catch {
                XCTAssertEqual((error as? AIFailure)?.code, "vision_failed")
            }
        }
    }

    /// B2 / 附录 F C：缺省 split 时 classify 返回 `.multi` → recognizeMulti 3 件 → 实存 3 件。
    /// P3 已合入 `ClassifyKind.multi`，原 `XCTSkip` 必须移除并直接跑通。
    @MainActor func testCDefaultMulti() async throws {
        try await scenario { _, file in
            AIServiceProvider.vision = { _ in IntentFixtureVision(kind: .multi) }
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            try await self.checkGroup(add)
        }
    }

    /// B2：显式 `split=true` 跳过 classify，直接 recognizeMulti 逐件裁切存 3 件；忽略 layer/fit。
    @MainActor func testCExplicitSplitStoresThree() async throws {
        try await scenario { _, file in
            AIServiceProvider.vision = { _ in ScenarioVision() }
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = true
            add.layer = .shoes
            add.fit = "覆盖"
            try await self.checkGroup(add)
        }
    }

    /// B2：缺省 split 时 classify 失败/超时 → 在剩余总预算内按单件处理（fallback recognizeSingle）。
    @MainActor func testCDefaultClassifyFailureFallsBackToSingle() async throws {
        try await scenario { store, file in
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            // classify 返回 unknown（分类失败）→ 单件。
            AIServiceProvider.vision = { _ in ScenarioVision(kind: .unknown) }
            let unknown = try response(await add.perform().value)
            XCTAssertEqual(unknown["count"] as? Int, 1)
            let unknownItem = try XCTUnwrap(rows(unknown, "items").first)
            XCTAssertEqual(unknownItem["styleType"] as? String, "衬衫")
            XCTAssertEqual(unknownItem["layers"] as? [String], ["inner"])
            XCTAssertNotNil(store.item(id: try XCTUnwrap(unknownItem["id"] as? String)))
            // classify 超时 → 剩余总预算内 fallback recognizeSingle（仍可用），按单件存 1 件。
            AIServiceProvider.vision = { _ in ScenarioVision(kind: .multi, classifyDelay: .seconds(3)) }
            AIServiceProvider.callBudget = .milliseconds(200)
            let fallback = try response(await add.perform().value)
            AIServiceProvider.callBudget = .seconds(12)
            XCTAssertEqual(fallback["count"] as? Int, 1)
            let item = try XCTUnwrap(rows(fallback, "items").first)
            XCTAssertEqual(item["styleType"] as? String, "衬衫")
            XCTAssertEqual(item["layers"] as? [String], ["inner"])
            XCTAssertNotNil(store.item(id: try XCTUnwrap(item["id"] as? String)))
            // classify 返回 look（有人物整套图）→ 按单件处理（与衣橱页「存单品」一致）。
            AIServiceProvider.vision = { _ in ScenarioVision(kind: .look) }
            let look = try response(await add.perform().value)
            XCTAssertEqual(look["count"] as? Int, 1)
        }
    }

    /// B2：真实识别失败（recognizeMulti/recognizeSingle 返回 nil）或总超时 → vision_failed 并清理（不落盘、不留临时文件）。
    @MainActor func testCRecognitionFailureAndTimeoutCleanup() async throws {
        try await scenario { store, file in
            let beforeIDs = try store.aiItems().map(\.id)
            let mediaBefore = try mediaFiles(store)
            func addIntent(_ split: Bool?) -> OOTDSaveWardrobeItemIntent {
                var add = OOTDSaveWardrobeItemIntent()
                add.image = file
                add.split = split
                return add
            }
            // 显式 split=true 但 recognizeMulti 返回 nil。
            AIServiceProvider.vision = { _ in ScenarioVision(multi: nil) }
            _ = try response(await addIntent(true).perform().value, error: "vision_failed")
            // split=false 但 recognizeSingle 返回 nil。
            AIServiceProvider.vision = { _ in ScenarioVision(single: nil) }
            _ = try response(await addIntent(false).perform().value, error: "vision_failed")
            // 缺省 classify=.multi 但 recognizeMulti 返回空数组。
            AIServiceProvider.vision = { _ in ScenarioVision(kind: .multi, multi: []) }
            _ = try response(await addIntent(nil).perform().value, error: "vision_failed")
            // 总预算超时 → vision_failed「识别超时」并清理。
            AIServiceProvider.vision = { _ in ScenarioVision(multiDelay: .seconds(3)) }
            AIServiceProvider.totalBudget = .milliseconds(20)
            let timedOut = try response(await addIntent(true).perform().value, error: "vision_failed")
            XCTAssertEqual(timedOut["message"] as? String, "识别超时")
            AIServiceProvider.totalBudget = .seconds(25)
            XCTAssertEqual(try store.aiItems().map(\.id), beforeIDs)
            XCTAssertEqual(try mediaFiles(store), mediaBefore)
        }
    }

    /// B2：单件属性不合法 → skipped(`invalid_garment`)；bbox 缺失/裁切失败 → skipped(`crop_failed`)；其余入库。
    @MainActor func testCPartialSkippedReasons() async throws {
        try await scenario { store, file in
            let before = try store.aiItems().count
            AIServiceProvider.vision = { _ in
                ScenarioVision(multi: [
                    RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "宽松", colorName: "黑色",
                                    colorHex: "#26262a", bbox: [0.05, 0.05, 0.30, 0.40]),
                    RecognizedPiece(layers: ["inner"], styleType: "", fit: "常规", colorName: "白色",
                                    colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.30, 0.40]),
                    RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "常规", colorName: "牛仔蓝",
                                    colorHex: "#5f82aa", bbox: [])
                ])
            }
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = true
            let result = try response(await add.perform().value)
            XCTAssertEqual(result["count"] as? Int, 1)
            XCTAssertEqual(try rows(result, "skipped").compactMap { $0["reason"] as? String },
                           ["invalid_garment", "crop_failed"])
            XCTAssertEqual(try store.aiItems().count, before + 1)
        }
    }

    /// P3 二审 `CaptureService` 新语义（A–G 保存失败场景）：
    /// - stage / insert 存储错误 → 整批回滚并映射 `storage_failed`（不回 `skipped`、不返回成功、无半批/残留文件）；
    /// - 内容问题（`invalid_garment` / `crop_failed`）仍按件进 `skipped`；全部内容失败才 `vision_failed`；
    /// - `AIFailure.map`：`AppFailure.storage` 与 `CaptureRollbackFailure` 均 → `storage_failed`（附录 C）。
    @MainActor func testCaptureStorageFaultRollsBackAndReportsStorageFailed() async throws {
        try await scenario { store, file in
            let beforeItems = try store.aiItems().map(\.id)
            let beforeLooks = try store.aiLooks().map(\.id)
            let beforeMedia = try mediaFiles(store)
            defer { AICaptureTestHooks.fault = nil }
            AIServiceProvider.vision = { _ in ScenarioVision() }
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = true
            // C 场景：多件 insert 存储错误（第 2 件）→ 已入库的第 1 件与媒体整批回滚 → storage_failed。
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .insert, index: 1)
            let multiInsert = try response(await add.perform().value, error: "storage_failed")
            XCTAssertNil(multiInsert["data"])
            XCTAssertEqual(try store.aiItems().map(\.id), beforeItems)
            XCTAssertEqual(try store.aiLooks().map(\.id), beforeLooks)
            XCTAssertEqual(try mediaFiles(store), beforeMedia)
            // C 场景：多件 stage 存储错误（第 3 件；前 2 件已插入）→ 整批回滚 → storage_failed。
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .stage, index: 2)
            _ = try response(await add.perform().value, error: "storage_failed")
            XCTAssertEqual(try store.aiItems().map(\.id), beforeItems)
            XCTAssertEqual(try mediaFiles(store), beforeMedia)
            // C 场景：单件 insert 存储错误 → storage_failed，无半件。
            var single = OOTDSaveWardrobeItemIntent()
            single.image = file
            single.split = false
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .insert, index: 0)
            _ = try response(await single.perform().value, error: "storage_failed")
            XCTAssertEqual(try store.aiItems().map(\.id), beforeItems)
            XCTAssertEqual(try mediaFiles(store), beforeMedia)
            // B 场景：存为灵感 insert 存储错误 → storage_failed，灵感总数与媒体不变（失败 total 不变）。
            var saveLook = OOTDSaveInspirationIntent()
            saveLook.image = file
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .insert, index: 0)
            _ = try response(await saveLook.perform().value, error: "storage_failed")
            XCTAssertEqual(try store.aiLooks().map(\.id), beforeLooks)
            XCTAssertEqual(try mediaFiles(store), beforeMedia)
            AICaptureTestHooks.fault = nil

            // 内容问题仍走 skipped：1 件合法 + 2 件内容失败 → 成功 1 件、skipped 原因保留、不报存储错。
            AIServiceProvider.vision = { _ in
                ScenarioVision(multi: [
                    RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "宽松", colorName: "黑色",
                                    colorHex: "#26262a", bbox: [0.05, 0.05, 0.30, 0.40]),
                    RecognizedPiece(layers: ["inner"], styleType: "", fit: "常规", colorName: "白色",
                                    colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.30, 0.40]),
                    RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "常规", colorName: "牛仔蓝",
                                    colorHex: "#5f82aa", bbox: [])
                ])
            }
            let partial = try response(await add.perform().value)
            XCTAssertEqual(partial["count"] as? Int, 1)
            XCTAssertEqual(try rows(partial, "skipped").compactMap { $0["reason"] as? String },
                           ["invalid_garment", "crop_failed"])
            XCTAssertEqual(try store.aiItems().count, beforeItems.count + 1)
            // 全部内容失败 → vision_failed（不是 storage_failed）。
            AIServiceProvider.vision = { _ in
                ScenarioVision(multi: [
                    RecognizedPiece(layers: ["inner"], styleType: "", fit: "常规", colorName: "白色",
                                    colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.30, 0.40])
                ])
            }
            _ = try response(await add.perform().value, error: "vision_failed")

            // 附录 C 错误码映射依据（AIContract.map）：存储/回滚失败一律 storage_failed；内容失败 vision_failed。
            XCTAssertEqual(AIFailure.map(AppFailure.storage).code, "storage_failed")
            XCTAssertEqual(AIFailure.map(CaptureRollbackFailure(residuals: ["delete_item"])).code, "storage_failed")
            XCTAssertEqual(AIFailure.map(AppFailure.conflict).code, "invalid_parameter")
            XCTAssertEqual(AIFailure.map(AppFailure.exists).code, "already_exists")
            XCTAssertEqual(AIFailure.map(AIFailure.vision).code, "vision_failed")
        }
    }

    /// C 白底主路径：内置合成白底 JPEG（不依赖私有 testdata，不 skip），单件入库后同 query 总数 +1。
    @MainActor func testCWhiteBackgroundSyntheticSingle() async throws {
        try await scenario { store, _ in
            let bytes = syntheticJPEG(width: 1200, height: 1600) { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1600))
                UIColor(red: 0.86, green: 0.82, blue: 0.74, alpha: 1).setFill()
                context.fill(CGRect(x: 400, y: 260, width: 400, height: 1080))
            }
            var list = OOTDListWardrobeIntent()
            list.query = "白色衬衫"
            let beforeData = try response(await list.perform().value)
            let before = try XCTUnwrap(beforeData["total"] as? Int)
            AIServiceProvider.vision = { _ in ScenarioVision() }
            var add = OOTDSaveWardrobeItemIntent()
            add.image = IntentFile(data: bytes, filename: "white-background.jpg", type: .jpeg)
            add.split = false
            let saved = try response(await add.perform().value)
            XCTAssertEqual(saved["count"] as? Int, 1)
            let id = try XCTUnwrap(rows(saved, "items").first?["id"] as? String)
            let afterData = try response(await list.perform().value)
            let after = try XCTUnwrap(afterData["total"] as? Int)
            XCTAssertEqual(after, before + 1)
            let item = try XCTUnwrap(store.item(id: id))
            XCTAssertEqual(item.styleType, "衬衫")
            XCTAssertEqual(item.layers, ["inner"])
            XCTAssertTrue(["pending", "done", "fallback"].contains(item.cutoutStatus))
            try await checkPicture(id)
            // 白底像素路径：合成白底图未被去边误裁/涂黑，预览四周留白仍为近白。
            let previewFile = try await imageBytes(kind: .garment, id: id, size: .preview)
            let preview = try XCTUnwrap(UIImage(data: previewFile.data)?.cgImage)
            XCTAssertGreaterThan(preview.width, 300)
            for (label, x, y) in [("左上", 8, 8),
                                  ("底部居中", preview.width / 2, preview.height - 9),
                                  ("右侧居中", preview.width - 9, preview.height / 2)] {
                let pixel = try scenarioRGB(preview, x: x, y: y)
                XCTAssertTrue(pixel.allSatisfy { $0 > 235 }, "白底 \(label) 应保持近白，实际 \(pixel)")
            }
        }
    }

    /// C 私有真图（白底 / `group/add_01.png`）：仅环境变量或本地/公开夹具可用时运行；
    /// 缺失按 `XCTSkip("private testdata unavailable")` 跳过，仓库不提交私图。
    @MainActor func testCPrivateTestdataWhenAvailable() async throws {
        let group = privateTestdataData(["group/add_01.png", "group/add_01.jpg"])
        let white = privateTestdataData(["white-bg.jpg", "white-bg.png", "白底.jpg", "白底.png",
                                         "wardrobe/上装_夏_白_01.jpg"])
        guard group != nil || white != nil else {
            throw XCTSkip("private testdata unavailable")
        }
        try await scenario { store, _ in
            if let group {
                AIServiceProvider.vision = { _ in ScenarioVision(kind: .multi) }
                var add = OOTDSaveWardrobeItemIntent()
                add.image = IntentFile(data: group, filename: "group_add_01.jpg", type: .jpeg)
                add.split = true
                try await self.checkGroup(add)
                // 缺省 + classify 返回 multi，同样 3 件。
                add.split = nil
                try await self.checkGroup(add)
            }
            if let white {
                AIServiceProvider.vision = { _ in ScenarioVision() }
                var add = OOTDSaveWardrobeItemIntent()
                add.image = IntentFile(data: white, filename: "white.jpg", type: .jpeg)
                add.split = false
                let saved = try response(await add.perform().value)
                XCTAssertEqual(saved["count"] as? Int, 1)
                let id = try XCTUnwrap(rows(saved, "items").first?["id"] as? String)
                XCTAssertNotNil(store.item(id: id))
            }
        }
    }

    @MainActor private func checkGroup(_ add: OOTDSaveWardrobeItemIntent) async throws {
        let beforeGroup = try response(await OOTDListWardrobeIntent().perform().value)
        let beforeTotal = try XCTUnwrap(beforeGroup["total"] as? Int)
        let group = try response(await add.perform().value)
        expectFields(group, ["items", "count", "skipped"], "saveWardrobeItem(multi)")
        XCTAssertEqual(group["count"] as? Int, 3)
        let saved = try rows(group, "items")
        XCTAssertEqual(saved.count, 3)
        let savedIDs = saved.compactMap { $0["id"] as? String }
        XCTAssertEqual(Set(savedIDs).count, 3, "多件入库 id 必须唯一")
        let skipped = try rows(group, "skipped")
        XCTAssertTrue(skipped.isEmpty)
        for skip in skipped { expectFields(skip, ["reason"], "saveWardrobeItem.skipped") }
        let afterGroup = try response(await OOTDListWardrobeIntent().perform().value)
        let afterTotal = try XCTUnwrap(afterGroup["total"] as? Int)
        XCTAssertEqual(afterTotal, beforeTotal + 3, "缺省/显式 split 多件必须实存 3 件")
        let all = try rows(response(await OOTDListWardrobeIntent().perform().value), "items")
        for item in saved {
            expectFields(item, ["id", "styleType", "colorName", "colorHex", "layers", "fit"], "saveWardrobeItem.item")
            let savedID = try XCTUnwrap(item["id"] as? String)
            XCTAssertTrue(all.contains { $0["id"] as? String == savedID })
            XCTAssertNotEqual(item["fit"] as? String, "覆盖")
            XCTAssertNotEqual(item["layers"] as? [String], ["shoes"])
            let layers = try XCTUnwrap(item["layers"] as? [String])
            XCTAssertFalse(layers.isEmpty)
            XCTAssertTrue(layers.allSatisfy { EngineLayers.all.contains($0) })
        }
    }

    @MainActor func testDCleanup() async throws {
        try await scenario { _, _ in _ = try await self.removeCoat() }
    }

    @MainActor private func removeCoat() async throws -> (AIObject, String) {
        var list = OOTDListWardrobeIntent()
        list.colorGroup = "黑色"
        list.limit = 1
        var items = [AIObject]()
        var total = 1
        while items.count < total {
            list.offset = items.count
            let page = try response(await list.perform().value)
            total = try XCTUnwrap(page["total"] as? Int)
            items.append(try XCTUnwrap(rows(page, "items").first))
        }
        let ids = items.compactMap { $0["id"] as? String }
        XCTAssertEqual(Set(ids).count, total)
        var similar = OOTDFindSimilarIntent()
        similar.itemIds = ids
        let results = try rows(response(await similar.perform().value), "results")
        let target = try XCTUnwrap(results.first { $0["id"] as? String == "A" })
        XCTAssertTrue(try rows(target, "similar").contains { $0["id"] as? String == "B" })
        let id = try XCTUnwrap(target["id"] as? String)
        try await checkPicture(id)
        let looks = try rows(response(await OOTDListLooksIntent().perform().value), "looks")
        let lookID = try XCTUnwrap(looks.first { $0["id"] as? String == "winter-0" }?["id"] as? String)
        var delete = OOTDDeleteWardrobeItemsIntent()
        for invalid in [[], [id, id], [id, "missing"]] {
            delete.itemIds = invalid
            _ = try response(await delete.perform().value, error: invalid.contains("missing") ? "not_found" : "invalid_parameter")
        }
        // 全有或全无：含不存在 id 时 A 必须仍在衣橱。
        let stillThere = try rows(response(await OOTDListWardrobeIntent().perform().value), "items")
        XCTAssertTrue(stillThere.contains { $0["id"] as? String == id })
        delete.itemIds = [id]
        let deleted = try response(await delete.perform().value)
        XCTAssertEqual(deleted["recycled"] as? [String], [id])
        XCTAssertEqual(deleted["count"] as? Int, 1)
        let trash = try rows(response(await OOTDListTrashIntent().perform().value), "items")
        XCTAssertEqual(trash.first?["daysLeft"] as? Int, 30)
        XCTAssertEqual(trash.first?["source"] as? String, "ai")
        XCTAssertEqual(trash.first?["id"] as? String, id)
        let remaining = try rows(response(await OOTDListWardrobeIntent().perform().value), "items")
        XCTAssertFalse(remaining.contains { $0["id"] as? String == id })
        try await checkAuto(lookID)
        return (try XCTUnwrap(items.first { $0["id"] as? String == id }), lookID)
    }

    @MainActor private func checkAuto(_ id: String) async throws {
        var detail = OOTDGetLookIntent()
        detail.lookId = id
        let result = try response(await detail.perform().value)
        let slots = try rows(XCTUnwrap(result["look"] as? AIObject), "slots")
        XCTAssertEqual(slots.first?["source"] as? String, "auto")
        XCTAssertNotEqual(slots.first?["status"] as? String, "manual")
    }

    @MainActor func testERestore() async throws {
        try await scenario { store, _ in
            let (old, lookID) = try await self.removeCoat()
            let trash = try rows(response(await OOTDListTrashIntent().perform().value), "items")
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = try XCTUnwrap(trash.first?["id"] as? String)
            let restored = try response(await restore.perform().value)
            XCTAssertEqual(restored["restoredId"] as? String, restore.id)
            var list = OOTDListWardrobeIntent()
            list.query = old["title"] as? String
            let items = try rows(response(await list.perform().value), "items")
            let current = try XCTUnwrap(items.first { $0["id"] as? String == restore.id })
            XCTAssertEqual(old as NSDictionary, current as NSDictionary)
            let empty = try rows(response(await OOTDListTrashIntent().perform().value), "items")
            XCTAssertTrue(empty.isEmpty)
            // 找回只恢复单品本身：灵感槽位仍是自动/缺失，手动指定不恢复。
            try await self.checkAuto(lookID)
            try store.deleteItems(ids: [restore.id], now: Date().addingTimeInterval(-31 * 86400))
            _ = try response(await restore.perform().value, error: "not_found")
            XCTAssertEqual(try store.trashCount(), 0)
        }
    }

    @MainActor func testTrashReadFailureNeverLooksEmpty() async throws {
        try await scenario { store, _ in
            try store.deleteItems(ids: ["A"])
            let before = try store.trashItems()
            let files = try mediaFiles(store)
            store.trashFetchFailureForTesting = AppFailure.storage
            let failed = try response(await OOTDListTrashIntent().perform().value, error: "storage_failed")
            XCTAssertNil(failed["data"])
            var delete = OOTDDeleteWardrobeItemsIntent()
            delete.itemIds = ["B"]
            _ = try response(await delete.perform().value, error: "storage_failed")
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = "A"
            _ = try response(await restore.perform().value, error: "storage_failed")
            store.trashFetchFailureForTesting = nil
            XCTAssertEqual(try store.trashItems(), before)
            XCTAssertNotNil(store.item(id: "B"))
            XCTAssertNil(store.item(id: "A"))
            XCTAssertEqual(try mediaFiles(store), files)
        }
    }

    /// B3/P1：同 id 已在回收站 → `LocalStore.deleteItems` 抛 `AppFailure.conflict`；
    /// Intent 侧按附录 C 错误码映射为 `invalid_parameter`（附录 C 无 conflict 码，`already_exists` 专用于找回）。
    @MainActor func testSnapshotConflictRejectsWholeBatch() async throws {
        try await scenario { store, _ in
            try store.deleteItems(ids: ["A"])
            let snapshot = try store.trashItems()
            var replacement = coat("A")
            replacement.styleType = "新款"
            try store.insertItem(replacement)
            let before = try store.aiItems()
            // 直接验证 LocalStore 抛 AppFailure.conflict；不覆盖旧快照。
            XCTAssertThrowsError(try store.deleteItems(ids: ["A"])) { error in
                XCTAssertEqual(error as? AppFailure, .conflict)
            }
            XCTAssertEqual(try store.trashItems(), snapshot)
            XCTAssertEqual(try store.aiItems(), before)
            var delete = OOTDDeleteWardrobeItemsIntent()
            delete.itemIds = ["B", "A"]
            let conflict = try response(await delete.perform().value, error: "invalid_parameter")
            XCTAssertEqual(conflict["message"] as? String, AppFailure.conflict.message)
            // 找回时原 id 已存在 → already_exists。
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = "A"
            _ = try response(await restore.perform().value, error: "already_exists")
            // 整批拒绝：B 仍在衣橱、回收站快照与衣橱内容未变。
            XCTAssertEqual(try store.trashItems(), snapshot)
            XCTAssertEqual(try store.aiItems(), before)
            XCTAssertNotNil(store.item(id: "B"))
        }
    }

    @MainActor func testFTrip() async throws {
        try await scenario { store, _ in
            // 场景里 A、B 共用一张照片，打包会按同一件合并。这里要看两件衣服，给 B 换一张不同的照片。
            let other = syntheticJPEG(width: 120, height: 160) { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
                UIColor.black.setFill()
                context.fill(CGRect(x: 30, y: 20, width: 60, height: 120))
            }
            let second = try XCTUnwrap(store.item(id: "B"))
            for path in [second.originalImagePath, second.previewImagePath, second.thumbImagePath] {
                try other.write(to: store.media.url(for: path))
            }
            var trip = OOTDPlanTripIntent()
            for nights in [0, 15] {
                trip.nights = nights
                _ = try response(await trip.perform().value, error: "invalid_parameter")
            }
            trip.nights = 3
            let automatic = try response(await trip.perform().value)
            let automaticCount = try XCTUnwrap((automatic["summary"] as? AIObject)?["lookCount"] as? Int)
            XCTAssertEqual(automaticCount, 3)
            XCTAssertLessThanOrEqual(automaticCount, trip.nights + 1)
            var list = OOTDListLooksIntent()
            list.season = .winter
            list.onlyComplete = true
            let complete = try rows(response(await list.perform().value), "looks").compactMap { $0["id"] as? String }
            XCTAssertEqual(complete.count, 2)
            for ids in [[], complete + complete, complete + ["x", "y", "z"], ["missing"]] {
                trip.lookIds = ids
                _ = try response(await trip.perform().value, error: ids == ["missing"] ? "not_found" : "invalid_parameter")
            }
            trip.lookIds = complete
            for mode: TripOption in [.minimal, .versatile] {
                trip.tendency = mode
                let data = try response(await trip.perform().value)
                XCTAssertEqual((data["summary"] as? AIObject)?["lookCount"] as? Int, 2)
                let ids = try rows(data, "groups").flatMap { try rows($0, "items") }.compactMap { $0["id"] as? String }
                XCTAssertEqual(Set(ids), Set(["A", "B"]))
            }
            list.onlyComplete = false
            let looks = try rows(response(await list.perform().value), "looks")
            let zero = try XCTUnwrap(looks.first { ($0["counts"] as? AIObject)?["hit"] as? Int == 0 }?["id"] as? String)
            trip.lookIds = complete + [zero]
            let skipped = try response(await trip.perform().value)
            XCTAssertEqual(skipped["skippedLookIds"] as? [String], [zero])
            XCTAssertEqual((skipped["summary"] as? AIObject)?["lookCount"] as? Int, 2)
            var wardrobe = OOTDListWardrobeIntent()
            wardrobe.limit = 1
            let colors = try rows(response(await wardrobe.perform().value), "colorGroups").compactMap { $0["group"] as? String }
            // 原衣橱除黑外只有内搭色。补一件本季未使用的外套，区分无效参数与合法空结果。
            var olive = coat("olive-outer")
            olive.colorName = "军绿色"
            olive.colorHex = "#6d7150"
            try store.insertItem(olive)
            let available = ["黑色", "军绿色"].sorted()
            let innerOnly = try XCTUnwrap(colors.first { !available.contains($0) })
            trip.tendency = .theme
            for invalid in [nil, "unknown", innerOnly] {
                trip.themeColor = invalid
                let error = try response(await trip.perform().value, error: "invalid_parameter")
                XCTAssertEqual((error["data"] as? AIObject)?["availableColorGroups"] as? [String], available)
            }
            trip.themeColor = try XCTUnwrap(colors.first { $0 == "黑色" })
            let black = try response(await trip.perform().value)
            XCTAssertFalse(try rows(black, "groups").isEmpty)
            trip.themeColor = try XCTUnwrap(available.first { $0 != "黑色" })
            let empty = try response(await trip.perform().value)
            XCTAssertEqual(empty["themeEmpty"] as? Bool, true)
            XCTAssertEqual((empty["summary"] as? AIObject)?["lookCount"] as? Int, 0)
            XCTAssertTrue(try rows(empty, "groups").isEmpty)
        }
    }

    @MainActor func testGMissing() async throws {
        try await scenario { _, _ in
            var list = OOTDListLooksIntent()
            list.onlyComplete = false
            let looks = try rows(response(await list.perform().value), "looks")
            let missing = try XCTUnwrap(looks.first { (($0["counts"] as? AIObject)?["miss"] as? Int ?? 0) > 0 })
            var detail = OOTDGetLookIntent()
            detail.lookId = try XCTUnwrap(missing["id"] as? String)
            let data = try response(await detail.perform().value)
            let slots = try rows(XCTUnwrap(data["look"] as? AIObject), "slots")
            let slot = try XCTUnwrap(slots.first { $0["status"] as? String == "miss" })
            for key in ["layer", "styleType", "colorName"] { XCTAssertNotNil(slot[key] as? String) }
            list.onlyComplete = true
            let complete = try rows(response(await list.perform().value), "looks")
            XCTAssertFalse(complete.contains { $0["id"] as? String == detail.lookId })
        }
    }

    // MARK: - 附录 F：每个场景的开关分支

    /// 查看关：A–G 里所有读调用返回 `read_disabled`（固定文案）；写调用仍可用（读写互不影响）。
    @MainActor func testReadDisabledBlocksScenarioReadsButAllowsWrites() async throws {
        try await scenario { store, file in
            switches(store, read: false, write: true)
            let readMessage = "AI 查看已关闭。请在 OOTD「设置 → AI 助手」里打开「允许 AI 查看」。"
            let reads: [(String, @MainActor () async throws -> String?)] = [
                ("A 推荐一套穿搭", { var i = OOTDRecommendOutfitIntent(); i.season = .winter; return try await i.perform().value }),
                ("A 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value }),
                ("A 查看衣橱", { var i = OOTDListWardrobeIntent(); i.layer = .outer; return try await i.perform().value }),
                ("B 查看灵感库", { try await OOTDListLooksIntent().perform().value }),
                ("B 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value }),
                ("C 查看衣橱", { var i = OOTDListWardrobeIntent(); i.query = "白色衬衫"; return try await i.perform().value }),
                ("D 查看衣橱", { var i = OOTDListWardrobeIntent(); i.colorGroup = "黑色"; i.limit = 1; return try await i.perform().value }),
                ("D 查看相似款", { var i = OOTDFindSimilarIntent(); i.itemIds = ["A"]; return try await i.perform().value }),
                ("D 查看最近删除", { try await OOTDListTrashIntent().perform().value }),
                ("D 查看灵感库", { try await OOTDListLooksIntent().perform().value }),
                ("D 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value }),
                ("E 查看最近删除", { try await OOTDListTrashIntent().perform().value }),
                ("E 查看衣橱", { var i = OOTDListWardrobeIntent(); i.query = "黑色大衣"; return try await i.perform().value }),
                ("E 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value }),
                ("F 出游带衣", { var i = OOTDPlanTripIntent(); i.nights = 3; return try await i.perform().value }),
                ("F 查看灵感库", { var i = OOTDListLooksIntent(); i.season = .winter; return try await i.perform().value }),
                ("F 查看衣橱", { var i = OOTDListWardrobeIntent(); i.limit = 1; return try await i.perform().value }),
                ("G 查看灵感库", { var i = OOTDListLooksIntent(); i.onlyComplete = false; return try await i.perform().value }),
                ("G 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value })
            ]
            for (label, run) in reads {
                let object = try response(try await run(), error: "read_disabled")
                XCTAssertEqual(object["message"] as? String, readMessage, label)
            }
            // 查看图片（A/C/D 场景）在查看关时也拒绝，错误为 `[read_disabled] 固定文案`。
            for (label, kind, id) in [("A 查看图片", ImageKindOption.garment, "A"),
                                      ("C 查看图片", ImageKindOption.garment, "A"),
                                      ("D 查看图片", ImageKindOption.garment, "A")] {
                do {
                    _ = try await imageBytes(kind: kind, id: id)
                    XCTFail("\(label) 应返回 read_disabled")
                } catch {
                    XCTAssertTrue(error.localizedDescription.hasPrefix("[read_disabled]"), "\(label): \(error.localizedDescription)")
                }
            }
            // 读开关关不影响写接口：B/C/D/E 写动作照常成功。
            var save = OOTDSaveInspirationIntent()
            save.image = file
            let savedWithReadOff = try response(await save.perform().value)
            XCTAssertNotNil(savedWithReadOff["lookId"] as? String)
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = false
            let addedWithReadOff = try response(await add.perform().value)
            XCTAssertEqual(addedWithReadOff["count"] as? Int, 1)
            var delete = OOTDDeleteWardrobeItemsIntent()
            delete.itemIds = ["A"]
            let deletedWithReadOff = try response(await delete.perform().value)
            XCTAssertEqual(deletedWithReadOff["recycled"] as? [String], ["A"])
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = "A"
            let restoredWithReadOff = try response(await restore.perform().value)
            XCTAssertEqual(restoredWithReadOff["restoredId"] as? String, "A")
            // 写完后再读仍受查看开关限制。
            _ = try response(await OOTDListLooksIntent().perform().value, error: "read_disabled")
        }
    }

    /// 改动关：B/C/D/E 里所有写调用返回 `write_disabled` 且库/文件不变；A–G 读调用仍成功（读写互不影响）。
    @MainActor func testWriteDisabledBlocksScenarioWritesButAllowsReads() async throws {
        try await scenario { store, file in
            switches(store, read: true, write: false)
            // 预置回收站一条（E 场景找回目标），再取指纹；之后所有被拒写都不得改动库与文件。
            try store.deleteItems(ids: ["B"])
            let before = try fingerprint(store)
            let reads: [(String, @MainActor () async throws -> String?)] = [
                ("A 推荐一套穿搭", { var i = OOTDRecommendOutfitIntent(); i.season = .winter; return try await i.perform().value }),
                ("A 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value }),
                ("B 查看灵感库", { try await OOTDListLooksIntent().perform().value }),
                ("B 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value }),
                ("C 查看衣橱", { var i = OOTDListWardrobeIntent(); i.query = "白色衬衫"; return try await i.perform().value }),
                ("D 查看衣橱", { var i = OOTDListWardrobeIntent(); i.colorGroup = "黑色"; i.limit = 1; return try await i.perform().value }),
                ("D 查看相似款", { var i = OOTDFindSimilarIntent(); i.itemIds = ["A"]; return try await i.perform().value }),
                ("D 查看最近删除", { try await OOTDListTrashIntent().perform().value }),
                ("E 查看最近删除", { try await OOTDListTrashIntent().perform().value }),
                ("E 查看衣橱", { var i = OOTDListWardrobeIntent(); i.query = "黑色大衣"; return try await i.perform().value }),
                ("F 出游带衣", { var i = OOTDPlanTripIntent(); i.nights = 3; return try await i.perform().value }),
                ("F 查看灵感库", { var i = OOTDListLooksIntent(); i.season = .winter; return try await i.perform().value }),
                ("G 查看灵感库", { var i = OOTDListLooksIntent(); i.onlyComplete = false; return try await i.perform().value }),
                ("G 查看灵感详情", { var i = OOTDGetLookIntent(); i.lookId = "winter-0"; return try await i.perform().value })
            ]
            for (label, run) in reads {
                _ = try response(try await run())
                XCTAssertFalse(label.isEmpty)
            }
            // 查看图片（A/C/D 读调用）在改动关时仍成功。
            let image = try await imageBytes(kind: .garment, id: "A")
            XCTAssertTrue(image.data.starts(with: [0xff, 0xd8]))
            // 写调用全部被拒。
            var save = OOTDSaveInspirationIntent()
            save.image = file
            _ = try response(await save.perform().value, error: "write_disabled")
            for split in [false, true, nil] as [Bool?] {
                var add = OOTDSaveWardrobeItemIntent()
                add.image = file
                add.split = split
                _ = try response(await add.perform().value, error: "write_disabled")
            }
            var delete = OOTDDeleteWardrobeItemsIntent()
            delete.itemIds = ["A"]
            _ = try response(await delete.perform().value, error: "write_disabled")
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = "B"
            _ = try response(await restore.perform().value, error: "write_disabled")
            // 库与媒体文件完全不变；读调用仍成功（写开关关不影响读）。
            XCTAssertEqual(try fingerprint(store), before)
            let trash = try rows(response(await OOTDListTrashIntent().perform().value), "items")
            XCTAssertEqual(trash.first?["id"] as? String, "B")
        }
    }

    // MARK: - 跨季 lookId / 重复快照冲突

    /// 跨季 lookId 行为（附录 C 口径）：
    /// - `查看灵感库` 按 `season` 过滤；`查看灵感详情` 只按 lookId 直取，跨季仍可读；
    /// - `出游带衣(season=X, lookIds)` 的候选池只含 X 季灵感，传入别季 lookId 视为不存在 → `not_found`（不截断）；
    /// - 显式 season=summer 时同一 id 可用；缺省 season 取设置季度（winter）。
    @MainActor func testCrossSeasonLookIds() async throws {
        try await scenario { _, _ in
            var summerList = OOTDListLooksIntent()
            summerList.season = .summer
            let summer = try rows(response(await summerList.perform().value), "looks")
            XCTAssertEqual(summer.count, 4)
            XCTAssertTrue(summer.allSatisfy { $0["season"] as? String == "summer" })
            // 注意 aiLooks() 按 createdAt 倒序：summer.first 是最后插入的 summer-3（仅 bag 槽，衣橱无包→零匹配会被 B5 跳过）；此处显式选有 outer 槽的 summer-0。
            let summerID = try XCTUnwrap(summer.first { $0["id"] as? String == "summer-0" }?["id"] as? String)
            XCTAssertTrue(summerID.hasPrefix("summer-"))
            // 查看灵感详情没有 season 参数：跨季 lookId 直取成功。
            var detail = OOTDGetLookIntent()
            detail.lookId = summerID
            let detailData = try response(await detail.perform().value)
            let full = try XCTUnwrap(detailData["look"] as? AIObject)
            XCTAssertEqual(full["season"] as? String, "summer")
            // 出游带衣 winter 池传 summer lookId → not_found。
            var trip = OOTDPlanTripIntent()
            trip.season = .winter
            trip.nights = 3
            trip.lookIds = [summerID]
            _ = try response(await trip.perform().value, error: "not_found")
            trip.lookIds = ["winter-0", summerID]
            _ = try response(await trip.perform().value, error: "not_found")
            // 显式 season=summer 时同一个 id 属于当季池 → ok。
            trip.season = .summer
            trip.lookIds = [summerID]
            let ok = try response(await trip.perform().value)
            XCTAssertEqual((ok["summary"] as? AIObject)?["lookCount"] as? Int, 1)
            XCTAssertFalse(try rows(ok, "groups").isEmpty)
            // B5：自选里的零匹配灵感（summer-3 仅 bag 槽，衣橱无包）允许成功返回但被可见跳过：lookCount 0、skippedLookIds 含该 id。
            trip.season = .summer
            trip.lookIds = ["summer-3"]
            let zero = try response(await trip.perform().value)
            XCTAssertEqual((zero["summary"] as? AIObject)?["lookCount"] as? Int, 0)
            XCTAssertEqual((zero["skippedLookIds"] as? [String]) ?? [], ["summer-3"])
            // 缺省 season = 设置季度 winter：别季 lookId 同样 not_found。
            trip.season = nil
            trip.lookIds = [summerID]
            _ = try response(await trip.perform().value, error: "not_found")
            // 查看灵感库缺省（无 season）返回全部季节。
            let all = try response(await OOTDListLooksIntent().perform().value)
            XCTAssertEqual(all["total"] as? Int, 12)
        }
    }

    // MARK: - 附录 C：缺省值 / 边界 / 枚举 / 自定义色系 / daysLeft

    @MainActor func testAppendixCDefaultsBoundsEnumsAndCustomColor() async throws {
        try await scenario { store, _ in
            // 追加 55 件 + 1 件自定义色 + 1 套含自定义色的 winter 灵感：衣橱 72 件、灵感 13 套。
            for i in 0..<55 {
                let id = "extra-\(i)"
                try store.insertItem(ItemDraft(id: id, styleType: "衬衫", fit: "常规", layers: ["inner"],
                                               colorName: "白色", colorHex: "#fbfaf7",
                                               originalImagePath: MediaStore.originalRelativePath(id: id),
                                               previewImagePath: MediaStore.previewRelativePath(id: id),
                                               thumbImagePath: MediaStore.thumbRelativePath(id: id)))
            }
            try store.insertItem(ItemDraft(id: "custom-1", styleType: "连衣裙", fit: "常规", layers: ["bottom"],
                                           colorName: "霓虹粉", colorHex: "#ff00ff",
                                           originalImagePath: MediaStore.originalRelativePath(id: "custom-1"),
                                           previewImagePath: MediaStore.previewRelativePath(id: "custom-1"),
                                           thumbImagePath: MediaStore.thumbRelativePath(id: "custom-1")))
            try store.insertLook(LookDraft(id: "winter-custom", season: "winter", coverImagePath: "",
                                           previewImagePath: "", thumbImagePath: "",
                                           slots: [SlotDraft(id: "custom-slot", layer: "bottom", styleType: "连衣裙",
                                                             fit: "常规", colorName: "霓虹粉", colorHex: "#ff00ff")]))

            // limit 缺省 50、上限 200；offset 缺省 0、负数 invalid、≥total 返回空数组。
            let defaultPage = try response(await OOTDListWardrobeIntent().perform().value)
            XCTAssertEqual(defaultPage["total"] as? Int, 72)
            XCTAssertEqual(try rows(defaultPage, "items").count, 50)
            var list = OOTDListWardrobeIntent()
            list.limit = 200
            let full = try response(await list.perform().value)
            XCTAssertEqual(try rows(full, "items").count, 72)
            list.limit = nil
            list.offset = 72
            let beyond = try response(await list.perform().value)
            XCTAssertTrue(try rows(beyond, "items").isEmpty)
            XCTAssertEqual(beyond["total"] as? Int, 72)
            for limit in [0, 201] {
                list.limit = limit
                _ = try response(await list.perform().value, error: "invalid_parameter")
            }
            list.limit = 200
            list.offset = -1
            _ = try response(await list.perform().value, error: "invalid_parameter")
            // colorGroup 一律用 ColorEngine.group 原值（含 custom:名称），与 colorGroups[].group 一致。
            var custom = OOTDListWardrobeIntent()
            custom.colorGroup = "custom:霓虹粉"
            let customPage = try response(await custom.perform().value)
            XCTAssertEqual(customPage["total"] as? Int, 1)
            let customItem = try XCTUnwrap(rows(customPage, "items").first)
            XCTAssertEqual(customItem["id"] as? String, "custom-1")
            XCTAssertEqual(customItem["colorGroup"] as? String, "custom:霓虹粉")
            let groups = try rows(customPage, "colorGroups").compactMap { $0["group"] as? String }
            XCTAssertTrue(groups.contains("custom:霓虹粉"))
            let groupSum = try rows(customPage, "colorGroups").reduce(0) { $0 + ($1["count"] as? Int ?? 0) }
            XCTAssertEqual(groupSum, 72)
            var blue = OOTDListWardrobeIntent()
            blue.colorGroup = "蓝色系"
            let bluePage = try response(await blue.perform().value)
            let blueItems = try rows(bluePage, "items")
            XCTAssertFalse(blueItems.isEmpty)
            XCTAssertTrue(blueItems.allSatisfy { $0["colorGroup"] as? String == "蓝色系" })

            // 查看灵感库：缺省全部季节；season 过滤；onlyComplete 只按 miss==0。
            let allLooks = try response(await OOTDListLooksIntent().perform().value)
            XCTAssertEqual(allLooks["total"] as? Int, 13)
            var summerList = OOTDListLooksIntent()
            summerList.season = .summer
            let summerResult = try response(await summerList.perform().value)
            XCTAssertEqual(summerResult["total"] as? Int, 4)
            var complete = OOTDListLooksIntent()
            complete.onlyComplete = true
            let completeLooks = try rows(response(await complete.perform().value), "looks")
            XCTAssertEqual(completeLooks.count, 7)
            XCTAssertTrue(completeLooks.allSatisfy { (($0["counts"] as? AIObject)?["miss"] as? Int ?? -1) == 0 })
            complete.onlyComplete = false
            let allCompleteResult = try response(await complete.perform().value)
            XCTAssertEqual(allCompleteResult["total"] as? Int, 13)

            // 推荐一套穿搭：season 缺省=设置季度 winter；limit 缺省 3、范围 1–5；theme 需 themeColor。
            let recDefault = try response(await OOTDRecommendOutfitIntent().perform().value)
            let recOutfits = try rows(recDefault, "outfits")
            XCTAssertEqual(recOutfits.count, 3)
            XCTAssertTrue(recOutfits.allSatisfy { ($0["season"] as? String) == "winter" })
            var rec = OOTDRecommendOutfitIntent()
            for limit in [0, 6] {
                rec.limit = limit
                _ = try response(await rec.perform().value, error: "invalid_parameter")
            }
            rec.limit = nil
            rec.tendency = .theme
            _ = try response(await rec.perform().value, error: "invalid_parameter")
            rec.themeColor = "白色系"
            let innerOnly = try response(await rec.perform().value, error: "invalid_parameter")
            XCTAssertEqual((innerOnly["data"] as? AIObject)?["availableColorGroups"] as? [String],
                           ["黑色", "custom:霓虹粉"].sorted())
            rec.themeColor = "custom:霓虹粉"
            rec.limit = 1
            let customOutfits = try rows(response(await rec.perform().value), "outfits")
            XCTAssertEqual(customOutfits.first?["lookId"] as? String, "winter-custom")
            rec.limit = nil

            // 出游带衣：nights 1–14；缺省 season=设置季度 winter；默认 tendency=minimal。
            var trip = OOTDPlanTripIntent()
            for nights in [0, 15] {
                trip.nights = nights
                _ = try response(await trip.perform().value, error: "invalid_parameter")
            }
            for nights in [1, 14] {
                trip.nights = nights
                let plan = try response(await trip.perform().value)
                let count = try XCTUnwrap((plan["summary"] as? AIObject)?["lookCount"] as? Int)
                XCTAssertLessThanOrEqual(count, nights + 1)
                XCTAssertGreaterThan(count, 0)
            }

            // 枚举取值与 C.1 一致：推荐只有 minimal/theme；出游有 minimal/versatile/theme。
            XCTAssertEqual(OutfitOption(rawValue: "minimal"), .minimal)
            XCTAssertEqual(OutfitOption(rawValue: "theme"), .theme)
            XCTAssertNil(OutfitOption(rawValue: "versatile"))
            XCTAssertEqual(TripOption(rawValue: "minimal"), .minimal)
            XCTAssertEqual(TripOption(rawValue: "versatile"), .versatile)
            XCTAssertEqual(TripOption(rawValue: "theme"), .theme)
            XCTAssertNil(TripOption(rawValue: "unknown"))
            XCTAssertNotNil(SeasonOption(rawValue: "summer"))
            XCTAssertNotNil(SeasonOption(rawValue: "spring_autumn"))
            XCTAssertNotNil(SeasonOption(rawValue: "winter"))
            XCTAssertNil(SeasonOption(rawValue: "autumn"))
            XCTAssertEqual(LayerOption(rawValue: "accessory"), .accessory)
            XCTAssertEqual(ImageKindOption(rawValue: "look"), .look)
            XCTAssertEqual(ImageSizeOption(rawValue: "preview"), .preview)

            // 非法字符串经 AIService 直调也必须 invalid_parameter（Intent 层 AppEnum 已是强类型）。
            let service = try AIServiceProvider.service(write: true)
            @MainActor func expectInvalid(_ label: String, _ work: @MainActor () throws -> Void) {
                do {
                    try work()
                    XCTFail("\(label) 应返回 invalid_parameter")
                } catch {
                    XCTAssertEqual((error as? AIFailure)?.code, "invalid_parameter", label)
                }
            }
            expectInvalid("listLooks season") { _ = try service.listLooks(season: "monsoon", onlyComplete: nil, limit: nil, offset: nil) }
            expectInvalid("recommend season") { _ = try service.recommendOutfit(season: "monsoon", limit: nil, tendency: nil, themeColor: nil) }
            expectInvalid("planTrip season") { _ = try service.planTrip(season: "monsoon", nights: 1, lookIds: nil, tendency: nil, themeColor: nil) }
            expectInvalid("listWardrobe layer") { _ = try service.listWardrobe(layer: "hat", colorGroup: nil, query: nil, limit: nil, offset: nil) }
            expectInvalid("recommend tendency") { _ = try service.recommendOutfit(season: nil, limit: nil, tendency: "versatile", themeColor: nil) }
            expectInvalid("planTrip tendency") { _ = try service.planTrip(season: nil, nights: 1, lookIds: nil, tendency: "bogus", themeColor: nil) }
            do {
                _ = try await service.saveInspiration(Data([0xff]), season: "monsoon")
                XCTFail("saveInspiration 非法 season 应 invalid_parameter")
            } catch {
                XCTAssertEqual((error as? AIFailure)?.code, "invalid_parameter")
            }
            do {
                _ = try await service.saveWardrobeItem(Data([0xff]), split: false, fit: nil, layer: "hat")
                XCTFail("saveWardrobeItem 非法 layer 应 invalid_parameter")
            } catch {
                XCTAssertEqual((error as? AIFailure)?.code, "invalid_parameter")
            }

            // daysLeft 向上取整：刚删 30、剩 1 小时 1、到期 0（纯值类型口径）。
            try store.deleteItems(ids: ["B"])
            let trashed = try XCTUnwrap(try store.trashItems().first { $0.id == "B" })
            XCTAssertEqual(trashed.daysLeft(), 30)
            var almostExpired = trashed
            almostExpired.autoPurgeAt = Date().addingTimeInterval(3600)
            XCTAssertEqual(almostExpired.daysLeft(now: Date()), 1)
            var expired = trashed
            expired.autoPurgeAt = Date()
            XCTAssertEqual(expired.daysLeft(now: Date()), 0)
        }
    }

    // MARK: - 附录 C：12 个接口的返回字段与错误码

    @MainActor func testAppendixCResponseFieldsAndErrors() async throws {
        try await scenario { store, file in
            // 查看衣橱
            var wardrobeIntent = OOTDListWardrobeIntent()
            wardrobeIntent.limit = 2
            let wardrobe = try response(await wardrobeIntent.perform().value)
            expectFields(wardrobe, ["items", "total", "colorGroups"], "listWardrobe")
            XCTAssertEqual(wardrobe["total"] as? Int, 16)
            let wardrobeItems = try rows(wardrobe, "items")
            XCTAssertEqual(wardrobeItems.count, 2)
            for item in wardrobeItems {
                expectFields(item, ["id", "title", "styleType", "colorName", "colorHex", "colorGroup", "layers", "fit"], "listWardrobe.item")
                XCTAssertEqual(item["title"] as? String, (item["colorName"] as? String ?? "") + (item["styleType"] as? String ?? ""))
            }
            let colorGroups = try rows(wardrobe, "colorGroups")
            XCTAssertFalse(colorGroups.isEmpty)
            var groupSum = 0
            for group in colorGroups {
                expectFields(group, ["group", "count"], "listWardrobe.colorGroups")
                groupSum += group["count"] as? Int ?? 0
            }
            XCTAssertEqual(groupSum, 16)

            // 查看灵感库
            let looks = try response(await OOTDListLooksIntent().perform().value)
            expectFields(looks, ["looks", "total"], "listLooks")
            XCTAssertEqual(looks["total"] as? Int, 12)
            let lookRows = try rows(looks, "looks")
            XCTAssertEqual(lookRows.count, 12)
            for look in lookRows {
                expectFields(look, ["id", "season", "counts", "slots"], "listLooks.look")
                let counts = try XCTUnwrap(look["counts"] as? AIObject)
                expectFields(counts, ["hit", "alt", "miss"], "listLooks.counts")
                let slots = try rows(look, "slots")
                let total = (counts["hit"] as? Int ?? 0) + (counts["alt"] as? Int ?? 0) + (counts["miss"] as? Int ?? 0)
                XCTAssertEqual(total, slots.count)
                for slot in slots { expectFields(slot, ["layer", "styleType", "colorName"], "listLooks.slot") }
            }

            // 查看灵感详情
            var detailIntent = OOTDGetLookIntent()
            detailIntent.lookId = "winter-0"
            let detailData = try response(await detailIntent.perform().value)
            expectFields(detailData, ["look"], "getLook")
            let fullLook = try XCTUnwrap(detailData["look"] as? AIObject)
            expectFields(fullLook, ["id", "season", "counts", "slots"], "getLook.look")
            let fullSlots = try rows(fullLook, "slots")
            XCTAssertEqual(fullSlots.count, 2)
            for slot in fullSlots {
                expectFields(slot, ["layer", "styleType", "colorName", "status", "source", "candidates"], "getLook.slot")
                XCTAssertTrue(["hit", "alt", "miss"].contains(slot["status"] as? String ?? ""))
                XCTAssertTrue(["auto", "manual"].contains(slot["source"] as? String ?? ""))
                for candidate in try rows(slot, "candidates") {
                    expectFields(candidate, ["id", "title", "status", "source"], "getLook.candidate")
                    XCTAssertTrue(["hit", "alt", "miss"].contains(candidate["status"] as? String ?? ""))
                    XCTAssertTrue(["auto", "alt", "manual"].contains(candidate["source"] as? String ?? ""))
                }
            }
            XCTAssertEqual(fullSlots.first?["source"] as? String, "manual")
            XCTAssertEqual(fullSlots.first?["itemId"] as? String, "A")

            // 推荐一套穿搭
            var rec = OOTDRecommendOutfitIntent()
            rec.season = .winter
            rec.limit = 2
            let recommendation = try response(await rec.perform().value)
            expectFields(recommendation, ["outfits"], "recommendOutfit")
            let outfits = try rows(recommendation, "outfits")
            XCTAssertEqual(outfits.count, 2)
            for outfit in outfits {
                expectFields(outfit, ["lookId", "season", "items", "missing", "explain"], "recommendOutfit.outfit")
                for item in try rows(outfit, "items") {
                    expectFields(item, ["slotLayer", "title", "status"], "recommendOutfit.item")
                }
            }

            // 出游带衣
            var trip = OOTDPlanTripIntent()
            trip.nights = 3
            let plan = try response(await trip.perform().value)
            expectFields(plan, ["summary", "groups", "skippedLookIds", "themeEmpty"], "planTrip")
            let summary = try XCTUnwrap(plan["summary"] as? AIObject)
            expectFields(summary, ["itemCount", "lookCount"], "planTrip.summary")
            for group in try rows(plan, "groups") {
                expectFields(group, ["group", "items"], "planTrip.group")
                for item in try rows(group, "items") {
                    expectFields(item, ["id", "title", "lookCount"], "planTrip.item")
                }
            }

            // 查看相似款
            var similar = OOTDFindSimilarIntent()
            similar.itemIds = ["A"]
            let found = try response(await similar.perform().value)
            expectFields(found, ["results"], "findSimilar")
            for result in try rows(found, "results") {
                expectFields(result, ["id", "title", "similar"], "findSimilar.result")
                for entry in try rows(result, "similar") {
                    expectFields(entry, ["id", "title"], "findSimilar.similar")
                }
            }

            // 存为灵感 / 存进衣橱
            var saveLook = OOTDSaveInspirationIntent()
            saveLook.image = file
            let savedLook = try response(await saveLook.perform().value)
            expectFields(savedLook, ["lookId", "slots"], "saveInspiration")
            for slot in try rows(savedLook, "slots") {
                expectFields(slot, ["layer", "styleType", "colorName"], "saveInspiration.slot")
            }
            var saveItem = OOTDSaveWardrobeItemIntent()
            saveItem.image = file
            saveItem.split = false
            let savedItems = try response(await saveItem.perform().value)
            expectFields(savedItems, ["items", "count", "skipped"], "saveWardrobeItem")
            XCTAssertEqual(savedItems["count"] as? Int, 1)
            let savedItemRows = try rows(savedItems, "items")
            XCTAssertEqual(savedItemRows.count, 1)
            for item in savedItemRows {
                expectFields(item, ["id", "styleType", "colorName", "colorHex", "layers", "fit"], "saveWardrobeItem.item")
            }
            XCTAssertTrue(try rows(savedItems, "skipped").isEmpty)
            let savedItemID = try XCTUnwrap(savedItemRows.first?["id"] as? String)

            // 查看图片：成功只返回 JPEG（无 JSON）；失败抛 `[错误码] 文案`。
            let image = try await imageBytes(kind: .garment, id: savedItemID)
            XCTAssertEqual(image.filename, "OOTD.jpg")
            XCTAssertTrue(image.data.starts(with: [0xff, 0xd8]))
            do {
                _ = try await imageBytes(kind: .look, id: "missing")
                XCTFail("缺失 look 图片应抛 not_found")
            } catch {
                XCTAssertEqual(error.localizedDescription, "[not_found] 找不到这张图")
            }
            let readService = try AIServiceProvider.service(write: false)
            XCTAssertThrowsError(try readService.image(kind: "other", id: "A", size: nil)) { error in
                XCTAssertEqual((error as? AIFailure)?.code, "invalid_parameter")
            }
            XCTAssertThrowsError(try readService.image(kind: "garment", id: "A", size: "original")) { error in
                XCTAssertEqual((error as? AIFailure)?.code, "invalid_parameter")
            }

            // 从衣橱移除 / 查看最近删除 / 找回单品
            var delete = OOTDDeleteWardrobeItemsIntent()
            delete.itemIds = ["A"]
            let removed = try response(await delete.perform().value)
            expectFields(removed, ["recycled", "count"], "deleteWardrobeItems")
            XCTAssertEqual(removed["recycled"] as? [String], ["A"])
            XCTAssertEqual(removed["count"] as? Int, 1)
            let trash = try response(await OOTDListTrashIntent().perform().value)
            expectFields(trash, ["items"], "listTrash")
            let trashRows = try rows(trash, "items")
            XCTAssertEqual(trashRows.count, 1)
            for item in trashRows {
                expectFields(item, ["id", "title", "deletedAt", "purgeAt", "daysLeft", "source"], "listTrash.item")
            }
            XCTAssertEqual(trashRows.first?["daysLeft"] as? Int, 30)
            XCTAssertEqual(trashRows.first?["source"] as? String, "ai")
            XCTAssertLessThan(try XCTUnwrap(trashRows.first?["deletedAt"] as? String),
                              try XCTUnwrap(trashRows.first?["purgeAt"] as? String))
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = "A"
            let restored = try response(await restore.perform().value)
            expectFields(restored, ["restoredId"], "restoreTrashItem")
            XCTAssertEqual(restored["restoredId"] as? String, "A")

            // 错误码矩阵（附录 C.1）：not_found / invalid_parameter / already_exists / storage_failed / vision_failed / read_disabled / write_disabled。
            var missingLook = OOTDGetLookIntent()
            missingLook.lookId = "missing"
            _ = try response(await missingLook.perform().value, error: "not_found")
            var emptySimilar = OOTDFindSimilarIntent()
            emptySimilar.itemIds = []
            _ = try response(await emptySimilar.perform().value, error: "invalid_parameter")
            emptySimilar.itemIds = ["A", "A"]
            _ = try response(await emptySimilar.perform().value, error: "invalid_parameter")
            emptySimilar.itemIds = ["A", "missing"]
            _ = try response(await emptySimilar.perform().value, error: "not_found")
            var badDelete = OOTDDeleteWardrobeItemsIntent()
            badDelete.itemIds = ["B", "missing"]
            _ = try response(await badDelete.perform().value, error: "not_found")
            XCTAssertNotNil(store.item(id: "B")) // 全有或全无
            badDelete.itemIds = []
            _ = try response(await badDelete.perform().value, error: "invalid_parameter")
            badDelete.itemIds = ["B", "B"]
            _ = try response(await badDelete.perform().value, error: "invalid_parameter")
            var missingRestore = OOTDRestoreTrashItemIntent()
            missingRestore.id = "missing"
            _ = try response(await missingRestore.perform().value, error: "not_found")
            // 原 id 已存在 → already_exists（用已找回的 A 再找一次：先软删→重建→找回）。
            try store.deleteItems(ids: ["B"])
            var replacement = coat("B")
            replacement.styleType = "新款"
            // 同 id 重建需先删旧? B 已在回收站，insertItem 会新建在用实体；随后 restore 应 already_exists。
            try store.insertItem(replacement)
            var restoreB = OOTDRestoreTrashItemIntent()
            restoreB.id = "B"
            _ = try response(await restoreB.perform().value, error: "already_exists")
        }
    }

    // MARK: - 首次写入与回退拒写

    /// 首次写到 `AppStore.shared.injected`（内存库视为持久）能成功；
    /// 持久库打不开退回内存库时，`resolve()` 先 `resolved()` 再判 `isPersistentStore`，读写都 `storage_failed`。
    @MainActor func testSharedInjectedStoreFirstWriteAndFallbackRefusal() async throws {
        try await scenario { store, file in
            let shared = AppStore.shared
            XCTAssertTrue(shared.injected === store)
            XCTAssertTrue(shared.resolved() === store)
            XCTAssertTrue(shared.isPersistentStore)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            let saved = try response(await save.perform().value)
            XCTAssertNotNil(saved["lookId"] as? String)
            XCTAssertEqual(store.allLooks().count, 13)

            // 回退库：resolved() 非 nil（内存兜底），但 isPersistentStore == false → 首次写/读都 storage_failed。
            let blockedRoot = URL.temporaryDirectory.appendingPathComponent("ootd-p2int-fallback-" + UUID().uuidString)
            let media = MediaStore(root: blockedRoot)
            try media.prepare()
            try FileManager.default.createDirectory(at: media.storeURL, withIntermediateDirectories: true)
            try Data([7]).write(to: media.storeURL.appendingPathComponent("marker"))
            let fallbackApp = AppStore(media: media)
            let fallbackStore = try XCTUnwrap(fallbackApp.resolved())
            XCTAssertTrue(fallbackApp.usingFallbackMemory)
            XCTAssertFalse(fallbackApp.isPersistentStore)
            switches(fallbackStore)
            AIServiceProvider.app = fallbackApp
            defer {
                AIServiceProvider.app = shared
                try? FileManager.default.removeItem(at: blockedRoot)
            }
            let mediaBefore = try mediaFiles(fallbackStore)
            _ = try response(await save.perform().value, error: "storage_failed")
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            _ = try response(await add.perform().value, error: "storage_failed")
            _ = try response(await OOTDListTrashIntent().perform().value, error: "storage_failed")
            XCTAssertEqual(try mediaFiles(fallbackStore), mediaBefore)
            XCTAssertTrue(fallbackStore.allLooks().isEmpty && fallbackStore.wardrobeItems().isEmpty)
            XCTAssertEqual(try fallbackStore.trashCount(), 0)
        }
    }

    /// 临时 SQLite 拒写：`openMedia` 失败 → 回退到临时目录 SQLite（`usingFallbackMemory == false` 但
    /// `isPersistentStore == false`，`resolved()` 非 nil）；读写均 `storage_failed`，注入真实内存库后恢复。
    @MainActor func testTemporarySQLiteFallbackStoreRejectsWrites() async throws {
        try await withAI { sandbox, file in
            switches(sandbox)
            let root = URL.temporaryDirectory.appendingPathComponent("ootd-p2int-temp-sqlite-" + UUID().uuidString)
            let blocked = URL.temporaryDirectory.appendingPathComponent("ootd-p2int-blocked-" + UUID().uuidString)
            try Data([42]).write(to: blocked)
            var attempted = false
            let app = AppStore(temporaryRoot: root) {
                attempted = true
                try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
                return MediaStore(root: blocked)
            }
            let previousApp = AIServiceProvider.app
            AIServiceProvider.app = app
            defer {
                AIServiceProvider.app = previousApp
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: blocked)
            }
            let temporary = try XCTUnwrap(app.resolved())
            XCTAssertTrue(attempted)
            XCTAssertEqual(temporary.media.root.path, root.standardizedFileURL.path)
            XCTAssertFalse(app.usingFallbackMemory)
            XCTAssertFalse(app.isPersistentStore, "临时目录 SQLite 不可作为 AI 写入目标")
            switches(temporary)
            let header = try Data(contentsOf: temporary.media.storeURL).prefix(16)
            XCTAssertEqual(Data(header), Data("SQLite format 3\0".utf8))
            let before = try mediaFiles(temporary)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            _ = try response(await save.perform().value, error: "storage_failed")
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = false
            _ = try response(await add.perform().value, error: "storage_failed")
            _ = try response(await OOTDListTrashIntent().perform().value, error: "storage_failed")
            XCTAssertEqual(try mediaFiles(temporary), before)
            let tempItemsEmpty = try temporary.aiItems().isEmpty
            let tempLooksEmpty = try temporary.aiLooks().isEmpty
            XCTAssertTrue(tempItemsEmpty && tempLooksEmpty)
            XCTAssertEqual(try temporary.trashCount(), 0)
            // 注入真实内存库后（视为持久）：写入恢复。
            app.injected = sandbox
            XCTAssertTrue(app.isPersistentStore)
            let saved = try response(await save.perform().value)
            XCTAssertNotNil(saved["lookId"] as? String)
            XCTAssertEqual(sandbox.allLooks().count, 1)
            app.injected = nil
            XCTAssertFalse(app.isPersistentStore)
            _ = try response(await save.perform().value, error: "storage_failed")
            XCTAssertEqual(try Data(contentsOf: blocked), Data([42]))
        }
    }
}
