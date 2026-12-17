import SwiftUI

#if DEBUG && targetEnvironment(simulator)
import UIKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum AcceptanceFixture {
    static var scenario: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--ootd-ui-acceptance"),
              arguments.indices.contains(flag + 1) else { return nil }
        return arguments[flag + 1]
    }

    static func catalog(_ scenario: String) -> Catalog {
        let media = MediaStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("OOTDAcceptance-" + UUID().uuidString, isDirectory: true))
        do {
            try media.prepare()
            let store = try LocalStore.inMemory(media: media)
            store.saveSeason("spring_autumn")
            let book = Catalog(store: store, media: media)
            book.ingest.serviceOverride = FixtureVision(scenario: scenario)
            // 本机「多件平铺」提示：只有 group_ 前缀（多件平铺夹具）的场景注入替身，等价「已启用」。
            if fixturePrefix(for: scenario) == "group_" {
                book.ingest.multiFlatDetector = FixtureMultiFlatDetector()
            }
            try seed(scenario, store: store, media: media)
            book.reload()
            return book
        } catch {
            preconditionFailure("UI acceptance fixture setup failed: \(error)")
        }
    }

    /// 优先读真实验收测试图（`ios/OOTDUITests/Fixtures`，由
    /// `OOTD_ACCEPTANCE_FIXTURES` 环境变量给出目录）：按 scenario 选前缀（见 6.5 场景表），
    /// 目录缺失、读不到或数量不足时回退到下面的条纹占位图，保证不崩。
    static func photos(_ count: Int) -> [Data] {
        if let real = fixturePhotos(prefix: fixturePrefix(for: scenario), count: count) {
            return real
        }
        return stripedPhotos(count)
    }

    /// 验收场景 → fixtures 文件名前缀（规格 6.5）。
    static func fixturePrefix(for scenario: String?) -> String {
        switch scenario {
        case "look", "retry", "slow": return "insp_"
        case "split", "split-retry", "multi", "multi-delete": return "group_"
        case "border": return "border_"
        default: return "item_"
        }
    }

    /// 从夹具目录按前缀顺序读真实 JPEG 字节；count > 文件数时循环取用。任一步失败返回 nil。
    private static func fixturePhotos(prefix: String, count: Int) -> [Data]? {
        guard count > 0,
              let dir = ProcessInfo.processInfo.environment["OOTD_ACCEPTANCE_FIXTURES"],
              !dir.isEmpty else { return nil }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
        let files = names.filter { $0.hasPrefix(prefix) && $0.lowercased().hasSuffix(".jpg") }.sorted()
        guard !files.isEmpty else { return nil }
        var result = [Data]()
        for index in 0..<count {
            let name = files[index % files.count]
            guard let data = try? Data(contentsOf: url.appendingPathComponent(name)),
                  !data.isEmpty else { return nil }
            result.append(data)
        }
        return result
    }

    /// 兜底占位图：蓝/橙条纹 + EXIF orientation 6（夹具目录不可用或数量不足时使用）。
    private static func stripedPhotos(_ count: Int) -> [Data] {
        (0..<count).map { index in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = CGSize(width: 1800, height: 1200 + 120 * Double(index))
            let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                // After EXIF rotation the two bands become top and bottom subjects.
                for (offset, color) in [(180.0, UIColor.systemBlue), (990.0, UIColor.systemOrange)] {
                    color.setFill()
                    ctx.fill(CGRect(x: offset, y: 120, width: 630, height: size.height - 240))
                    UIColor.black.setFill()
                    for stripe in 0..<10 {
                        ctx.fill(CGRect(x: offset + 15 + Double(stripe) * 60, y: 120,
                                        width: 20, height: size.height - 240))
                    }
                }
            }
            let buffer = NSMutableData()
            guard let cgImage = image.cgImage,
                  let destination = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
            else { preconditionFailure("Unable to encode UI acceptance photo") }
            CGImageDestinationAddImage(destination, cgImage, [kCGImagePropertyOrientation: 6] as CFDictionary)
            precondition(CGImageDestinationFinalize(destination))
            return buffer as Data
        }
    }

    // MARK: - 种子数据（规格 6.5）

    /// 验收模式的内存库按场景放入种子；没有种子的场景保持空库。
    private static func seed(_ scenario: String, store: LocalStore, media: MediaStore) throws {
        switch scenario {
        case "multi-delete":
            try seedWardrobe(store, media: media)
        case "trash-seed":
            try seedWardrobe(store, media: media)
            try seedLooks(store, media: media)
            try seedTrash(store, media: media)
        case "trip-seed":
            try seedTripWardrobe(store, media: media)
            try seedTripLooks(store, media: media)
        default:
            break
        }
    }

    /// 6.5 / U6 的固定衣橱：黑大衣 A、黑大衣 B（相似款）、酒红上装、驼色下装、白衬衫。
    private static func seedWardrobe(_ store: LocalStore, media: MediaStore) throws {
        let data = seedJPEG()
        try insertItem(store, media: media, data: data, id: "seed_black_coat_a",
                       styleType: "大衣", layers: ["outer"], colorName: "黑色")
        try insertItem(store, media: media, data: data, id: "seed_black_coat_b",
                       styleType: "大衣", layers: ["outer"], colorName: "黑色")
        try insertItem(store, media: media, data: data, id: "seed_wine_top",
                       styleType: "针织衫", layers: ["inner"], colorName: "酒红色")
        try insertItem(store, media: media, data: data, id: "seed_camel_bottom",
                       styleType: "休闲裤", layers: ["bottom"], colorName: "驼色")
        try insertItem(store, media: media, data: data, id: "seed_white_shirt",
                       styleType: "衬衫", layers: ["inner"], colorName: "白色")
    }

    /// U4/U5 的灵感：2 套，其中一套含对黑大衣 A 的手动指定。
    private static func seedLooks(_ store: LocalStore, media: MediaStore) throws {
        let data = seedJPEG()
        try insertLook(store, media: media, data: data, id: "seed_look_auto", season: "spring_autumn", slots: [
            seedSlot("seed_look_auto_outer", "outer", "大衣", "黑色"),
            seedSlot("seed_look_auto_inner", "inner", "衬衫", "白色"),
        ])
        try insertLook(store, media: media, data: data, id: "seed_look_manual", season: "spring_autumn", slots: [
            seedSlot("seed_look_manual_outer", "outer", "大衣", "黑色",
                     override: .manual("seed_black_coat_a")),
            seedSlot("seed_look_manual_inner", "inner", "针织衫", "酒红色"),
        ])
    }

    /// 6.5 `trash-seed`：回收站里 2 件已删单品，剩 3 天与 20 天各一件。
    private static func seedTrash(_ store: LocalStore, media: MediaStore) throws {
        let data = seedJPEG()
        try insertItem(store, media: media, data: data, id: "seed_trash_gray_sweater",
                       styleType: "毛衣", layers: ["mid"], colorName: "深灰色")
        try insertItem(store, media: media, data: data, id: "seed_trash_black_trousers",
                       styleType: "西裤", layers: ["bottom"], colorName: "黑色")
        try store.deleteItems(ids: ["seed_trash_gray_sweater"],
                              source: TrashSource.app.rawValue,
                              now: Date().addingTimeInterval(-27 * 86400))
        try store.deleteItems(ids: ["seed_trash_black_trousers"],
                              source: TrashSource.app.rawValue,
                              now: Date().addingTimeInterval(-10 * 86400))
    }

    /// 6.5 `trip-seed` 的固定出游衣橱：黑大衣 A/B、各色系单品（藏青/蓝/白/驼/黑/军绿）。
    private static func seedTripWardrobe(_ store: LocalStore, media: MediaStore) throws {
        let data = seedJPEG()
        try insertItem(store, media: media, data: data, id: "seed_black_coat_a",
                       styleType: "大衣", layers: ["outer"], colorName: "黑色")
        try insertItem(store, media: media, data: data, id: "seed_black_coat_b",
                       styleType: "大衣", layers: ["outer"], colorName: "黑色")
        try insertItem(store, media: media, data: data, id: "seed_navy_top",
                       styleType: "针织衫", layers: ["inner"], colorName: "藏青色")
        try insertItem(store, media: media, data: data, id: "seed_denim_bottom",
                       styleType: "牛仔裤", layers: ["bottom"], colorName: "牛仔蓝")
        try insertItem(store, media: media, data: data, id: "seed_white_shirt",
                       styleType: "衬衫", layers: ["inner"], colorName: "白色")
        try insertItem(store, media: media, data: data, id: "seed_camel_bottom",
                       styleType: "休闲裤", layers: ["bottom"], colorName: "驼色")
        try insertItem(store, media: media, data: data, id: "seed_black_shoes",
                       styleType: "运动鞋", layers: ["shoes"], colorName: "黑色")
        try insertItem(store, media: media, data: data, id: "seed_white_bag",
                       styleType: "托特包", layers: ["bag"], colorName: "白色")
        // 军绿色只出现在缺件灵感里：衣橱里这件的层是外层，但灵感要的是中层夹克，用来造「缺件」。
        try insertItem(store, media: media, data: data, id: "seed_olive_outer",
                       styleType: "夹克", layers: ["outer"], colorName: "军绿色")
    }

    /// 6.5 `trip-seed` 的灵感：齐全 2 套、缺件 1 套、零匹配 1 套、手动指定 1 套，另加一套冬季灵感。
    private static func seedTripLooks(_ store: LocalStore, media: MediaStore) throws {
        let data = seedJPEG()
        // 齐全 1：外黑大衣 + 白衬衫 + 牛仔蓝牛仔裤 + 黑运动鞋，4 个槽位都能匹配。
        try insertLook(store, media: media, data: data, id: "seed_look_complete_1", season: "spring_autumn", slots: [
            seedSlot("seed_look_complete_1_outer", "outer", "大衣", "黑色"),
            seedSlot("seed_look_complete_1_inner", "inner", "衬衫", "白色"),
            seedSlot("seed_look_complete_1_bottom", "bottom", "牛仔裤", "牛仔蓝"),
            seedSlot("seed_look_complete_1_shoes", "shoes", "运动鞋", "黑色"),
        ])
        // 齐全 2：藏青针织衫 + 驼色休闲裤。
        try insertLook(store, media: media, data: data, id: "seed_look_complete_2", season: "spring_autumn", slots: [
            seedSlot("seed_look_complete_2_inner", "inner", "针织衫", "藏青色"),
            seedSlot("seed_look_complete_2_bottom", "bottom", "休闲裤", "驼色"),
        ])
        // 缺件：军绿色夹克（衣橱里军绿色是外层大衣，中层夹克没有）+ 白衬衫。
        try insertLook(store, media: media, data: data, id: "seed_look_missing", season: "spring_autumn", slots: [
            seedSlot("seed_look_missing_mid", "mid", "夹克", "军绿色"),
            seedSlot("seed_look_missing_inner", "inner", "衬衫", "白色"),
        ])
        // 零匹配：浅蓝卫衣 + 米白半身裙，衣橱里没有任何能匹配的单品。
        try insertLook(store, media: media, data: data, id: "seed_look_zero", season: "spring_autumn", slots: [
            seedSlot("seed_look_zero_mid", "mid", "卫衣", "浅蓝色"),
            seedSlot("seed_look_zero_bottom", "bottom", "半身裙", "米白色"),
        ])
        // 手动指定：外黑大衣手动指到 A（与 B 是相似款），用来看「调整灵感」与找回不恢复手动指定。
        try insertLook(store, media: media, data: data, id: "seed_look_manual", season: "spring_autumn", slots: [
            seedSlot("seed_look_manual_outer", "outer", "大衣", "黑色",
                     override: .manual("seed_black_coat_a")),
            seedSlot("seed_look_manual_inner", "inner", "针织衫", "藏青色"),
        ])
        // 冬季灵感：切季度后只剩这一套（U7「切季度清空」）。
        try insertLook(store, media: media, data: data, id: "seed_look_winter", season: "winter", slots: [
            seedSlot("seed_look_winter_outer", "outer", "大衣", "黑色"),
            seedSlot("seed_look_winter_inner", "inner", "针织衫", "深灰色"),
            seedSlot("seed_look_winter_bottom", "bottom", "休闲裤", "黑色"),
        ])
    }

    // MARK: - 种子工具

    private static func seedSlot(_ id: String, _ layer: String, _ styleType: String, _ colorName: String,
                                 override: SlotOverride = .auto) -> SlotDraft {
        SlotDraft(id: id,
                  layer: layer,
                  styleType: styleType,
                  fit: "常规",
                  colorName: colorName,
                  colorHex: ColorEngine.palette[colorName] ?? "",
                  override: override)
    }

    private static func insertItem(_ store: LocalStore,
                                   media: MediaStore,
                                   data: Data,
                                   id: String,
                                   styleType: String,
                                   layers: [String],
                                   colorName: String) throws {
        let paths = writeSeedMedia(id, media: media, data: data)
        try store.insertItem(ItemDraft(id: id,
                                       styleType: styleType,
                                       fit: "常规",
                                       layers: layers,
                                       colorName: colorName,
                                       colorHex: ColorEngine.palette[colorName] ?? "",
                                       originalImagePath: paths?.original ?? "Media/originals/\(id).jpg",
                                       previewImagePath: paths?.preview ?? "Media/previews/\(id).jpg",
                                       thumbImagePath: paths?.thumb ?? "Media/thumbs/\(id).jpg"))
    }

    private static func insertLook(_ store: LocalStore,
                                   media: MediaStore,
                                   data: Data,
                                   id: String,
                                   season: String,
                                   slots: [SlotDraft]) throws {
        let paths = writeSeedMedia(id, media: media, data: data)
        _ = try store.insertLook(LookDraft(id: id,
                                           season: season,
                                           coverImagePath: paths?.original ?? "Media/originals/\(id).jpg",
                                           previewImagePath: paths?.preview ?? "Media/previews/\(id).jpg",
                                           thumbImagePath: paths?.thumb ?? "Media/thumbs/\(id).jpg",
                                           slots: slots))
    }

    private static func writeSeedMedia(_ id: String, media: MediaStore, data: Data) -> MediaPaths? {
        guard let original = try? media.writeTempJPEG(data, prefix: id + "-original"),
              let preview = try? media.writeTempJPEG(data, prefix: id + "-preview"),
              let thumb = try? media.writeTempJPEG(data, prefix: id + "-thumb") else { return nil }
        return try? media.finalize(prepared: PreparedPhoto(id: id,
                                                           originalURL: original,
                                                           previewURL: preview,
                                                           thumbURL: thumb))
    }

    /// 种子图：可解码的小 JPEG，保证验收里卡片能真的出图（不是占位图标）。
    private static func seedJPEG() -> Data {
        let size = CGSize(width: 240, height: 320)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 243 / 255, green: 241 / 255, blue: 236 / 255, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 16, y: 16, width: size.width - 32, height: size.height - 32))
        }
        return image.jpegData(compressionQuality: 0.7) ?? Data()
    }
}

/// 验收替身：注入场景即代表「本机多件平铺检测器已启用」（规格 6.5 的 group_ 场景）。
private struct FixtureMultiFlatDetector: LocalMultiFlatDetector {
    func isMultiFlat(imageData: Data) async -> Bool { !imageData.isEmpty }
}

private actor FixtureVision: VisionService {
    let scenario: String
    private var classifications = 0
    private var looks = 0
    private var splits = 0

    init(scenario: String) { self.scenario = scenario }

    func classify(imageData: Data) async -> ClassifyKind {
        guard !imageData.isEmpty else { return .unknown }
        classifications += 1
        switch scenario {
        case "look": return .look
        case "retry": return classifications == 1 ? .unknown : .item
        case "multi", "multi-delete": return .multi
        case "slow":
            // 验收 D06 需要稳定观察到「识别中且关闭按钮禁用」：把慢识别窗口从 4s 拉长到 8s。
            try? await Task.sleep(for: .seconds(8))
            return .unknown
        case "failure", "manual": return .unknown
        default: return .item
        }
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        guard !imageData.isEmpty else { return nil }
        return RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色",
                                 colorHex: "#fbfaf7", layers: ["inner"])
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        splits += 1
        guard !imageData.isEmpty else { return nil }
        if scenario == "split-retry", splits == 1 { return nil }
        switch scenario {
        case "multi":
            // 对应 group/add_03（无 outer）：酒红上装 / 驼色下装 / 红色配饰。
            return [
                RecognizedPiece(layers: ["inner"], styleType: "针织衫", fit: "常规", colorName: "酒红色",
                                colorHex: "#762f39", bbox: [0.06, 0.10, 0.38, 0.36]),
                RecognizedPiece(layers: ["bottom"], styleType: "休闲裤", fit: "常规", colorName: "驼色",
                                colorHex: "#b08256", bbox: [0.50, 0.12, 0.40, 0.44]),
                RecognizedPiece(layers: ["accessory"], styleType: "围巾", fit: "常规", colorName: "酒红色",
                                colorHex: "#762f39", bbox: [0.16, 0.58, 0.30, 0.30]),
            ]
        case "multi-delete":
            // 对应 group/delete_01：黑大衣（立领双排扣）/ 酒红上装 / 驼色下装，bbox 固定。
            return [
                RecognizedPiece(layers: ["outer"], styleType: "立领双排扣", fit: "宽松", colorName: "黑色",
                                colorHex: "#26262a", bbox: [0.06, 0.06, 0.40, 0.42]),
                RecognizedPiece(layers: ["inner"], styleType: "针织衫", fit: "常规", colorName: "酒红色",
                                colorHex: "#762f39", bbox: [0.52, 0.08, 0.36, 0.36]),
                RecognizedPiece(layers: ["bottom"], styleType: "休闲裤", fit: "常规", colorName: "驼色",
                                colorHex: "#b08256", bbox: [0.22, 0.54, 0.50, 0.38]),
            ]
        default:
            // S1C/S5C 的 2 件：夹克 + 牛仔裤。
            return [
                RecognizedPiece(layers: ["outer"], styleType: "夹克", fit: "宽松", colorName: "藏青色",
                                colorHex: "#2a3854", bbox: [0.12, 0.1, 0.70, 0.35]),
                RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "直筒", colorName: "牛仔蓝",
                                colorHex: "#5f82aa", bbox: [0.12, 0.55, 0.70, 0.35]),
            ]
        }
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        guard !imageData.isEmpty else { return nil }
        switch scenario {
        case "failure", "manual": return nil
        case "slow":
            try? await Task.sleep(for: .seconds(8))
            return nil
        case "retry":
            looks += 1
            guard looks > 1 else { return nil }
        default:
            break
        }
        return RecognizedLook(season: "spring_autumn", slots: [
            RecognizedSlot(layer: "outer", styleType: "夹克", fit: "宽松",
                           colorName: "藏青色", colorHex: "#2a3854"),
            RecognizedSlot(layer: "inner", styleType: "衬衫", fit: "常规",
                           colorName: "白色", colorHex: "#fbfaf7"),
        ])
    }

    func testConnection() async -> VisionTestResult { .unsupported }
}
#endif

extension View {
    @ViewBuilder @MainActor
    func acceptancePixels(_ image: UIImage?, zoomScale: CGFloat? = nil) -> some View {
        #if DEBUG && targetEnvironment(simulator)
        if AcceptanceFixture.scenario != nil {
            if let pixels = image?.cgImage {
                let dimensions = "\(pixels.width)x\(pixels.height)"
                let zoom = zoomScale.map { "@\(String(format: "%.2f", Double($0)))" } ?? ""
                accessibilityValue(dimensions + zoom)
            } else {
                accessibilityValue("loading")
            }
        } else { self }
        #else
        self
        #endif
    }

    @ViewBuilder @MainActor
    func acceptanceTemporaryFiles(_ media: MediaStore) -> some View {
        #if DEBUG && targetEnvironment(simulator)
        if AcceptanceFixture.scenario != nil {
            let files = try? FileManager.default.contentsOfDirectory(atPath: media.tmpRoot.path)
            accessibilityIdentifier("acceptance-temp-files")
                .accessibilityValue(files.map { "tmp:\($0.count)" } ?? "tmp:error")
        } else { self }
        #else
        self
        #endif
    }
}