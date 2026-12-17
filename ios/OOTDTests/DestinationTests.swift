import XCTest
import UIKit
@testable import OOTD

/// B9 单测：加号菜单文案（随页面变）、分类提示词口径、入库去向与失败态、拆多件来源回退。
///
/// 界面用例（U1/U2/U3）由 P7 写在 `AcceptanceTests`，这里只锁纯函数与 `Ingest` 的可注入行为。
@MainActor
final class DestinationTests: XCTestCase {
    // MARK: - 菜单文案（纯函数）

    func testMenuTitlesFollowPage() {
        let inspiration = AddPhotos.menuTitles(for: .look)
        XCTAssertEqual(inspiration.camera, "拍照存灵感")
        XCTAssertEqual(inspiration.library, "从相册选灵感")
        XCTAssertTrue(inspiration.camera.contains("灵感"))
        XCTAssertTrue(inspiration.library.contains("灵感"))

        let wardrobe = AddPhotos.menuTitles(for: .wardrobe)
        XCTAssertEqual(wardrobe.camera, "拍单品")
        XCTAssertEqual(wardrobe.library, "从相册选单品")
        XCTAssertTrue(wardrobe.camera.contains("单品"))
        XCTAssertTrue(wardrobe.library.contains("单品"))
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

    /// 灵感页：不调 classify、直接 recognizeLook；关掉拆多件后回到灵感表单（不是单品）。
    func testInspirationPageKeepsLookFormAndSplitOrigin() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        let vision = DestinationVision(kind: .look)
        ingest.serviceOverride = vision
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: try fakeCameraImage())

        XCTAssertEqual(ingest.destination, .look)
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertFalse(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.slots.count, 2)
        let classifyCalls = await vision.classifyCalls
        XCTAssertEqual(classifyCalls, 0, "灵感页不再调用 classify")

        // 开启拆多件：来源记为 look，保存去向变衣橱。
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "multi")
        XCTAssertEqual(ingest.splitOrigin, .look)
        XCTAssertTrue(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.pieces.count, 2)

        // 再关掉：回到灵感表单，不能掉成单品。
        await ingest.toggleSplit()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertNil(ingest.splitOrigin)
        XCTAssertFalse(ingest.savesToWardrobe)
        XCTAssertEqual(ingest.drafts.first?.slots.count, 2)
    }

    /// 衣橱页：classify 为 item → 单品表单；classify 为 multi → 直接进拆多件。
    func testWardrobeClassifyRoutesItemAndMulti() async throws {
        let itemBook = try makeBook()
        itemBook.ingest.serviceOverride = DestinationVision(kind: .item)
        itemBook.ingest.begin(destination: .wardrobe)
        await itemBook.ingest.prepare([], camera: try fakeCameraImage())
        XCTAssertEqual(itemBook.ingest.mode, "quick")
        XCTAssertEqual(itemBook.ingest.splitOrigin, nil)
        XCTAssertFalse(itemBook.ingest.recognitionFailed)
        XCTAssertTrue(itemBook.ingest.savesToWardrobe)

        let multiBook = try makeBook()
        multiBook.ingest.serviceOverride = DestinationVision(kind: .multi)
        multiBook.ingest.begin(destination: .wardrobe)
        await multiBook.ingest.prepare([], camera: try fakeCameraImage())
        XCTAssertEqual(multiBook.ingest.mode, "multi")
        XCTAssertEqual(multiBook.ingest.drafts.first?.pieces.count, 2)
        XCTAssertEqual(multiBook.ingest.splitOrigin, nil, "classify 直接判 multi 不算用户开拆多件")
    }

    /// 衣橱页 classify == unknown：识别失败 → 重新识别仍失败 → 放弃识别进手动单品表单且能保存。
    func testWardrobeFailureThenAbandonSavesManually() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .unknown)
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: try fakeCameraImage())

        XCTAssertTrue(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, "识别失败")
        XCTAssertEqual(ingest.recognitionAttempts, 1)
        XCTAssertTrue(ingest.drafts.isEmpty)

        await ingest.retryRecognition()
        XCTAssertTrue(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionAttempts, 2)

        ingest.abandonRecognition()
        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, "")
        XCTAssertEqual(ingest.mode, "quick")
        XCTAssertEqual(ingest.drafts.count, 1)

        var item = Garment.blank
        item.layers = ["inner"]
        item.style_type = "衬衫"
        item.fit = "常规"
        item.color_name = "白色"
        item.color_hex = "#fbfaf7"
        ingest.drafts[0].item = item
        XCTAssertTrue(ingest.canSave)
        await ingest.save()
        XCTAssertEqual(book.store.wardrobeItems().count, 1)
    }

    /// 灵感页 recognizeLook == nil：识别失败 → 放弃识别进灵感表单（槽位留空，可手动补）。
    func testInspirationFailureAbandonsIntoLookForm() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.serviceOverride = DestinationVision(kind: .look, lookNil: true)
        ingest.begin(destination: .look)
        await ingest.prepare([], camera: try fakeCameraImage())

        XCTAssertTrue(ingest.recognitionFailed)
        XCTAssertTrue(ingest.drafts.isEmpty)
        ingest.abandonRecognition()
        XCTAssertEqual(ingest.mode, "look")
        XCTAssertEqual(ingest.drafts.first?.slots.count, 1)
        XCTAssertFalse(ingest.savesToWardrobe)
    }

    /// 识图未开启（service == nil）：不算识别失败、不弹窗，直接进手动表单。
    func testMissingVisionGoesStraightToManualForm() async throws {
        let book = try makeBook()
        let ingest = book.ingest
        ingest.begin(destination: .wardrobe)
        await ingest.prepare([], camera: try fakeCameraImage())

        XCTAssertFalse(ingest.recognitionFailed)
        XCTAssertEqual(ingest.recognitionProblem, Ingest.manualHint)
        XCTAssertEqual(ingest.mode, "quick")
        XCTAssertEqual(ingest.drafts.count, 1)
        XCTAssertFalse(ingest.drafts[0].item.valid)
    }

    // MARK: - 帮助

    private func makeBook() throws -> Catalog {
        let root = URL.temporaryDirectory
            .appendingPathComponent("ootd-destination-" + UUID().uuidString.lowercased())
        let media = MediaStore(root: root)
        try media.prepare()
        return Catalog(store: try LocalStore.inMemory(media: media), media: media)
    }

    private func fakeCameraImage() throws -> UIImage {
        let size = CGSize(width: 60, height: 80)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
}

/// 可注入的识图替身：`lookNil` 用来造「服务在但识别不出来」的失败态。
private actor DestinationVision: VisionService {
    let kind: ClassifyKind
    let lookNil: Bool
    private(set) var classifyCalls = 0

    init(kind: ClassifyKind, lookNil: Bool = false) {
        self.kind = kind
        self.lookNil = lookNil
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
        [
            RecognizedPiece(layers: ["outer"], styleType: "夹克", fit: "宽松", colorName: "藏青色",
                            colorHex: "#2a3854", bbox: [0.12, 0.1, 0.70, 0.35]),
            RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "直筒", colorName: "牛仔蓝",
                            colorHex: "#5f82aa", bbox: [0.12, 0.55, 0.70, 0.35]),
        ]
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        guard !lookNil else { return nil }
        return RecognizedLook(season: "spring_autumn", slots: [
            RecognizedSlot(layer: "outer", styleType: "夹克", fit: "宽松",
                           colorName: "藏青色", colorHex: "#2a3854"),
            RecognizedSlot(layer: "inner", styleType: "衬衫", fit: "常规",
                           colorName: "白色", colorHex: "#fbfaf7"),
        ])
    }

    func testConnection() async -> VisionTestResult { .ok }
}