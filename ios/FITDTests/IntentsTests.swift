import AppIntents
import UIKit
import XCTest
@testable import OOTD

// AcceptanceFixture 的 FixtureVision 为文件私有。接口夹具独立控制分类、失败与超时。
struct IntentFixtureVision: VisionService {
    var kind: ClassifyKind = .look
    var delay: Duration = .zero
    var partial = false
    func classify(imageData: Data) async -> ClassifyKind { kind }
    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        try? await Task.sleep(for: delay)
        return RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", layers: ["inner"])
    }
    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        try? await Task.sleep(for: delay)
        return RecognizedLook(season: nil, slots: ["outer", "inner"].map {
            RecognizedSlot(layer: $0, styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7")
        })
    }
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        ["outer", "inner", "bottom"].enumerated().map { i, layer in
            RecognizedPiece(layers: [layer], styleType: partial && i == 1 ? "" : "单品", fit: "常规",
                            colorName: "白色", colorHex: "#fbfaf7",
                            bbox: partial && i == 2 ? [] : [Double(i) / 3, 0, 0.3, 1])
        }
    }
    func testConnection() async -> VisionTestResult { .unsupported }
}

@MainActor
func withAI(_ body: @MainActor (LocalStore, IntentFile) async throws -> Void) async throws {
    let media = MediaStore(root: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    let previous = AIServiceProvider.app
    let vision = AIServiceProvider.vision
    defer {
        AIServiceProvider.app = previous
        AIServiceProvider.vision = vision
        AIServiceProvider.callBudget = .seconds(12)
        AIServiceProvider.totalBudget = .seconds(25)
        try? FileManager.default.removeItem(at: media.root)
    }
    let store = try LocalStore.inMemory(media: media)
    AIServiceProvider.app = AppStore(media: media)
    AIServiceProvider.app.injected = store
    AIServiceProvider.vision = { _ in IntentFixtureVision() }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let bounds = CGRect(x: 0, y: 0, width: 1500, height: 900)
    let bytes = UIGraphicsImageRenderer(size: bounds.size, format: format).jpegData(withCompressionQuality: 0.95) { context in
        UIColor.white.setFill()
        context.fill(bounds)
        UIColor.blue.setFill()
        context.fill(CGRect(x: 10, y: 10, width: 1480, height: 880))
    }
    try await body(store, IntentFile(data: bytes, filename: "fixture.jpg", type: .jpeg))
}

@MainActor
func switches(_ store: LocalStore, read: Bool = true, write: Bool = true) {
    var settings = store.settings()
    settings.aiReadEnabled = read
    settings.aiWriteEnabled = write
    settings.season = "winter"
    store.saveSettings(settings)
}

func response(_ value: String?, error: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> AIObject {
    let text = try XCTUnwrap(value)
    let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? AIObject)
    XCTAssertEqual(obj["apiVersion"] as? Int, 1, file: file, line: line)
    XCTAssertEqual(obj["ok"] as? Bool, error == nil, file: file, line: line)
    XCTAssertEqual(obj["error"] as? String, error, file: file, line: line)
    XCTAssertTrue((obj["intent"] as? String)?.hasPrefix("ootd.") == true)
    XCTAssertFalse(try XCTUnwrap(obj["message"] as? String).isEmpty)
    for forbidden in ["base64", "ImagePath", "Media/", "/9j/"] { XCTAssertFalse(text.contains(forbidden)) }
    if error != nil { return obj }
    return try XCTUnwrap(obj["data"] as? AIObject)
}

func rows(_ data: AIObject, _ key: String) throws -> [AIObject] { try XCTUnwrap(data[key] as? [AIObject]) }

@MainActor
func mediaFiles(_ store: LocalStore) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: store.media.mediaRoot.path).sorted()
}

final class IntentsTests: XCTestCase {
    @MainActor func testDefaultsAndIndependentSwitches() async throws {
        try await withAI { store, file in
            var save = OOTDSaveInspirationIntent()
            save.image = file
            _ = try response(await OOTDListWardrobeIntent().perform().value)
            let denied = try response(await save.perform().value, error: "write_disabled")
            XCTAssertEqual(denied["message"] as? String, "AI 改动已关闭。请在 FITD「设置 → AI 助手」里打开「允许 AI 改动」。")
            for read in [false, true] {
                for write in [false, true] {
                    switches(store, read: read, write: write)
                    let before = try mediaFiles(store)
                    let count = store.allLooks().count
                    let list = try response(await OOTDListWardrobeIntent().perform().value, error: read ? nil : "read_disabled")
                    if !read {
                        XCTAssertEqual(list["message"] as? String, "AI 查看已关闭。请在 FITD「设置 → AI 助手」里打开「允许 AI 查看」。")
                        _ = try response(await OOTDListLooksIntent().perform().value, error: "read_disabled")
                        _ = try response(await OOTDListTrashIntent().perform().value, error: "read_disabled")
                        _ = try response(await OOTDRecommendOutfitIntent().perform().value, error: "read_disabled")
                        var detail = OOTDGetLookIntent()
                        detail.lookId = "missing"
                        _ = try response(await detail.perform().value, error: "read_disabled")
                        var trip = OOTDPlanTripIntent()
                        trip.nights = 0
                        _ = try response(await trip.perform().value, error: "read_disabled")
                        var similar = OOTDFindSimilarIntent()
                        similar.itemIds = []
                        _ = try response(await similar.perform().value, error: "read_disabled")
                        var image = OOTDGetImageIntent()
                        image.kind = .look
                        image.id = "missing"
                        do { _ = try await image.perform(); XCTFail() }
                        catch { XCTAssertTrue(error.localizedDescription.hasPrefix("[read_disabled]")) }
                    }
                    _ = try response(await save.perform().value, error: write ? nil : "write_disabled")
                    XCTAssertEqual(store.allLooks().count, count + (write ? 1 : 0))
                    if !write {
                        var add = OOTDSaveWardrobeItemIntent()
                        add.image = file
                        _ = try response(await add.perform().value, error: "write_disabled")
                        var delete = OOTDDeleteWardrobeItemsIntent()
                        delete.itemIds = []
                        _ = try response(await delete.perform().value, error: "write_disabled")
                        var restore = OOTDRestoreTrashItemIntent()
                        restore.id = "missing"
                        _ = try response(await restore.perform().value, error: "write_disabled")
                        XCTAssertEqual(try mediaFiles(store), before)
                        XCTAssertTrue(store.wardrobeItems().isEmpty)
                        XCTAssertEqual(try store.trashCount(), 0)
                    }
                }
            }
        }
    }

    @MainActor func testVisionFailureTimeoutAndPartialCrop() async throws {
        try await withAI { store, file in
            switches(store)
            var look = OOTDSaveInspirationIntent()
            look.image = file
            var item = OOTDSaveWardrobeItemIntent()
            item.image = file
            item.split = false
            let before = try mediaFiles(store)
            AIServiceProvider.vision = { _ in nil }
            _ = try response(await look.perform().value, error: "vision_failed")
            _ = try response(await item.perform().value, error: "vision_failed")
            AIServiceProvider.vision = { _ in IntentFixtureVision(delay: .seconds(2)) }
            AIServiceProvider.callBudget = .milliseconds(10)
            let timeout = try response(await look.perform().value, error: "vision_failed")
            XCTAssertEqual(timeout["message"] as? String, "识别超时")
            AIServiceProvider.callBudget = .seconds(12)
            AIServiceProvider.totalBudget = .milliseconds(10)
            _ = try response(await item.perform().value, error: "vision_failed")
            XCTAssertEqual(try mediaFiles(store), before)
            XCTAssertTrue(store.allLooks().isEmpty && store.wardrobeItems().isEmpty)
            AIServiceProvider.totalBudget = .seconds(25)
            AIServiceProvider.vision = { _ in IntentFixtureVision(partial: true) }
            item.split = true
            let result = try response(await item.perform().value)
            XCTAssertEqual(result["count"] as? Int, 1)
            XCTAssertEqual(try rows(result, "skipped").compactMap { $0["reason"] as? String }, ["invalid_garment", "crop_failed"])
        }
    }

    @MainActor func testCatalogVisibilityAndBounds() async throws {
        try await withAI { store, file in
            switches(store)
            let book = Catalog(store: store, media: store.media)
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            let data = try response(await add.perform().value)
            let id = try XCTUnwrap(rows(data, "items").first?["id"] as? String)
            for _ in 0..<50 where !book.clothes.contains(where: { $0.id == id }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(book.clothes.contains { $0.id == id })
            try book.deleteItem(id)
            let list = try response(await OOTDListWardrobeIntent().perform().value)
            XCTAssertEqual(list["total"] as? Int, 0)
            var wardrobe = OOTDListWardrobeIntent()
            var looks = OOTDListLooksIntent()
            for n in [0, 201] {
                wardrobe.limit = n
                looks.limit = n
                _ = try response(await wardrobe.perform().value, error: "invalid_parameter")
                _ = try response(await looks.perform().value, error: "invalid_parameter")
            }
            wardrobe.limit = 200
            wardrobe.offset = -1
            _ = try response(await wardrobe.perform().value, error: "invalid_parameter")
            wardrobe.offset = Int.max
            _ = try response(await wardrobe.perform().value)
            var rec = OOTDRecommendOutfitIntent()
            for n in [0, 6] {
                rec.limit = n
                _ = try response(await rec.perform().value, error: "invalid_parameter")
            }
            var image = OOTDGetImageIntent()
            image.kind = .garment
            image.id = id
            do { _ = try await image.perform(); XCTFail() }
            catch { XCTAssertEqual(error.localizedDescription, "[not_found] 找不到这张图") }
        }
    }
}

private func contract(_ json: String?, _ action: String, _ keys: Set<String>,
                      file: StaticString = #filePath, line: UInt = #line) throws -> AIObject {
    let data = try response(json, file: file, line: line)
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(json).utf8)) as? AIObject)
    XCTAssertEqual(Set(envelope.keys), ["ok", "intent", "message", "apiVersion", "data"], file: file, line: line)
    XCTAssertEqual(envelope["intent"] as? String, "ootd." + action, file: file, line: line)
    XCTAssertEqual(Set(data.keys), keys, file: file, line: line)
    return data
}

private func firstRow(_ data: AIObject, _ name: String, _ fields: Set<String>,
                      file: StaticString = #filePath, line: UInt = #line) throws -> AIObject {
    let records = try rows(data, name)
    for record in records {
        XCTAssertTrue(fields.isSubset(of: record.keys), "\(name) 缺少 \(fields.subtracting(record.keys))", file: file, line: line)
    }
    return try XCTUnwrap(records.first, file: file, line: line)
}

extension IntentsTests {
    @MainActor func testWardrobeSimilarityTrashContracts() async throws {
        try await withAI { store, file in
            switches(store)
            var save = OOTDSaveWardrobeItemIntent()
            save.image = file
            save.split = false
            let fields: Set<String> = ["id", "styleType", "colorName", "colorHex", "layers", "fit"]
            let saved = try contract(await save.perform().value, "saveWardrobeItem", ["items", "count", "skipped", "duplicates"])
            XCTAssertEqual(saved["duplicates"] as? [[String: String]], [])
            XCTAssertEqual(saved["count"] as? Int, 1)
            XCTAssertTrue(try rows(saved, "skipped").isEmpty)
            let item = try firstRow(saved, "items", fields)
            let id = try XCTUnwrap(item["id"] as? String)
            XCTAssertEqual(item["layers"] as? [String], ["inner"])
            let second = try contract(await save.perform().value, "saveWardrobeItem", ["items", "count", "skipped", "duplicates"])
            let secondID = try XCTUnwrap(firstRow(second, "items", fields)["id"] as? String)
            XCTAssertEqual(second["duplicates"] as? [[String: String]], [["newId": secondID, "existingId": id]])
            let wardrobe = try contract(await OOTDListWardrobeIntent().perform().value, "listWardrobe",
                                        ["items", "total", "colorGroups"])
            XCTAssertEqual(wardrobe["total"] as? Int, 2)
            let listed = try firstRow(wardrobe, "items", fields.union(["title", "colorGroup"]))
            let group = try firstRow(wardrobe, "colorGroups", ["group", "count"])
            XCTAssertEqual(group["group"] as? String, listed["colorGroup"] as? String)
            XCTAssertEqual(group["count"] as? Int, 2)
            var similar = OOTDFindSimilarIntent()
            similar.itemIds = [id]
            let found = try contract(await similar.perform().value, "findSimilar", ["results"])
            let result = try firstRow(found, "results", ["id", "title", "similar"])
            XCTAssertEqual(result["id"] as? String, id)
            let match = try firstRow(result, "similar", ["id", "title"])
            XCTAssertEqual(match["id"] as? String, secondID)

            var delete = OOTDDeleteWardrobeItemsIntent()
            delete.itemIds = [id]
            let removed = try contract(await delete.perform().value, "deleteWardrobeItems", ["recycled", "count"])
            XCTAssertEqual(removed["recycled"] as? [String], [id])
            XCTAssertEqual(removed["count"] as? Int, 1)
            let trash = try contract(await OOTDListTrashIntent().perform().value, "listTrash", ["items"])
            let entry = try firstRow(trash, "items", ["id", "title", "deletedAt", "purgeAt", "daysLeft", "source"])
            XCTAssertEqual(entry["daysLeft"] as? Int, 30)
            XCTAssertEqual(entry["source"] as? String, "ai")
            XCTAssertLessThan(try XCTUnwrap(entry["deletedAt"] as? String), try XCTUnwrap(entry["purgeAt"] as? String))
            var restore = OOTDRestoreTrashItemIntent()
            restore.id = try XCTUnwrap(entry["id"] as? String)
            let restored = try contract(await restore.perform().value, "restoreTrashItem", ["restoredId"])
            XCTAssertEqual(restored["restoredId"] as? String, id)
        }
    }

    @MainActor func testLookRecommendationAndTripContracts() async throws {
        try await withAI { store, file in
            switches(store)
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            add.split = false
            let garment = try response(await add.perform().value)
            let itemID = try XCTUnwrap(rows(garment, "items").first?["id"] as? String)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            let saved = try contract(await save.perform().value, "saveInspiration", ["lookId", "slots", "duplicates"])
            XCTAssertEqual(saved["duplicates"] as? [[String: String]], [])
            let slotFields: Set<String> = ["layer", "styleType", "colorName"]
            _ = try firstRow(saved, "slots", slotFields)
            let id = try XCTUnwrap(saved["lookId"] as? String)
            let list = try contract(await OOTDListLooksIntent().perform().value, "listLooks", ["looks", "total"])
            XCTAssertEqual(list["total"] as? Int, 1)
            let look = try firstRow(list, "looks", ["id", "season", "counts", "slots"])
            XCTAssertEqual(look["id"] as? String, id)
            XCTAssertEqual(look["season"] as? String, "winter")
            XCTAssertEqual(look["counts"] as? [String: Int], ["hit": 1, "alt": 0, "miss": 1])
            _ = try firstRow(look, "slots", slotFields)
            var get = OOTDGetLookIntent()
            get.lookId = id
            let detail = try contract(await get.perform().value, "getLook", ["look"])
            let full = try XCTUnwrap(detail["look"] as? AIObject)
            XCTAssertEqual(Set(full.keys), ["id", "season", "counts", "slots"])
            _ = try firstRow(full, "slots", slotFields.union(["status", "source", "candidates"]))
            let matched = try XCTUnwrap(rows(full, "slots").first { $0["itemId"] as? String == itemID })
            let candidate = try firstRow(matched, "candidates", ["id", "title", "status", "source"])
            XCTAssertEqual(candidate["id"] as? String, itemID)
            let rec = try contract(await OOTDRecommendOutfitIntent().perform().value, "recommendOutfit", ["outfits"])
            let outfit = try firstRow(rec, "outfits", ["lookId", "season", "items", "missing", "explain"])
            XCTAssertEqual(outfit["lookId"] as? String, id)
            XCTAssertEqual(outfit["missing"] as? Int, 1)
            _ = try firstRow(outfit, "items", ["slotLayer", "title", "status"])
            XCTAssertEqual(try rows(outfit, "items").compactMap { $0["itemId"] as? String }, [itemID])
            var trip = OOTDPlanTripIntent()
            trip.nights = 1
            let plan = try contract(await trip.perform().value, "planTrip", ["summary", "groups", "skippedLookIds", "themeEmpty"])
            XCTAssertEqual(plan["summary"] as? [String: Int], ["itemCount": 1, "lookCount": 1])
            XCTAssertEqual(plan["skippedLookIds"] as? [String], [])
            XCTAssertEqual(plan["themeEmpty"] as? Bool, false)
            let group = try firstRow(plan, "groups", ["group", "items"])
            let packed = try firstRow(group, "items", ["id", "title", "lookCount"])
            XCTAssertEqual(packed["id"] as? String, itemID)
            XCTAssertEqual(packed["lookCount"] as? Int, 1)
        }
    }
}

private func rgb(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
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

extension IntentsTests {
    @MainActor func testImageReturnsWhiteBackedJPEGAtBothSizesWithoutChangingPNG() async throws {
        try await withAI { store, _ in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 800), format: format)
            let png = renderer.pngData { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 100, y: 50, width: 600, height: 300))
            }
            let item = try store.insertItem(ItemDraft(id: "cutout", styleType: "外套", fit: "常规", layers: ["outer"],
                                                      colorName: "红色", colorHex: "#ff0000", originalImagePath: "",
                                                      previewImagePath: "", thumbImagePath: ""))
            let path = try store.media.saveCutout(id: item.id, png: png)
            try store.setCutout(id: item.id, cutoutImagePath: path, status: "done")
            let before = try mediaFiles(store)
            var get = OOTDGetImageIntent()
            get.kind = .garment
            get.id = item.id
            for (size, edge) in [(ImageSizeOption.thumb, 320), (.preview, 1200)] {
                get.size = size
                let result = try await get.perform()
                let file: IntentFile = try XCTUnwrap(result.value)
                XCTAssertEqual(file.filename, "FITD.jpg")
                XCTAssertTrue(file.data.starts(with: [0xff, 0xd8, 0xff]))
                let image = try XCTUnwrap(UIImage(data: file.data)?.cgImage)
                XCTAssertEqual(image.width, edge)
                XCTAssertEqual(image.height, edge / 2)
                // 非对称红块位于左上角，下方和右侧都是透明区，可同时捕获翻转和黑底。
                let red = try rgb(image, x: image.width / 4, y: image.height / 4)
                XCTAssertGreaterThan(red[0], 230)
                XCTAssertLessThan(max(red[1], red[2]), 25)
                let bottom = try rgb(image, x: image.width / 4, y: image.height * 3 / 4)
                let right = try rgb(image, x: image.width * 3 / 4, y: image.height / 4)
                XCTAssertTrue((bottom + right).allSatisfy { $0 > 240 })
            }
            XCTAssertEqual(try Data(contentsOf: store.media.url(for: path)), png)
            XCTAssertEqual(try mediaFiles(store), before)
        }
    }

    @MainActor func testImageDefaultLookAndGarmentFallbackUseOnlyDerivedFiles() async throws {
        try await withAI { store, _ in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 800), format: format)
            let original = MediaStore.originalRelativePath(id: "source")
            let thumb = MediaStore.thumbRelativePath(id: "source")
            let preview = MediaStore.previewRelativePath(id: "source")
            for (path, color) in [(original, UIColor.red), (thumb, .green), (preview, .blue)] {
                let bytes = renderer.jpegData(withCompressionQuality: 1) { context in
                    color.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 1600, height: 800))
                }
                try bytes.write(to: store.media.url(for: path))
            }
            let item = try store.insertItem(ItemDraft(id: "source", styleType: "衬衫", fit: "常规", layers: ["inner"],
                                                      colorName: "白色", colorHex: "#fbfaf7", originalImagePath: original,
                                                      previewImagePath: preview, thumbImagePath: thumb))
            let look = try store.insertLook(LookDraft(id: "cover", season: "winter", coverImagePath: original,
                                                      previewImagePath: preview, thumbImagePath: thumb, slots: []))
            for kind in [ImageKindOption.look, .garment] {
                var get = OOTDGetImageIntent()
                get.kind = kind
                get.id = kind == .look ? look.id : item.id
                for edge in [320, 1200] {
                    if edge == 1200 {
                        get.size = .preview
                        if kind == .garment {
                            try store.setCutout(id: item.id, cutoutImagePath: nil, status: "fallback")
                        }
                    }
                    let result = try await get.perform()
                    let bytes = try XCTUnwrap(result.value).data
                    XCTAssertTrue(bytes.starts(with: [0xff, 0xd8, 0xff]))
                    let image = try XCTUnwrap(UIImage(data: bytes)?.cgImage)
                    XCTAssertEqual(image.width, edge)
                    let center = try rgb(image, x: image.width / 2, y: image.height / 2)
                    XCTAssertLessThan(center[0], 25)
                    XCTAssertGreaterThan(center[edge == 320 ? 1 : 2], 230)
                }
            }
        }
    }
}
