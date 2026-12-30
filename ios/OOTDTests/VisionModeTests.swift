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
        settings.localServerAddress = "https://device.example.ts.net"
        XCTAssertNotNil(VisionFactory.make(settings: settings, keychain: store))
        XCTAssertNotNil(LocalServerVisionClient(address: settings.localServerAddress))
        settings.localServerAddress = "http://192.0.2.1:13210"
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
        settings.visionModel = " "
        let legacy = VisionFactory.make(settings: settings, keychain: store) as? CloudVisionClient
        XCTAssertTrue(legacy?.usesPresetRouting == true)
        for name in ["", "unknown", "ZHIPU"] {
            settings.visionProvider = name
            XCTAssertNil(CloudVisionClient.config(settings: settings, keychain: store).apiKey)
            XCTAssertNil(VisionFactory.make(settings: settings, keychain: store))
        }
        settings.visionProvider = "zhipu"
        for mode in ["local", "unknown"] {
            settings.visionMode = mode
            settings.localServerAddress = ""
            XCTAssertNil(VisionFactory.make(settings: settings, keychain: store))
        }
        settings.visionMode = "cloud"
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
        XCTAssertEqual(sanitizeGarment(["style_type": "卫衣", "color_name": "海蓝", "layers": ["mid"]])?.colorName, "")
        let hexOnly = sanitizeGarment(["style_type": "卫衣", "color_hex": "#6d7150", "layers": ["mid"]])
        XCTAssertEqual(hexOnly?.colorName, "军绿色")
        // 层全部非法时按明确款式补层，仍需真实款式和颜色。
        XCTAssertEqual(sanitizeGarment(["style_type": "衬衫", "color_name": "白色", "layers": ["unknown-layer"]])?.layers, ["inner"])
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
        XCTAssertEqual(pieces?.count, 3)
        XCTAssertEqual(pieces?.map(\.bbox), [[0, 0, 0.5, 0.5], [], []])
        XCTAssertEqual(pieces?.first?.colorName, "白色")
        XCTAssertEqual(sanitizePieces(["pieces": [outside]])?.first?.bbox, [])

        let inner: [String: Any] = ["layer": "inner", "style_type": "T恤", "fit": "常规",
                                    "color_name": "灰绿"]
        let wrongLayer: [String: Any] = ["layer": "unknown-layer", "style_type": "长裤",
                                         "fit": "常规", "color_name": "藏青"]
        let look = sanitizeLook(["season": "summer", "slots": [inner, wrongLayer]])
        XCTAssertEqual(look?.season, "summer")
        XCTAssertEqual(look?.slots.map(\.layer), ["inner", "bottom"])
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
        settings.localServerAddress = "https://device.example.ts.net"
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
        XCTAssertEqual(sanitizePieces(["pieces": [["layers": ["inner"], "style_type": "T恤", "color_name": "白色", "bbox": [Double.nan, 0, 1, 1]]]])?.first?.bbox, [])
        for box in [[1.0, 0.0, 0.1, 0.1], [1.01, 0.0, 0.1, 0.1], [0.0, 0.0, 0.0, 0.1], [0.0, 0.0, -0.1, 0.1], [0.0, 0.0, Double.infinity, 0.1], [0.0, 0.0, 1.5, 0.1]] {
            XCTAssertEqual(sanitizePieces(["pieces": [["layers": ["inner"], "style_type": "T恤", "color_name": "白色", "bbox": box]]])?.first?.bbox, [])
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
        XCTAssertEqual(sanitizePieces(raw)?.map(\.styleType), ["长裤", "夹克", "衬衫"])
        XCTAssertEqual(sanitizeGarment(["pieces": [bad]])?.layers, ["bottom"])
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
        XCTAssertEqual(sanitizeGarment(["style": "基本款", "color": "黑"])?.layers, [])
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
        XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.bbox, [])
        row["bbox_format"] = "xyxy"
        row["bbox_scale"] = 1000
        XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.bbox, [0.125, 0, 0.25, 1])
        row["bbox"] = [375, 0, 125, 1000]
        XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.bbox, [])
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
                    let force = layer == "accessory" || ["T恤", "吊带"].contains(style)
                    let corrected = input == ["outer"] && (layer == "mid" || style.hasSuffix("衬衫"))
                    let expected = force || corrected || (input ?? []).isEmpty ? [layer] :
                        (input?.count == 2 ? ["outer", "inner"] : ["outer"])
                    XCTAssertEqual(sanitizeGarment(row)?.layers, expected, style)
                    XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.layers, expected, style)
                }
            }
        }
        XCTAssertEqual(sanitizeGarment(["style": "基本款", "color": "黑"])?.layers, [])
        XCTAssertEqual(sanitizeGarment(["style": "针织衫", "color": "黑", "layer": "inner"])?.layers, ["inner"])
        XCTAssertEqual(sanitizeGarment(["style": "背心", "color": "黑", "layer": "mid"])?.layers, ["mid"])
    }

    func testInvalidLayersRetainOnlyRealGarments() throws {
        for (style, token, expected) in [("草帽", "hat", "accessory"), ("牛仔裤", "denim", "bottom"),
                                          ("衬衫", "shirt", "inner"), ("百褶裙", "裙摆", "bottom")] {
            let row: [String: Any] = ["style": style, "color": "白色", "layers": [token]]
            XCTAssertEqual(sanitizeGarment(row)?.layers, [expected])
            let piece = try XCTUnwrap(sanitizePieces(["pieces": [row]])?.first)
            XCTAssertEqual(piece.layers, [expected])
            XCTAssertTrue(piece.bbox.isEmpty)
        }
        let draft = ["style": "基本款", "layer": "other", "color": "黑色"]
        let good = ["style": "毛衣", "layer": "mid", "color": "白色"]
        XCTAssertEqual(sanitizeGarment(draft)?.layers, [])
        XCTAssertEqual(sanitizeGarment(["pieces": [draft, good]])?.styleType, "毛衣")
        XCTAssertNil(sanitizeGarment([:]))
        XCTAssertNil(sanitizeGarment(["color": "白色"]))
        XCTAssertNil(sanitizeGarment(["style": "未知", "color": "白色"]))
        for prompt in [VisionPrompt.single, VisionPrompt.multi] {
            XCTAssertTrue(prompt.contains(EngineLayers.all.joined(separator: ",")))
        }
    }

    func testRecoverSingleOnlyWhenDamagedNumericBoxFollowsCompleteFields() throws {
        let broken = #"{"pieces":[{"layers":["inner"],"style_type":"T-shirt","color_name":"白色","bbox":[50,120,960,8}880]}]"#
        XCTAssertNil(CloudVisionClient.parseModelObject(broken))
        let recovered = try XCTUnwrap(CloudVisionClient.recoverSingleFields(broken))
        XCTAssertEqual(sanitizeGarment(recovered)?.styleType, "T恤")
        XCTAssertNil(CloudVisionClient.recoverSingleFields(""))
        XCTAssertNil(CloudVisionClient.recoverSingleFields(#"{"pieces":[{"bbox":[5}5]}"#))
        XCTAssertNil(CloudVisionClient.recoverSingleFields(#"{"style":"帽子","bbox":["x"]}"#))
    }

    func testEmptyStyleIsOnlyAnEditableFallback() throws {
        let empty: [String: Any] = ["style_type": "", "layers": ["bottom"], "color": "浅蓝色"]
        let draft = try XCTUnwrap(sanitizeGarment(empty))
        XCTAssertEqual(draft.styleType, "")
        XCTAssertEqual(draft.layers, ["bottom"])
        XCTAssertEqual(sanitizePieces(["pieces": [empty]])?.first?.styleType, "")
        XCTAssertEqual(sanitizeGarment(["style_type": "", "color": "白色"])?.layers, [])
        let valid: [String: Any] = ["style": "jeans", "layer": "bottom", "color": "黑色"]
        XCTAssertEqual(sanitizeGarment(["pieces": [empty, valid]])?.styleType, "牛仔裤")
    }

    func testPartialRowsKeepOrderWithoutInventingFields() throws {
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject("""
        结果：[{"note":"说明","color":"白色"},{"style_type":"","layer":"inner","bbox":[0,0,0.4,1]},
        {"style_type":null,"color":"黑色","bbox":[0.9,0,0.3,1]},
        {"style_type":"衬衫","layer":"inner","color":"白色","bbox":[0.5,0,0.5,1]}]
        """))
        let pieces = try XCTUnwrap(sanitizePieces(raw))
        XCTAssertEqual(pieces.map(\.styleType), ["", "", "衬衫"])
        XCTAssertEqual(pieces.map(\.layers), [["inner"], [], ["inner"]])
        XCTAssertEqual(pieces.map(\.colorName), ["", "黑色", "白色"])
        XCTAssertEqual(pieces.map(\.bbox), [[0,0,0.4,1], [], [0.5,0,0.5,1]])
        XCTAssertEqual(pieces.first?.colorHex, "")
        XCTAssertEqual(pieces.first?.fit, "")
        XCTAssertEqual(pieces.map(\.sourceCount), [4, 4, 4])
        XCTAssertEqual(sanitizeLook(["slots": raw["pieces"]!])?.slots.count, 3)
        XCTAssertNil(sanitizeGarment(["style_type": "", "layer": "inner"], keepPartial: false))
        XCTAssertEqual(sanitizeGarment(raw)?.styleType, "衬衫")
        let slots = try XCTUnwrap(sanitizeLook(["slots": raw["pieces"]!])?.slots)
        XCTAssertEqual(slots.map(\.layer), ["", "", "inner"])
        XCTAssertEqual(slots.map(\.styleType), ["", "", "衬衫"])
        XCTAssertEqual(slots.map(\.colorName), ["白色", "黑色", "白色"])
        XCTAssertNil(sanitizeLook(["slots": [["note":"说明"]]]))
        XCTAssertNil(sanitizeGarment(["style_type": "", "layers": ["bad"], "color": "unknown"]))
        XCTAssertNil(sanitizeGarment(["note": "说明", "style_type": "", "color": "白色"]))
        XCTAssertNil(sanitizePieces(["pieces": [["type": "note", "color": "黑色"]]]))
    }

    func testLookPreservesFieldsAlongsideNotes() throws {
        let text = #"""
        {"slots":[{"layer":"bottom","note":"看不清","color_name":"白色"},
                  {"style_type":"西裤","layer":"bottom","color":"黑色"},
                  {"说明":"不确定","版型":"宽松","色值备注":"未知"},
                  {"note":"仅说明","layer":"outer"}]}
        """#
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(text))
        let look = try XCTUnwrap(sanitizeLook(raw))
        XCTAssertEqual(look.slots.map(\.styleType), ["","西裤",""])
        XCTAssertEqual(look.slots.map(\.colorName), ["白色","黑色",""])
        XCTAssertEqual(look.slots.map(\.layer), ["bottom","bottom",""])
        XCTAssertEqual(look.slots.last?.fit, "宽松")
        XCTAssertEqual(sanitizeLook(raw, keepPartial: false)?.slots.map(\.styleType), ["西裤"])
        XCTAssertEqual(sanitizePieces(["pieces":raw["slots"]!])?.map(\.styleType), ["西裤"])
    }

    func testLookChecksFourOriginalFieldsBeforeDefaults() throws {
        let text = #"""
        {"slots":[{"layer":"outer","style_type":" ","fit":null,"color_name":"","color_hex":""},
        {"layer":"bottom","style_type":"西裤","color_name":"无法辨认"},
        {"款式":"未知"},{"版型":"宽松"},{"色名":"不可识别"},{"颜色值":"#ffffff"},{"hex":"bad-value"}]}
        """#
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(text))
        let look = try XCTUnwrap(sanitizeLook(raw))
        XCTAssertEqual(look.sourceCount, 6)
        XCTAssertEqual(look.slots.count, 6)
        XCTAssertEqual(look.slots.first?.styleType, "西裤")
        XCTAssertEqual(look.slots.first?.colorName, "")
        XCTAssertEqual(look.slots[1].styleType, "")
        XCTAssertEqual(look.slots[2].fit, "宽松")
        XCTAssertEqual(look.slots[4].colorHex, "#ffffff")
        XCTAssertEqual(look.slots[5].colorName, "")
        XCTAssertNil(sanitizeLook(["slots":[["layer":"mid","style_type":"","color_name":""]]]))
        XCTAssertEqual(sanitizePieces(["pieces":[["layer":"mid"]]])?.count, 1)
        XCTAssertNil(sanitizeLook(raw, keepPartial: false))
    }

    func testMergeDistinctBlocksWithoutDeduplicatingRows() throws {
        let row = #"{"style_type":"大衣","layer":"outer","color":"黑色","bbox":[0,0,400,1000]}"#
        let a = #"{"pieces":[\#(row),\#(row)],"bbox_format":"xyxy","bbox_scale":1000}"#
        let b = #"{"items":[{"style":"大衣","color":"黑色","bbox":[0.5,0,0.5,1]}]}"#
        let merged = try XCTUnwrap(CloudVisionClient.parseModelObject(a + a + b).flatMap(sanitizePieces))
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged.map(\.sourceCount), [3,3,3])
        XCTAssertEqual(merged.map(\.bbox), [[0,0,0.4,1],[0,0,0.4,1],[0.5,0,0.5,1]])
        let standalone = #"{"style_type":"牛仔裤","fit":"文字 \"style_type\": \"大衣\"","color":"黑色"}"#
        let repeated = "[\(standalone)]"
        let result = try XCTUnwrap(CloudVisionClient.parseModelObject(repeated + repeated).flatMap(sanitizePieces))
        XCTAssertEqual(result.map(\.sourceCount), [2,2])
        let legacy = try XCTUnwrap(CloudVisionClient.parseModelObject(a+b, legacy: true))
        XCTAssertEqual(sanitizePieces(legacy, keepPartial: false)?.count, 2)
    }

    func testRepeatedCollectionsRequireEveryBoxToBeValid() throws {
        let located = #"{"style":"大衣","layer":"outer","color":"黑色","bbox":[0,0,0.4,1]}"#
        let unlocated = #"{"style":"牛仔裤","layer":"bottom","color":"黑色","bbox":[500,0,900,1000]}"#
        for pair in ["[\(located)]","{\"items\":[\(located)]}"] {
            let pieces = try XCTUnwrap(CloudVisionClient.parseModelObject(pair + pair).flatMap(sanitizePieces))
            XCTAssertEqual(pieces.map(\.sourceCount), [1])
        }
        let mixed = "[\(located),\(unlocated)]"
        let pieces = try XCTUnwrap(CloudVisionClient.parseModelObject(mixed + mixed).flatMap(sanitizePieces))
        XCTAssertEqual(pieces.map(\.sourceCount), [4,4,4,4])
        let changed = located.replacingOccurrences(of: "黑色", with: "白色")
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject("[\(located)][\(changed)]"))
        XCTAssertEqual(sanitizePieces(raw)?.map(\.sourceCount), [2,2])
    }

    func testDuplicateStyleKeysRespectScopeEscapeAndPriority() throws {
        let text = #"""
        {"pieces":[{"style":"衬衫","type":"夹克","style_type":"牛仔裤","styleType":"围巾","color":"黑色",
        "metadata":{"style":"提示","style":"其他"},"fit":"文字 \"style\":\"大衣\""},
        {"style":"衬衫","color":"白色"}]}
        """#
        let pieces = try XCTUnwrap(CloudVisionClient.parseModelObject(text).flatMap(sanitizePieces))
        XCTAssertEqual(pieces.map(\.styleType), ["牛仔裤","衬衫"])
        XCTAssertEqual(pieces.map(\.sourceCount), [2,2])
        let escaped = #"{"items":[{"style":"衬衫","\u0073tyle":"衬衫","color":"白色"},{"color":"黑色"}]}"#
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(escaped))
        XCTAssertEqual(sanitizePieces(raw)?.map(\.sourceCount), [3,3])
        let slots = #"{"slots":[{"layer":"mid"},{"款式":"大衣","款式":"大衣","color":"白色"}]}"#
        let look = try XCTUnwrap(CloudVisionClient.parseModelObject(slots).flatMap(sanitizeLook))
        XCTAssertEqual(look.sourceCount, 2)
        XCTAssertEqual(look.slots.count, 1)
    }

    func testLegacyFiltersDoNotReportOmissions() throws {
        let valid: [String: Any] = ["layer":"bottom","style":"西裤","color":"黑色","bbox":[0,0,1,1]]
        let invalid: [String: Any] = ["layer":"上衣","style":"衬衫","color":"白色"]
        let raw = ["pieces":[valid,invalid]]
        XCTAssertEqual(sanitizePieces(raw, keepPartial: false)?.map(\.sourceCount), [0])
        XCTAssertEqual(sanitizeLook(raw, keepPartial: false)?.sourceCount, 0)
    }

    func testEditableRowsAndLegacyBoundaries() throws {
        let jeans: [String: Any] = ["style": "牛仔裤", "layer": "bottom", "color": "蓝色", "bbox": [0.5,0,0.5,1]]
        let coat: [String: Any] = ["style": "大衣", "layer": "上衣", "color": "黑色", "bbox": [0,0,0.4,1]]
        for first in [coat, ["style": "", "layer": "outer", "color": "白色"]] {
            let pair = ["pieces": [first, jeans]]
            XCTAssertEqual(sanitizeLook(pair)?.slots.map(\.layer), ["outer","bottom"])
            XCTAssertEqual(sanitizePieces(pair)?.map(\.layers), [["outer"],["bottom"]])
            XCTAssertEqual(sanitizePieces(pair, keepPartial: false)?.map(\.styleType), ["牛仔裤"])
        }
        let raw = try XCTUnwrap(CloudVisionClient.parseModelObject(
            #"[{"style":"大衣"},{"style":"未知","color":"白色"},{"layer":"inner"},{"style":"","color":"黑色"},{"note":"说明","color":"黑色"}]"#))
        let pieces = try XCTUnwrap(sanitizePieces(raw))
        XCTAssertEqual(pieces.map(\.styleType), ["大衣","","",""])
        XCTAssertEqual(pieces.map(\.colorName), ["","白色","","黑色"])
        XCTAssertEqual(pieces.first?.fit, "")
        XCTAssertEqual(sanitizeLook(["slots":[["style":"基本款","layer":"上衣","color":"白色"]]])?.slots.first?.layer, "")
        for style in ["shirt","未知"] {
            let row = ["style":style,"layer":"inner","color":"白色"]
            XCTAssertEqual(sanitizeGarment(row, keepPartial: false)?.styleType, style)
            XCTAssertEqual(sanitizeLook(["slots":[row]], keepPartial: false)?.slots.first?.styleType, style)
        }
    }

    func testEnglishStylesAcrossEntryPoints() throws {
        for (input, style, layer) in [
            ("T_SHIRT", "T恤", "inner"), ("long-sleeve shirt", "长袖衬衫", "inner"),
            ("sweater", "毛衣", "mid"), ("trench coat", "风衣", "outer"),
            ("denim shorts", "牛仔短裤", "bottom"), ("sneakers", "运动鞋", "shoes"),
            ("straight jeans", "牛仔裤", "bottom"), ("Mocassin", "莫卡辛鞋", "shoes"),
            ("handbag", "手提包", "bag"), ("hat", "帽子", "accessory"),
            ("Mini Skirt", "短裙", "bottom"), ("canvas shoes", "帆布鞋", "shoes"),
            ("canvas_sneakers", "帆布鞋", "shoes"), ("sun-hat", "遮阳帽", "accessory"),
            ("blouse", "女式衬衫", "inner"), ("cargo pants", "工装裤", "bottom"),
            ("shoulder bag", "单肩包", "bag"), ("ankle boot", "短靴", "shoes")
        ] {
            let row = ["style": input, "layer": "outer", "color": "黑色"]
            XCTAssertEqual(sanitizeGarment(row)?.styleType, style)
            XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.layers, [layer])
            XCTAssertEqual(sanitizeLook(["slots": [row]])?.slots.first?.styleType, style)
        }
        let row = ["style": "custom-shirt", "layer": "mid", "color": "白色"]
        XCTAssertEqual(sanitizeGarment(row)?.styleType, "")
        XCTAssertEqual(sanitizeGarment(row)?.layers, ["mid"])
        XCTAssertEqual(sanitizePieces(["pieces":[row]])?.first?.styleType, "")
        XCTAssertEqual(sanitizeLook(["slots":[row]])?.slots.first?.styleType, "")
        XCTAssertEqual(sanitizeGarment(row, keepPartial: false)?.styleType, "custom-shirt")
        XCTAssertEqual(sanitizeLook(["slots":[row]], keepPartial: false)?.slots.first?.styleType, "custom-shirt")
        for name in ["POLO衫", "T恤", "A字裙"] {
            XCTAssertEqual(sanitizeGarment(["style":name, "color":"白色"])?.styleType, name)
        }
    }

    func testOnlyCompleteRepeatedLookContainersCollapse() throws {
        let tee = #"{"layer":"inner","style_type":"T恤","color_name":"白色"}"#
        let pants = #"{"layer":"bottom","style_type":"西裤","color_name":"黑色"}"#
        let outfit = #"{"season":"summer","slots":[\#(tee),\#(tee),\#(pants)]}"#
        func decode(_ text: String) throws -> RecognizedLook {
            try XCTUnwrap(CloudVisionClient.parseModelObject(text, look: true).flatMap(sanitizeLook))
        }
        let look = try decode(outfit + "\n结果：" + outfit)
        XCTAssertEqual(look.slots.map(\.styleType), ["T恤","T恤","西裤"])
        XCTAssertEqual(look.sourceCount, 3)
        XCTAssertEqual(try decode(outfit + outfit.replacingOccurrences(of: "summer", with: "winter")).slots.count, 6)
        XCTAssertEqual(try decode(outfit + outfit.replacingOccurrences(of: "白色", with: "黑色")).slots.count, 6)
        let incomplete = outfit.replacingOccurrences(of: "黑色", with: "")
        XCTAssertEqual(try decode(incomplete + incomplete).slots.count, 6)
        let corrupt = outfit.replacingOccurrences(of: "\"黑色\"", with: "\"黑色\",\"color_name\":\"白色\"")
        XCTAssertEqual(try decode(corrupt + corrupt).slots.count, 6)
        let wrongEntry = try XCTUnwrap(CloudVisionClient.parseModelObject(outfit + outfit, look: false))
        XCTAssertEqual(sanitizePieces(wrongEntry)?.count, 6)
        let legacy = try XCTUnwrap(CloudVisionClient.parseModelObject(outfit + outfit, legacy: true))
        XCTAssertEqual(sanitizeLook(legacy, keepPartial: false)?.slots.count, 3)
    }

    func testLayerPolicyDefaultAndLegacy() throws {
        for (style, key) in [("牛仔裤","bottom"),("包臀裙","bottom"),("包头鞋","shoes"),("短靴","shoes"),
                             ("帆布包","bag"),("针织帽","accessory"),("丝巾","accessory"),("t-shirt","inner"),
                             ("camisole","inner"),("jeans","bottom"),("ankle boots","shoes"),("handbag","bag")] {
            for layers in [[],["other"],["bag"],["mid","outer"]] {
                let row: [String:Any] = ["style":style,"layers":layers,"color":"黑色","bbox":[0,0,1,1]]
                XCTAssertEqual(sanitizeGarment(row)?.layers, [key], style)
                XCTAssertEqual(sanitizePieces(["pieces":[row]])?.first?.layers, [key], style)
                XCTAssertEqual(sanitizeLook(["slots":[row]])?.slots.first?.layer, key, style)
            }
        }
        for style in ["背心","连衣裙","吊带裙","T恤裙","面包","连帽","dress","slip dress","vest"] {
            let row = ["style":style,"layer":"outer","color":"白色"]
            XCTAssertEqual(sanitizeGarment(row)?.layers, ["outer"], style)
            XCTAssertEqual(sanitizeLook(["slots":[row]])?.slots.first?.layer, "outer", style)
        }
        let row: [String:Any] = ["style":"西裤","layers":["outer","mid"],"color":"黑色","bbox":[0,0,1,1]]
        XCTAssertEqual(sanitizePieces(["pieces":[row]], keepPartial:false)?.first?.layers, ["outer","mid"])
        XCTAssertEqual(sanitizeGarment(["style":"衬衫","layer":"outer","color":"白色"],keepPartial:false)?.layers, ["inner"])
        XCTAssertEqual(sanitizeGarment(["style":"开衫","layer":"bad","color":"黑色"])?.layers, ["mid"])
        XCTAssertEqual(sanitizeGarment(["style":"吊带裙","color":"黑色"])?.layers, [])
    }

    func testLayerConfirmationIsSpecificAndNonBlocking() throws {
        for (style, model, prompt) in [("衬衫","inner",false), ("衬衫","outer",true), ("毛衣","mid",false),
                                       ("针织开衫","outer",true), ("西裤","inner",true), ("西裤","bottom",false),
                                       ("t-shirt","mid",true), ("草帽","非法",true), ("基本款","非法",true)] {
            let row: [String:Any] = ["style":style,"color":"白色","layer":model,"bbox":[0,0,1,1]]
            let one = try XCTUnwrap(sanitizeGarment(row))
            XCTAssertEqual(one.needsLayerConfirmation, prompt, style)
            XCTAssertEqual(sanitizePieces(["pieces":[row]])?.first?.needsLayerConfirmation, prompt)
            XCTAssertEqual(sanitizeLook(["slots":[row]])?.slots.first?.needsLayerConfirmation, prompt)
            XCTAssertTrue(sanitizeGarment(row, keepPartial:false)?.needsLayerConfirmation != true)
            XCTAssertTrue(sanitizeLook(["slots":[row]], keepPartial:false)?.slots.first?.needsLayerConfirmation != true)
        }
        XCTAssertEqual(sanitizeGarment(["style":"卫衣","color":"白色"])?.needsLayerConfirmation, true)
        let partial = try XCTUnwrap(sanitizeLook(["slots": [["fit": "宽松"]]])?.slots.first)
        XCTAssertEqual(partial.layer, "")
        XCTAssertTrue(partial.needsLayerConfirmation)
    }

    func testUpperDefaultsRetainOtherLayersAndWarnOnCorrection() throws {
        for (style, layer) in [("白衬衫","inner"), ("shirt","inner"), ("针织衫","mid"), ("开衫","mid"),
                               ("cardigan","mid"), ("毛衣","mid"), ("连帽卫衣","mid"), ("hoodie","mid")] {
            for key in ["outer", "", "上衣", "mid", "inner"] {
                let corrected = !["mid", "inner"].contains(key)
                let expected = corrected ? layer : key
                let row = ["style":style, "color":"白色", "layer":key]
                let garment = try XCTUnwrap(sanitizeGarment(row))
                let piece = try XCTUnwrap(sanitizePieces(["pieces":[row]])?.first)
                let slot = try XCTUnwrap(sanitizeLook(["slots":[row]])?.slots.first)
                XCTAssertEqual(garment.layers, [expected])
                XCTAssertEqual(piece.layers, [expected])
                XCTAssertEqual(slot.layer, expected)
                if corrected {
                    XCTAssertTrue(garment.needsLayerConfirmation)
                    XCTAssertTrue(piece.needsLayerConfirmation)
                    XCTAssertTrue(slot.needsLayerConfirmation)
                }
            }
        }
    }

    func testMissingStylesRequireUnambiguousBoxesAndRecheckLayers() throws {
        let left: [String:Any] = ["color":"白色","layer":"inner","bbox":[0,0,0.4,1]]
        let right: [String:Any] = ["color":"黑色","layer":"bottom","bbox":[0.5,0,0.5,1]]
        let primary = try XCTUnwrap(sanitizePieces(["pieces":[left, right]]))
        let shirt = ["style":"衬衫", "bbox":"[0,0,400,1000]", "color":"红色", "layer":"outer"]
        let pants = ["style":"西裤", "bbox":"[500,0,1000,1000]"]
        var expected = primary
        expected[0].styleType = "衬衫"
        expected[1].styleType = "西裤"
        XCTAssertEqual(fillingMissingStyles(primary, from:["pieces":[pants,shirt]]), expected)
        XCTAssertEqual(fillingMissingStyles(primary, from:["pieces":[shirt,shirt]]), primary)
        XCTAssertEqual(fillingMissingStyles([primary[0],primary[0]], from:["pieces":[shirt]]), [primary[0],primary[0]])
        XCTAssertEqual(fillingMissingStyles(primary, from:["pieces":[["style":"衬衫"]]]), primary)
        expected[0].styleType = "原款"
        XCTAssertEqual(fillingMissingStyles(expected, from:["pieces":[shirt]]), expected)
        let unknown: [String:Any] = ["layer":"outer", "color":"白色", "fit":"宽松", "bbox":[0,0,1,1]]
        let original = try XCTUnwrap(sanitizePieces(["pieces":[unknown]]))
        let answer = ["style":"T恤", "layer":"mid", "color":"红色", "bbox":"[0,0,1000,1000]"]
        var corrected = original
        corrected[0].styleType = "T恤"
        corrected[0].layers = ["inner"]
        corrected[0].needsLayerConfirmation = true
        XCTAssertEqual(fillingMissingStyles(original, from:["pieces":[answer]]), corrected)
    }

    func testCompactForegroundRowsAndDamagedWrapper() throws {
        let fields = #"[[10,20,510,620,"草帽","米色","accessory"],[600,50,990,900,"衬衫","白色","inner"]]"#
        let parsed = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces(fields))
        let rows = try XCTUnwrap(sanitizePieces(parsed))
        XCTAssertEqual(rows.map(\.styleType), ["草帽", "衬衫"])
        XCTAssertEqual(rows[0].bbox, [0.01,0.02,0.5,0.6])
        let raw = #"{"pieces":[{"style_type":"夹克","bbox_2d":[10,20,510,620]},"{"bad]}"#
        let broken = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces(raw))
        let partial = try XCTUnwrap(sanitizePieces(broken))
        XCTAssertEqual(partial.first?.styleType, "夹克")
        XCTAssertTrue(partial[0].sourceCount > partial.count)
        XCTAssertEqual(partial[0].bbox, rows[0].bbox)
        XCTAssertEqual(sanitizePieces(broken, keepPartial: true, photoDelete: true)?.first?.bbox, [])
    }

    func testFillingStylesRejectsConflictingCategories() throws {
        for (layer, style) in [("mid","毛巾"), ("accessory","毛巾"), ("shoes","手提包"),
                               ("bottom","夹克"), ("accessory","牛仔裤"), ("outer","短裙")] {
            let row: [String: Any] = ["layer":layer, "bbox":[0,0,1,1]]
            let pieces = try XCTUnwrap(sanitizePieces(["pieces":[row]]))
            let fill: [String: Any] = ["style":style, "bbox":[0,0,1000,1000]]
            XCTAssertEqual(fillingMissingStyles(pieces, from:["pieces":[fill]]), pieces)
        }
    }

    func testPresetFillRequiresCompatibleClothing() throws {
        for layer in ["shoes", "bag", "accessory", "bottom", "inner", ""] {
            let row: [String: Any] = ["layer":layer, "color":"白色", "bbox":[0,0,1,1]]
            let pieces = try XCTUnwrap(sanitizePieces(["pieces":[row]]))
            func fill(_ style: String) -> [RecognizedPiece] {
                let answer: [String: Any] = ["style":style, "layer":layer, "bbox":[0,0,1000,1000]]
                return fillingMissingStyles(pieces, from:["pieces":[answer]])
            }
            for style in ["抱枕", "毛毯", "水杯", "玩偶", "毛巾", "不明物体"] {
                XCTAssertEqual(fill(style), pieces, layer + style)
            }
            for style in ["短款上衣", "上衣", "西装", "连帽衫", "衬衣", "连衣裙", "连体短裤", "背带裤", "romper", "POLO衫"] {
                if layer == "inner" || layer.isEmpty {
                    XCTAssertEqual(fill(style).first?.styleType, style == "romper" ? "连体短裤" : style)
                } else {
                    XCTAssertEqual(fill(style), pieces, layer + style)
                }
            }
        }
    }

    func testPresetMixedStyleKeepsChineseAndConventionalLetters() {
        for (input, expected) in [("LOGO印花T恤","印花T恤"), ("oversize衬衫","衬衫"),
                                  ("NIKE运动鞋","运动鞋"), ("JK百褶裙","百褶裙"), ("T恤(T-shirt)","T恤"),
                                  ("LOGO印花POLO衫","印花POLO衫"), ("POLO领T恤","POLO领T恤"),
                                  ("V领针织开衫","V领针织开衫"), ("A字裙","A字裙"), ("polo shirt","POLO衫")] {
            let row = ["style":input, "color":"白色", "layer":"inner"]
            XCTAssertEqual(sanitizeGarment(row)?.styleType, expected, input)
            XCTAssertEqual(sanitizePieces(["pieces":[row]])?.first?.styleType, expected, input)
            XCTAssertEqual(sanitizeLook(["slots":[row]])?.slots.first?.styleType, expected, input)
            XCTAssertEqual(sanitizeGarment(row, keepPartial:false)?.styleType, input)
            if input != "polo shirt" {
                XCTAssertEqual(sanitizePieces(["pieces":[row]], keepPartial:true, photoDelete:true)?.first?.styleType, input)
            }
        }
    }

    func testMixedNameKeepsShortMarkersAndRejectsModifierAlone() {
        for input in ["简约 T 恤", "基础圆领 T 恤", "圆领短袖 T 恤", "POLO 衫",
                      "V字领毛衣", "V型领T恤", "A型半身裙", "T字带凉鞋", "圆领T", "3D印花T恤", "H&M衬衫"] {
            let row = ["style": input, "color": "白色", "layer": "outer"]
            let garment = sanitizeGarment(row)
            XCTAssertEqual(garment?.styleType, input.replacingOccurrences(of: "T 恤", with: "T恤")
                .replacingOccurrences(of: "POLO 衫", with: "POLO衫"), input)
            if input.hasSuffix("恤") { XCTAssertEqual(garment?.layers, ["inner"], input) }
        }
        for (input, expected) in [("V-neck毛衣", "毛衣"), ("A-line半身裙", "半身裙"),
                                  ("T-shirt短袖", "短袖"), ("Levi's牛仔裤", "牛仔裤"),
                                  ("衬衫(oversize, white)", "衬衫"), ("T恤 / T-shirt", "T恤")] {
            XCTAssertEqual(localizedStyle(input, cleanMixed: true), expected, input)
        }
        for input in ["经典 trench", "休闲 oversized", "经典 (coat)"] {
            let row = ["style": input, "color": "白色", "layer": "outer"]
            XCTAssertEqual(sanitizeGarment(row)?.styleType, "", input)
            XCTAssertEqual(sanitizeGarment(row, keepPartial: false)?.styleType, input)
        }
    }

    func testCommonFillNamesRequireCompatibleCategory() throws {
        let groups = [
            "accessory": ["领带", "领结", "披肩", "发箍", "发带", "胸针", "手环", "口罩", "发夹", "胸花", "shawl", "bow tie", "草编宽边帽（带装饰带）"],
            "shoes": ["凉拖", "人字拖", "flip flops", "玛丽珍"],
            "bag": ["帆布袋", "购物袋", "托特"],
            "outer": ["冲锋衣", "皮衣", "防晒衣", "西服", "斗篷", "raincoat", "皮草", "披风", "棉袄"],
            "mid": ["罩衫", "雪纺衫", "毛衫", "旗袍", "礼服裙"],
            "inner": ["内衣", "睡袍", "睡衣", "泳衣", "文胸", "圆领短袖T恤（带胸袋）"]
        ]
        for (layer, names) in groups {
            for name in names {
                let fill: [String: Any] = ["style": name, "bbox": [0, 0, 1000, 1000]]
                for original in [layer, layer == "bag" ? "shoes" : "bag"] {
                    let row: [String: Any] = ["layer": original, "bbox": [0, 0, 1, 1]]
                    let pieces = try XCTUnwrap(sanitizePieces(["pieces": [row]]))
                    let result = fillingMissingStyles(pieces, from: ["pieces": [fill]])
                    XCTAssertEqual(result.first?.styleType.isEmpty, original != layer, name)
                }
            }
        }
    }

    func testEveningDressKeepsReportedLayer() {
        for layer in ["inner", "mid", "outer", "bottom"] {
            let row = ["style": "礼服裙", "color": "白色", "layer": layer]
            XCTAssertEqual(sanitizeGarment(row)?.layers, [layer])
            XCTAssertEqual(sanitizePieces(["pieces": [row]])?.first?.layers, [layer])
        }
    }

    func testRomperDoesNotInferBottom() {
        for style in ["romper", "连体短裤", "连身长裤", "连体裙"] {
            let row = ["style":style, "color":"白色"]
            XCTAssertEqual(sanitizeGarment(row)?.layers, [], style)
            XCTAssertEqual(sanitizePieces(["pieces":[row]])?.first?.layers, [], style)
        }
        let row = ["style":"连体短裤", "color":"白色"]
        XCTAssertEqual(sanitizePieces(["pieces":[row]], keepPartial:true, photoDelete:true)?.first?.layers, ["bottom"])
        XCTAssertEqual(sanitizeGarment(row, keepPartial:false)?.layers, ["bottom"])
    }

    func testCheckVisibleInnerOnlyForOpenableTop() throws {
        let cardigan = ["layer":"mid","style":"开衫毛衣","color":"深灰色"]
        let shirt = ["layer":"inner","style":"圆领T恤","color":"白色"]
        var look = try XCTUnwrap(sanitizeLook(["slots":[cardigan]]))
        XCTAssertTrue(look.needsInnerCheck)
        look.addInnerSlot(nil)
        XCTAssertTrue(look.possibleOmissions)
        look.addInnerSlot(sanitizeLook(["slots":[cardigan]]))
        XCTAssertEqual(look.slots.count, 1)
        look.addInnerSlot(sanitizeLook(["slots":[shirt]]))
        XCTAssertEqual(look.slots.map(\.styleType), ["开衫毛衣", "圆领T恤"])
        XCTAssertFalse(look.possibleOmissions)
        XCTAssertFalse(look.needsInnerCheck)
        for style in ["毛衣","连帽卫衣","短袖毛衣","针织衫"] {
            let pullOver = try XCTUnwrap(sanitizeLook(["slots":[["style":style,"layer":"mid"]]]))
            XCTAssertFalse(pullOver.needsInnerCheck)
        }
        let existing = try XCTUnwrap(sanitizeLook(["slots":[cardigan, ["style":"衬衫","layer":"mid"]]]))
        XCTAssertFalse(existing.needsInnerCheck)
    }

    func testUpperRecheckKeepsPrimaryAndWarnsOnlyIfUnresolved() throws {
        let pants = ["layer":"bottom","style":"牛仔裤","color":"蓝色"]
        let upper = ["layer":"outer","style":"衬衫","color":"白色"]
        let initial = try XCTUnwrap(sanitizeLook(["slots":[pants], "season":"summer"]))
        XCTAssertTrue(initial.needsUpperCheck)
        var unresolved = initial
        unresolved.addUpperSlots(nil)
        XCTAssertTrue(unresolved.possibleOmissions)
        XCTAssertEqual(unresolved.slots, initial.slots)
        var recovered = initial
        recovered.addUpperSlots(sanitizeLook(["slots":[pants,upper,upper], "season":"winter"]))
        XCTAssertEqual(recovered.season, "summer")
        XCTAssertEqual(recovered.slots.map(\.styleType), ["牛仔裤","衬衫"])
        XCTAssertEqual(recovered.slots.last?.layer, "inner")
        XCTAssertTrue(recovered.possibleOmissions)
        XCTAssertEqual(recovered.sourceCount, 3)
        XCTAssertTrue(!recovered.needsUpperCheck)
        var uncertain = try XCTUnwrap(sanitizeLook(["slots":[pants,["style":"罩衫"]]]))
        uncertain.addUpperSlots(sanitizeLook(["slots":[["style":"罩衫","layer":"outer","color":"蓝色"]]]))
        XCTAssertEqual(uncertain.slots.count, 2)
        XCTAssertTrue(!uncertain.needsUpperCheck)
        XCTAssertTrue(!uncertain.possibleOmissions)
        var ambiguous = try XCTUnwrap(sanitizeLook(["slots":[pants, ["style":"短袖上衣","layer":"上装","color":"白色"]]]))
        XCTAssertTrue(!ambiguous.needsUpperCheck)
        let tee = ["style":"短袖T恤", "layer":"inner", "color":"白色"]
        ambiguous.addUpperSlots(sanitizeLook(["slots":[tee]]))
        XCTAssertEqual(ambiguous.slots.map(\.layer), ["bottom",""])
        var repeated = initial
        let knit = ["style":"针织短袖", "layer":"mid", "color":"白色"]
        let jacket = ["style":"衬衫式外套", "layer":"outer", "color":"白色"]
        let dark = ["style":"针织短袖", "layer":"mid", "color":"黑色"]
        repeated.addUpperSlots(sanitizeLook(["slots":[tee,knit,upper,jacket,dark]]))
        XCTAssertEqual(repeated.slots.map(\.styleType), ["牛仔裤","短袖T恤","衬衫","针织短袖"])
        XCTAssertTrue(repeated.possibleOmissions)
        for style in ["吊带裙", "连衣裙", "连体衣", "连体裤", "连身裙", "T恤裙", "连体短裤", "连身长裤"] {
            let suit = try XCTUnwrap(sanitizeLook(["slots":[pants,["style":style,"layer":"bottom"]]]))
            XCTAssertTrue(!suit.needsUpperCheck)
        }
    }

    func testUpperRecheckKeepsDifferentOrMissingColorsAndWarnsOnMerges() throws {
        let shorts = ["layer": "bottom", "style": "短裤", "color": "黑色"]
        let primary = try XCTUnwrap(sanitizeLook(["slots": [shorts]]))
        func recheck(_ first: String, _ color: String, _ second: String, _ otherColor: String) throws -> RecognizedLook {
            let answer = try XCTUnwrap(sanitizeLook(["slots": [
                ["layer": "inner", "style": first, "color": color],
                ["layer": "outer", "style": second, "color": otherColor]
            ]]))
            var look = primary
            look.addUpperSlots(answer)
            XCTAssertEqual(look.sourceCount, 3)
            return look
        }
        for (style, color, otherColor) in [("衬衫", "白色", "蓝色"), ("T恤", "白色", "黑色"),
                                          ("衬衫", "", ""), ("衬衫", "白色", "")] {
            let look = try recheck(style, color, style, otherColor)
            XCTAssertEqual(look.slots.map(\.styleType), ["短裤", style, style])
            XCTAssertEqual(look.slots.map(\.colorName), ["黑色", color, ColorEngine.presetName(otherColor) ?? otherColor])
            XCTAssertTrue(!look.possibleOmissions)
        }
        for (style, other, color) in [("衬衫", "衬衫式外套", "白色"), ("夹克", "牛仔外套", "蓝色")] {
            let look = try recheck(style, color, other, color)
            XCTAssertEqual(look.slots.map(\.styleType), ["短裤", style])
            XCTAssertTrue(look.possibleOmissions)
        }
    }

    func testVisionFailureStageTagsStayCompact() {
        XCTAssertEqual(VisionFailureStage.network.promptTag, "［网络］")
        XCTAssertEqual(VisionFailureStage.timeout.promptTag, "［超时］")
        XCTAssertEqual(VisionFailureStage.parse.promptTag, "［解析］")
        XCTAssertEqual(VisionFailureStage.validation.promptTag, "［校验］")
        XCTAssertEqual(VisionFailureStage.unknown.promptTag, "")
    }
}
