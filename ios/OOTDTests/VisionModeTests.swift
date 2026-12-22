import XCTest
import SwiftData
@testable import OOTD

final class VisionModeTests: XCTestCase {
    func testDefaultsAndFactory() {
        let settings = LocalSettings()
        XCTAssertEqual(settings.visionMode, "cloud")
        XCTAssertEqual(settings.visionProvider, "zhipu")
        XCTAssertEqual(settings.visionModel, "glm-4v-flash")
        XCTAssertFalse(settings.visionEnabled)
        XCTAssertEqual(VisionProviderPreset.all.map(\.id), ["zhipu", "dashscope", "ark"])
        XCTAssertEqual(VisionProviderPreset.all.map(\.title), ["智谱", "阿里百炼", "火山豆包"])
        let store = KeychainStore(service: "com.jimmy.ootd.vision.tests")
        XCTAssertNil(VisionFactory.make(settings: settings, keychain: store))
        var enabled = settings
        enabled.visionEnabled = true
        XCTAssertNil(VisionFactory.make(settings: enabled, keychain: store))
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).baseURL,
                       VisionProviderPreset.zhipu.baseURL)
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).model,
                       "glm-4v-flash")
        XCTAssertEqual(VisionProviderPreset.doubao.model, "")
    }

    func testLocalModeFactory() {
        let store = KeychainStore(service: "com.jimmy.ootd.vision.tests")
        var settings = LocalSettings()
        settings.visionMode = "local"
        settings.localServerAddress = "https://mock.tail2400ba.ts.net"
        XCTAssertNotNil(VisionFactory.make(settings: settings, keychain: store))
        XCTAssertNotNil(LocalServerVisionClient(address: settings.localServerAddress))
        settings.localServerAddress = "http://192.168.1.2:13210"
        XCTAssertNil(LocalServerVisionClient(address: settings.localServerAddress))
        XCTAssertNil(VisionFactory.make(settings: settings, keychain: store))
    }

    /// 设置页写入的账号名必须与工厂读取的一致，否则开启后仍然拿不到密钥。
    func testFactoryBuildsCloudClientWhenKeyPresent() throws {
        let store = KeychainStore(service: "com.jimmy.ootd.vision.tests.cloud")
        defer { store.delete(account: VisionSecret.account(for: "zhipu")) }
        do {
            try store.save("sk-factory", account: VisionSecret.account(for: "zhipu"))
        } catch {
            throw XCTSkip("Keychain 在本机测试环境不可用")
        }
        var settings = LocalSettings()
        settings.visionEnabled = true
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).apiKey, "sk-factory")
        XCTAssertNotNil(VisionFactory.make(settings: settings, keychain: store))
        settings.visionEnabled = false
        XCTAssertNil(VisionFactory.make(settings: settings, keychain: store))
    }

    func testSanitizeGarment() {
        let garment = sanitizeGarment([
            "style_type": "衬衫",
            "fit": "宽松",
            "color_name": "灰绿",
            "color_hex": "#6D7150",
            "layers": ["inner", "unknown-layer", "outer"],
        ])
        XCTAssertEqual(garment?.styleType, "衬衫")
        XCTAssertEqual(garment?.colorName, "军绿色")
        XCTAssertEqual(garment?.colorHex, "#6d7150")
        XCTAssertEqual(garment?.layers, ["outer", "inner"])
        XCTAssertEqual(garment?.fit, "宽松")
        // 归不了的颜色名保留原词，色值按给定值留下来。
        let custom = sanitizeGarment(["style_type": "卫衣", "color_name": "海蓝",
                                      "color_hex": "#114477", "layers": ["mid"]])
        XCTAssertEqual(custom?.colorName, "海蓝")
        XCTAssertEqual(custom?.colorHex, "#114477")
        // 非预设色名又没色值，判非法；只给色值时用最近预设色名兜底。
        XCTAssertNil(sanitizeGarment(["style_type": "卫衣", "color_name": "海蓝", "layers": ["mid"]]))
        let hexOnly = sanitizeGarment(["style_type": "卫衣", "color_hex": "#6d7150", "layers": ["mid"]])
        XCTAssertEqual(hexOnly?.colorName, "军绿色")
        // 层全部非法或款式为空都判非法。
        XCTAssertNil(sanitizeGarment(["style_type": "衬衫", "color_name": "白色", "layers": ["unknown-layer"]]))
        XCTAssertNil(sanitizeGarment(["layers": ["inner"]]))
    }

    func testSanitizePiecesAndLook() {
        let inside: [String: Any] = ["layers": ["inner"], "style_type": "T恤", "fit": "常规",
                                     "color_name": "白色", "bbox": [0, 0, 0.5, 0.5]]
        let outside: [String: Any] = ["layers": ["bottom"], "style_type": "长裤", "fit": "常规",
                                      "color_name": "藏青", "bbox": [0.9, 0.1, 0.2, 0.2]]
        let noBox: [String: Any] = ["layers": ["shoes"], "style_type": "运动鞋",
                                    "color_name": "白色"]
        let pieces = sanitizePieces(["pieces": [inside, outside, noBox]])
        XCTAssertEqual(pieces?.count, 1)
        XCTAssertEqual(pieces?.first?.bbox, [0, 0, 0.5, 0.5])
        XCTAssertEqual(pieces?.first?.colorName, "白色")
        XCTAssertNil(sanitizePieces(["pieces": [outside]]))

        let inner: [String: Any] = ["layer": "inner", "style_type": "T恤", "fit": "常规",
                                    "color_name": "灰绿"]
        let wrongLayer: [String: Any] = ["layer": "unknown-layer", "style_type": "长裤",
                                         "fit": "常规", "color_name": "藏青"]
        let look = sanitizeLook(["season": "summer", "slots": [inner, wrongLayer]])
        XCTAssertEqual(look?.season, "summer")
        XCTAssertEqual(look?.slots.count, 1)
        XCTAssertEqual(look?.slots.first?.colorName, "军绿色")
        XCTAssertNil(sanitizeLook(["season": "winter", "slots": []]))
        XCTAssertNil(sanitizeLook(["season": "not-a-season", "slots": []]))
    }

    func testKeychainRoundtrip() throws {
        let store = KeychainStore(service: "com.jimmy.ootd.vision.tests")
        let account = "vision." + UUID().uuidString.lowercased()
        do {
            try store.save("sk-first", account: account)
        } catch {
            throw XCTSkip("Keychain 在本机测试环境不可用")
        }
        XCTAssertEqual(store.load(account: account), "sk-first")
        try store.save("sk-second", account: account)
        XCTAssertEqual(store.load(account: account), "sk-second")
        store.delete(account: account)
        XCTAssertNil(store.load(account: account))
        // 空字符串等价于删除。
        try store.save("sk-third", account: account)
        try store.save("", account: account)
        XCTAssertNil(store.load(account: account))
        XCTAssertNil(store.load(account: "missing." + account))
    }

    func testBackupSettingsCarryNoSecret() {
        let keys = LocalSettings.backupSettingKeys
        XCTAssertEqual(Set(keys), ["season", "tripSeason", "visionProvider", "visionModel", "visionEnabled"])
        for key in keys {
            XCTAssertFalse(key.lowercased().contains("key"))
            XCTAssertFalse(key.lowercased().contains("base"))
        }
        XCTAssertEqual(VisionSecret.account(for: "zhipu"), "visionApiKey.zhipu")
        XCTAssertEqual(VisionSecret.account(for: "dashscope"), "visionApiKey.dashscope")
        XCTAssertEqual(VisionSecret.account(for: "ark"), "visionApiKey.ark")
    }

    /// 切换厂商后只读该厂商自己的 Key，旧厂商的密钥绝不跟着带过去。
    func testSwitchingProviderNeverCarriesKey() throws {
        let store = KeychainStore(service: "com.jimmy.ootd.vision.tests.isolation")
        let accounts = VisionProviderPreset.all.map { VisionSecret.account(for: $0.id) }
        defer { accounts.forEach { store.delete(account: $0) } }
        do {
            try store.save("sk-zhipu", account: VisionSecret.account(for: "zhipu"))
        } catch {
            throw XCTSkip("Keychain 在本机测试环境不可用")
        }
        var settings = LocalSettings()
        settings.visionEnabled = true
        settings.visionProvider = "zhipu"
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).apiKey, "sk-zhipu")
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).baseURL,
                       VisionProviderPreset.zhipu.baseURL)

        // 切到没填过密钥的百炼：绝不带出智谱的 Key，工厂也不给客户端。
        settings.visionProvider = "dashscope"
        settings.visionModel = VisionProviderPreset.bailian.model
        let switched = CloudVisionClient.config(settings: settings, keychain: store)
        XCTAssertNil(switched.apiKey)
        XCTAssertEqual(switched.baseURL, VisionProviderPreset.bailian.baseURL)
        XCTAssertNil(VisionFactory.make(settings: settings, keychain: store))

        // 两家各自填 Key 后各用各的，来回切换不串用。
        try store.save("sk-dashscope", account: VisionSecret.account(for: "dashscope"))
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).apiKey, "sk-dashscope")
        settings.visionProvider = "zhipu"
        settings.visionModel = VisionProviderPreset.zhipu.model
        XCTAssertEqual(CloudVisionClient.config(settings: settings, keychain: store).apiKey, "sk-zhipu")

        // 火山豆包 BaseURL 同样只由预设推出，未填模型时仍为空（交给用户填）。
        settings.visionProvider = "ark"
        settings.visionModel = VisionProviderPreset.doubao.model
        let doubao = CloudVisionClient.config(settings: settings, keychain: store)
        XCTAssertEqual(doubao.baseURL, VisionProviderPreset.doubao.baseURL)
        XCTAssertEqual(doubao.model, VisionProviderPreset.doubao.model)
        XCTAssertNil(doubao.apiKey)
    }

    /// 设置落库只进白名单键，密钥只留在 Keychain。
    @MainActor
    func testSettingsStoreNeverHoldsSecret() throws {
        let root = URL.temporaryDirectory
            .appendingPathComponent("vision-store-" + UUID().uuidString.lowercased())
        let store = try LocalStore.inMemory(media: MediaStore(root: root))
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = LocalSettings()
        settings.visionEnabled = true
        settings.visionProvider = "dashscope"
        settings.visionModel = "qwen-vl-plus"
        settings.visionMode = "local"
        settings.localServerAddress = "https://mock.tail2400ba.ts.net"
        store.saveSettings(settings)
        let rows = try store.context.fetch(FetchDescriptor<AppSettingEntity>())
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            XCTAssertFalse(row.key.lowercased().contains("key"), row.key)
            XCTAssertFalse(row.value.contains("sk-"), row.key)
        }
        XCTAssertEqual(store.settings().visionProvider, "dashscope")
        XCTAssertEqual(store.settings().visionMode, "local")
        XCTAssertTrue(store.settings().visionEnabled)
    }

    func testCloudBadConfigFallsBack() async {
        for base in ["", "http://example.com/v1", "ftp://example.com/v1", "https://", "no-scheme"] {
            let client = CloudVisionClient(config: VisionConfig(enabled: true,
                                                                provider: "zhipu",
                                                                baseURL: base,
                                                                model: "glm-4v-flash",
                                                                apiKey: "sk-fake"))
            let kind = await client.classify(imageData: Data([0xFF, 0xD8, 0xFF, 0xE0]))
            XCTAssertEqual(kind, .unknown, base)
            let garment = await client.recognizeSingle(imageData: Data([0xFF, 0xD8, 0xFF, 0xE0]))
            XCTAssertNil(garment, base)
            let pieces = await client.recognizeMulti(imageData: Data([0xFF, 0xD8, 0xFF, 0xE0]))
            XCTAssertNil(pieces, base)
            let test = await client.testConnection()
            XCTAssertEqual(test, .failed, base)
        }
        // 关闭状态与缺 Key 同样不联网、不崩。
        let disabled = CloudVisionClient(config: VisionConfig(enabled: false,
                                                              provider: "zhipu",
                                                              baseURL: "https://open.bigmodel.cn/api/paas/v4",
                                                              model: "glm-4v-flash",
                                                              apiKey: nil))
        let disabledKind = await disabled.classify(imageData: Data())
        XCTAssertEqual(disabledKind, .unknown)
    }

    func testVisionImageRejectsGarbage() {
        XCTAssertNil(VisionImage.jpegData(Data([0x00, 0x01, 0x02])))
        XCTAssertNil(VisionImage.jpegData(Data()))
    }
    func testSanitizePiecesAcceptsMinorBBoxFormattingDrift() {
        let piece = sanitizePieces(["pieces": [["layers": ["inner"], "style_type": "T恤", "color_name": "白色", "bbox": "[-0.01, 0.1, 0.91, 0.9]"]]])
        XCTAssertEqual(piece?.count, 1)
        XCTAssertEqual(piece?.first?.bbox, [0, 0.1, 0.9, 0.9])
        XCTAssertNil(sanitizePieces(["pieces": [["layers": ["inner"], "style_type": "T恤", "color_name": "白色", "bbox": [Double.nan, 0, 1, 1]]]]))
        for box in [[1.0, 0.0, 0.1, 0.1], [1.01, 0.0, 0.1, 0.1], [0.0, 0.0, 0.0, 0.1], [0.0, 0.0, -0.1, 0.1], [0.0, 0.0, Double.infinity, 0.1], [0.0, 0.0, 1.5, 0.1]] {
            XCTAssertNil(sanitizePieces(["pieces": [["layers": ["inner"], "style_type": "T恤", "color_name": "白色", "bbox": box]]]))
        }
    }

    func testVisionParserAcceptsChinesePunctuationExplanationsAndAliases() {
        let raw = "识别结果：```json\n{\"styleType\":\"夹克\",\"shape\":\"宽松\",\"color\":\"藏青\",\"category\":\"outer\"}\n```\n完成"
        let object = CloudVisionClient.parseModelObject(raw)
        let garment = object.flatMap(sanitizeGarment)
        XCTAssertEqual(garment?.styleType, "夹克")
        XCTAssertEqual(garment?.fit, "宽松")
        XCTAssertEqual(garment?.layers, ["outer"])
    }

    func testVisionParserAcceptsArrayWrappedPiecesAndMultipleJsonBlocks() {
        let raw = "前置说明 {\"trace\":\"ok\"} 结果 {\"items\":[{\"layer\":\"bottom\",\"style\":\"长裤\",\"color\":\"驼色\",\"bbox\":[0.1,0.2,0.4,0.5]}]}"
        let object = CloudVisionClient.parseModelObject(raw)
        let pieces = object.flatMap(sanitizePieces)
        XCTAssertEqual(pieces?.count, 1)
        XCTAssertEqual(pieces?.first?.styleType, "长裤")
        XCTAssertEqual(pieces?.first?.layers, ["bottom"])
    }

    func testVisionParserAcceptsArrayRoot() {
        let raw = "[{\"layers\":[\"inner\"],\"style_type\":\"T恤\",\"color_name\":\"白色\",\"bbox\":\"0,0,1,1\"}]"
        let pieces = CloudVisionClient.parseModelObject(raw).flatMap(sanitizePieces)
        XCTAssertEqual(pieces?.count, 1)
    }

    func testAddingLineUsesHorizontalEdgesLikePrototype() {
        let plus = CGRect(x: 180, y: 10, width: 34, height: 34)
        let left = CGRect(x: 30, y: 4, width: 70, height: 44)
        let right = CGRect(x: 290, y: 4, width: 70, height: 44)
        let toLeft = AddingLine.horizontalEndpoints(plus: plus, target: left, destination: 0)
        let toRight = AddingLine.horizontalEndpoints(plus: plus, target: right, destination: 1)
        XCTAssertEqual(toLeft.start.y, toLeft.end.y)
        XCTAssertEqual(toRight.start.y, toRight.end.y)
        XCTAssertEqual(toLeft.start.x, plus.minX)
        XCTAssertEqual(toLeft.end.x, left.maxX)
        XCTAssertEqual(toRight.start.x, plus.maxX)
        XCTAssertEqual(toRight.end.x, right.minX)
    }

    func testLookLayerAliasAndCanonicalFieldPriority() {
        let look = sanitizeLook(["season": "summer", "slots": [[
            "layer": "outer", "layers": ["inner"], "style_type": "夹克",
            "style": "衬衫", "color_name": "藏青"
        ]]])
        XCTAssertEqual(look?.slots.first?.layer, "inner")
        XCTAssertEqual(look?.slots.first?.styleType, "夹克")
    }

    func testSingleGarmentReadsFirstPieceFromArrayRootWrapper() {
        let object = CloudVisionClient.parseModelObject("[{\"layers\":[\"inner\"],\"style_type\":\"衬衫\",\"color_name\":\"白色\"}]")
        let garment = object.flatMap(sanitizeGarment)
        XCTAssertEqual(garment?.styleType, "衬衫")
        XCTAssertEqual(garment?.layers, ["inner"])
    }

    func testSingleUsesFirstValidGarmentWithoutRequiringCrop() {
        let first: [String: Any] = ["style": "夹克", "layer": "outer", "color": "黑色"]
        let next: [String: Any] = ["style": "衬衫", "layer": "inner", "color": "白色", "bbox": [0, 0, 1, 1]]
        let bad: [String: Any] = ["style": "长裤", "layer": "invalid", "color": "白色"]
        let raw = ["items": [bad, first, next]]
        XCTAssertEqual(sanitizeGarment(raw)?.styleType, "夹克")
        XCTAssertEqual(sanitizePieces(raw)?.map(\.styleType), ["衬衫"])
        XCTAssertNil(sanitizeGarment(["pieces": [bad]]))
        XCTAssertTrue(VisionPrompt.single.contains("\"pieces\""))
        XCTAssertTrue(VisionPrompt.single.contains("一件"))
    }

    func testParserTriesOriginalPunctuationBeforeRepair() {
        let original = "前置 {\"style_type\":\"夹克\",\"layers\":[\"outer\"]}"
        XCTAssertNotNil(CloudVisionClient.parseModelObject(original))
        let repaired = "结果：{“style_type”：“夹克”， “layers”：[“outer”，]}"
        XCTAssertNotNil(CloudVisionClient.parseModelObject(repaired))
    }

    func testWardrobeLayerCorrectionsAndNeutralControls() throws {
        for prompt in [VisionPrompt.single, VisionPrompt.multi] {
            for key in EngineLayers.all { XCTAssertTrue(prompt.contains(key)) }
            XCTAssertTrue(prompt.contains("袖口"))
        }
        func check(_ style: String, _ value: Any, _ expected: [String]) throws {
            let row: [String: Any] = ["style": style, "layer": value, "color": "黑", "bbox": [0, 0, 1, 1]]
            let data = try JSONSerialization.data(withJSONObject: ["pieces": [row]])
            let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(String(decoding: data, as: UTF8.self)))
            XCTAssertEqual(sanitizeGarment(raw)?.layers, expected, style)
            XCTAssertEqual(sanitizePieces(raw)?.first?.layers, expected, style)
        }
        for key in EngineLayers.all {
            try check("基本款", [key], [key])
            try check("基本款", key, [key])
        }
        for (style, key) in [("风衣", "outer"), ("连帽夹克", "outer"), ("毛衣", "mid"), ("连帽卫衣", "mid"),
                             ("衬衫", "inner"), ("T恤", "inner"), ("包臀裙", "bottom"), ("西裤", "bottom"),
                             ("靴子", "shoes"), ("手提包", "bag"), ("草帽", "accessory")] {
            try check(style, "outer", [key])
        }
        try check("衬衫", "mid", ["mid"])
        try check("针织开衫", ["mid", "outer"], ["outer", "mid"])
        try check("基本款", "内搭、中层", ["mid", "inner"])
        XCTAssertEqual(sanitizeGarment(["style": "基本款", "color": "白", "layer": "inner", "category": "outer"])?.layers, ["inner"])
        XCTAssertNil(sanitizeGarment(["style": "基本款", "color": "黑"]))
    }

    func testFlatLayKeepsBlackTrousersAndRejectsAmbiguousBoxes() throws {
        let text = """
        识别结果：[{"style":"风衣","layer":"outer","color":"卡其色","bbox":[0.02,0.1,0.3,0.8]},
        {"style":"衬衫","layer":"inner","color":"白色","bbox":[0.35,0.1,0.3,0.8]},
        {"style":"西裤","layer":"下装","color":"#000000","bbox":[0.7,0.1,0.25,0.8]}] 共三件
        """
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(text))
        let pieces = try XCTUnwrap(sanitizePieces(raw))
        XCTAssertEqual(pieces.map(\.styleType), ["风衣", "衬衫", "西裤"])
        XCTAssertEqual(pieces.map(\.layers), [["outer"], ["inner"], ["bottom"]])
        XCTAssertEqual(pieces.last?.colorName, "黑色")
        XCTAssertEqual(pieces.last?.colorHex, "#000000")
        var row: [String: Any] = ["style": "风衣", "layer": "outer", "color": "卡其色", "bbox": [0.125, 0, 0.375, 1]]
        XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.bbox, [0.125, 0, 0.375, 1])
        row["bbox"] = [125, 0, 375, 1000]
        XCTAssertNil(sanitizePieces(["pieces": [row]]))
        row["bbox_format"] = "xyxy"
        row["bbox_scale"] = 1000
        XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.bbox, [0.125, 0, 0.25, 1])
        row["bbox"] = [375, 0, 125, 1000]
        XCTAssertNil(sanitizePieces(["pieces": [row]]))
    }

    private var coatAndPants: String {
        #"[{"style":"风衣","layer":"outer","color":"卡其色","bbox":[0,0,0.4,1],"note":"\"}][{\\末尾"},{"style":"西裤","layer":"bottom","color":"黑色","bbox":[0.5,0,0.5,1]}]"#
    }

    private func assertCoatAndPants(_ text: String) throws {
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(text))
        let pieces = try XCTUnwrap(sanitizePieces(raw))
        XCTAssertEqual(pieces.map(\.styleType), ["风衣", "西裤"])
        XCTAssertEqual(pieces.map(\.layers), [["outer"], ["bottom"]])
        XCTAssertEqual(pieces.map(\.colorName), ["卡其色", "黑色"])
        XCTAssertEqual(pieces.map(\.bbox), [[0, 0, 0.4, 1], [0.5, 0, 0.5, 1]])
        let single = try XCTUnwrap(sanitizeGarment(raw))
        XCTAssertEqual(single.styleType, "风衣")
        XCTAssertEqual(single.layers, ["outer"])
        XCTAssertEqual(single.colorName, "卡其色")
    }

    func testWrappedPieceArrays() throws {
        for key in ["pieces", "items", "garments", "服饰", "单品"] {
            let array = "[{\"\(key)\":\(coatAndPants)}]"
            try assertCoatAndPants("结果：\(array) 完")
            try assertCoatAndPants("```json\n\(array)\n```")
        }
    }

    func testTruncatedPieceArray() throws {
        try assertCoatAndPants("\(coatAndPants.dropLast()),{\"style\":\"残件")
    }

    func testUnclosedBracketBeforePieces() throws {
        try assertCoatAndPants("注意[见图：{\"pieces\":\(coatAndPants)}")
    }

    func testIgnoreUnrelatedArrayBeforePieces() throws {
        try assertCoatAndPants("说明 [{\"note\":\"x\"}] 结果 {\"pieces\":\(coatAndPants)}")
    }

    func testParserPreservesOtherTasksAndOriginalText() throws {
        let kind = CloudVisionClient.parseModelObject(#"分类：{"kind":"multi"}"#)
        XCTAssertEqual(kind?["kind"] as? String, "multi")
        let look = try XCTUnwrap(CloudVisionClient.parseModelObject(
            #"说明 [{"note":"x"}] {"season":"winter","slots":[{"layer":"outer","style":"风衣，长款","color":"黑色"}]}"#))
        XCTAssertEqual(sanitizeLook(look)?.slots.first?.styleType, "风衣，长款")
        XCTAssertEqual(sanitizeLook(look)?.season, "winter")
        let flat = try XCTUnwrap(CloudVisionClient.parseModelObject(
            #"{"layer":"inner","style":"衬衫","color":"白色"}"#))
        XCTAssertEqual(sanitizeGarment(flat)?.styleType, "衬衫")
        try assertCoatAndPants("[{\"note\":\"x\"},{\"items\":\(coatAndPants)}]")
    }

    func testMissingAndOuterLayerSuggestions() {
        let examples = [
            "mid": ["毛衣", "卫衣", "针织开衫", "针织衫"],
            "inner": ["衬衫", "T恤", "POLO衫", "polo衫", "吊带", "背心"],
            "accessory": ["手套", "眼镜", "袜子", "手链", "耳钉", "手表"]
        ]
        for (layer, styles) in examples {
            for style in styles {
                var row: [String: Any] = ["style": style, "color": "黑", "bbox": [0, 0, 1, 1]]
                for input in [nil, [], ["outer"], ["inner", "outer"]] as [[String]?] {
                    row["layers"] = input
                    let expected = input?.count == 2 ? ["outer", "inner"] : [layer]
                    XCTAssertEqual(sanitizeGarment(row)?.layers, expected, style)
                    XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.layers, expected, style)
                }
            }
        }
        XCTAssertNil(sanitizeGarment(["style": "基本款", "color": "黑"]))
        XCTAssertEqual(sanitizeGarment(["style": "针织衫", "color": "黑", "layer": "inner"])?.layers, ["inner"])
        XCTAssertEqual(sanitizeGarment(["style": "背心", "color": "黑", "layer": "mid"])?.layers, ["mid"])
    }

    func testVisionFailureStageTagsStayCompact() {
        XCTAssertEqual(VisionFailureStage.network.promptTag, "［网络］")
        XCTAssertEqual(VisionFailureStage.timeout.promptTag, "［超时］")
        XCTAssertEqual(VisionFailureStage.parse.promptTag, "［解析］")
        XCTAssertEqual(VisionFailureStage.validation.promptTag, "［校验］")
        XCTAssertEqual(VisionFailureStage.unknown.promptTag, "")
    }
}
