import SwiftUI

#if DEBUG && targetEnvironment(simulator)
import Dispatch
import SwiftData
import UIKit

@MainActor
enum AcceptanceFixture {
    static var scenario: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--ootd-ui-acceptance"),
              arguments.indices.contains(flag + 1) else { return nil }
        return arguments[flag + 1]
    }

    static let backupEvidenceID: UUID? = {
        let environment = ProcessInfo.processInfo.environment
        guard scenario == "trip-seed", environment["OOTD_WALKTHROUGH"] == "1" else { return nil }
        return environment["OOTD_WALK_BACKUP_EVIDENCE"].flatMap(UUID.init(uuidString:))
    }()

    private struct BackupRestoreEvidence: Encodable {
        let runID: UUID
        let archiveName: String
        let archiveSHA256: String?
        let importedIDs: [String]
        var persistedIDs: [String]?
        var persistedWinterLookIDs: [String]?
        var restoreCompletedUptimeNs: UInt64?
        var readError: String?
    }

    static func captureBackupRestore(_ data: BackupData, from archive: URL, sha256: String?, media: MediaStore) {
        guard let runID = backupEvidenceID else { return }
        var evidence = BackupRestoreEvidence(runID: runID, archiveName: archive.lastPathComponent,
                                             archiveSHA256: sha256, importedIDs: data.wardrobeItems.map(\.id))
        do {
            let configuration = ModelConfiguration(url: media.storeURL, allowsSave: false, cloudKitDatabase: .none)
            let container = try ModelContainer(for: Schema(versionedSchema: OOTDSchemaV2.self),
                                               migrationPlan: OOTDMigrationPlan.self,
                                               configurations: [configuration])
            let reader = ModelContext(container)
            var fetch = FetchDescriptor<WardrobeItemEntity>()
            fetch.includePendingChanges = false
            evidence.persistedIDs = try reader.fetch(fetch).map(\.id).sorted()
            var looks = FetchDescriptor<LookEntity>()
            looks.includePendingChanges = false
            evidence.persistedWinterLookIDs = try reader.fetch(looks)
                .filter { $0.season == "winter" }.map(\.id).sorted()
            evidence.restoreCompletedUptimeNs = DispatchTime.now().uptimeNanoseconds
        } catch {
            evidence.readError = String(describing: error)
        }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-backup-restore-\(runID.uuidString).json")
        do {
            try JSONEncoder().encode(evidence).write(to: output, options: .atomic)
        } catch {
            NSLog("OOTD backup evidence write failed: %@", String(describing: error))
        }
    }

    /// 手指按住满一秒后由逐帧采样置真，重试结果此时才返回。
    static var retryHeld = false
    // 仅供静止保位用例：XCUITest 取完重试前的行坐标，再点标题放出结果。
    static var retryMeasured = false

    /// 走查开关，名字统一以 `OOTD_WALK_` 开头。发版前按这个前缀在正式包里查，应为 0 处。
    enum Switch {
        private static var values: [String: String] { ProcessInfo.processInfo.environment }
        /// 已拆分的照片点「重新识别」时数出 1 件。
        static var recheckSingle: Bool { values["OOTD_WALK_RECHECK_SINGLE"] == "1" }
        /// 单张入库的照片转成横图。
        static var landscape: Bool { values["OOTD_WALK_LANDSCAPE_PHOTO"] == "1" }
        /// 单张入库的预览晚到的秒数。
        static var previewDelay: Double { values["OOTD_WALK_PREVIEW_DELAY"].flatMap(Double.init) ?? 0 }
        /// 单张入库的预览解码失败。
        static var previewFails: Bool { values["OOTD_WALK_PREVIEW_FAILS"] == "1" }
        /// 批删照片 1 重试时再次失败。
        static var retryFails: Bool { values["OOTD_WALK_RETRY_FAILS"] == "1" }
        /// 批删照片 1 重试的秒数，不设就按场景原来的。
        static var retryDelay: Double? { values["OOTD_WALK_RETRY_DELAY"].flatMap(Double.init) }
    }

    static func catalog(_ scenario: String) -> Catalog {
        let media = MediaStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("OOTDAcceptance-" + UUID().uuidString, isDirectory: true))
        do {
            try media.prepare()
            let store = try backupEvidenceID == nil ? LocalStore.inMemory(media: media) : LocalStore.persistent(media: media)
            store.saveSeason("spring_autumn")
            let book = Catalog(store: store, media: media)
            book.ingest.serviceOverride = FixtureVision(scenario: scenario)
            // 本机「多件平铺」提示：只有 group_ 前缀（多件平铺夹具）的场景注入替身，等价「已启用」。
            if fixturePrefix(for: scenario) == "group_" {
                book.ingest.multiFlatDetector = FixtureMultiFlatDetector()
            }
            try seed(scenario, store: store, media: media)
            book.reload()
            if scenario == "declutter-loading" {
                // 将首次读取挂起到离开场景，避免用例靠抢首帧观察转圈。
                book.firstDeclutterRead = { try await Task.sleep(for: .seconds(60)) }
            } else if scenario == "declutter-read-error" {
                book.firstDeclutterRead = { store.itemFetchFailureForTesting = AppFailure.storage }
            }
            return book
        } catch {
            preconditionFailure("UI acceptance fixture setup failed: \(error)")
        }
    }

    /// 读真实验收测试图（`ios/OOTDUITests/Fixtures`，由 `OOTD_ACCEPTANCE_FIXTURES` 给出目录）。
    ///
    /// 复审 ⑤：目录/文件异常**必须明确失败**（`preconditionFailure` 带原因），
    /// 绝不静默回退条纹占位图或换成别的前缀图——否则 UI 验收会默默测错素材。
    /// 锁图与取图口径在纯逻辑 `FixtureLibrary` 里，本机 harness 直接跑字节核验。
    static func photos(_ count: Int) -> [Data] {
        if ["look-jumpsuit", "split-jumpsuit"].contains(ProcessInfo.processInfo.environment["OOTD_WALK_SCENARIO"] ?? "") {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 640))
            let image = renderer.image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 480, height: 640))
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 140, y: 50, width: 200, height: 210))
                UIColor.systemIndigo.setFill()
                context.fill(CGRect(x: 150, y: 270, width: 180, height: 300))
            }
            guard let data = image.jpegData(compressionQuality: 0.9) else {
                preconditionFailure("Cannot generate synthetic walkthrough image")
            }
            return Array(repeating: data, count: max(0, count))
        }
        do {
            let photos = try FixtureLibrary.photos(count,
                                             scenario: ["batch-delete","batch-anchor","batch-more-anchor","batch-scroll"].contains(scenario ?? "") ? "multi-delete" : scenario,
                                             directory: ProcessInfo.processInfo.environment[FixtureLibrary.environmentKey])
            guard Switch.landscape else { return photos }
            return photos.map { data in
                guard let pixels = UIImage(data: data)?.cgImage,
                      let turned = UIImage(cgImage: pixels, scale: 1, orientation: .right).jpegData(compressionQuality: 0.9)
                else { preconditionFailure("横图夹具生成失败") }
                return turned
            }
        } catch {
            preconditionFailure("验收夹具不可用：\(error)")
        }
    }

    /// 6.5 锁定的夹具文件名（复审 ⑤）：`multi` → `group_01`、`multi-delete` → `group_02`、
    /// `border` → `border_01`。
    static func pinnedFixtureNames(for scenario: String?) -> [String] {
        FixtureLibrary.pinnedNames(for: scenario)
    }

    /// 验收场景 → fixtures 文件名前缀（规格 6.5）。
    static func fixturePrefix(for scenario: String?) -> String {
        FixtureLibrary.prefix(for: scenario)
    }

    // MARK: - 种子数据（规格 6.5）

    /// 验收库按场景放入种子；没有种子的场景保持空库。
    private static func seed(_ scenario: String, store: LocalStore, media: MediaStore) throws {
        switch scenario {
        case "batch-upload" where ProcessInfo.processInfo.environment["OOTD_WALK_WARDROBE_DUPLICATE"] != nil:
            let fixture = ProcessInfo.processInfo.environment["OOTD_WALK_WARDROBE_DUPLICATE"]
            let split = fixture == "crop"
            let index = split ? 0 : fixture == "offscreen" ? 2 : 1
            let photo = try ImagePipeline.prepare(data: photos(index + 1)[index], store: media)
            // 种子直接调用 CaptureService，没有入库页在关闭时清理原稿。
            defer {
                media.removeFiles([photo.originalURL, photo.previewURL, photo.thumbURL].map { media.relativePath(for: $0) })
            }
            var garment = Garment(layers: ["inner"], style_type: "衬衫", fit: "常规",
                                  color_name: "白色", color_hex: "#fbfaf7")
            let capture = CaptureService(store: store, media: media)
            if split {
                garment.bbox = [0.1, 0.1, 0.7, 0.6]
                _ = try capture.savePieces([garment], from: photo, fault: nil)
            } else {
                _ = try capture.saveItem(garment, from: photo, fault: nil)
            }
        case "look" where ProcessInfo.processInfo.environment["OOTD_WALK_SEED_DUPLICATES"] == "1":
            for (index, data) in photos(2).enumerated() {
                try insertLook(store, media: media, data: data, id: "duplicate-look-\(index)",
                               season: "spring_autumn", slots: [
                                seedSlot("duplicate-slot-\(index)", "inner", "衬衫", "白色")
                               ])
            }
        case "batch-delete", "batch-anchor", "batch-more-anchor", "batch-scroll":
            if ProcessInfo.processInfo.environment["OOTD_WALK_NO_CANDIDATES"] != "1" {
                try seedWardrobe(store, media: media, batch: true)
            }
        case "multi-delete":
            try seedWardrobe(store, media: media)
        case "trash-seed":
            try seedWardrobe(store, media: media)
            try seedLooks(store, media: media)
            try seedTrash(store, media: media)
        case "trip-seed" where ProcessInfo.processInfo.environment["OOTD_WALK_TRIP_COLORS"] == "1":
            // 十个色系横跨一屏，只有最右侧酒红色能生成搭配。
            let data = seedJPEG()
            for color in ColorEngine.orderedPalette {
                try insertItem(store, media: media, data: data, id: "palette_" + color.name,
                               styleType: "大衣", layers: ["outer"], colorName: color.name)
            }
            try insertLook(store, media: media, data: data, id: "palette_look", season: "spring_autumn",
                           slots: [seedSlot("palette_slot", "outer", "大衣", "酒红色", override: .manual("palette_酒红色"))])
        case "trip-seed":
            if let count = ProcessInfo.processInfo.environment["OOTD_WALK_TRIP_ITEMS"] {
                guard let count = Int(count), (1...boardPieces.count).contains(count) else {
                    preconditionFailure("OOTD_WALK_TRIP_ITEMS 只能是 1 到 \(boardPieces.count)")
                }
                return try seedBoard(store, media: media, count: count)
            }
            if ProcessInfo.processInfo.environment["OOTD_WALK_LONG_LISTS"] == "1" {
                return try seedLongLists(store, media: media)
            }
            try seedTripWardrobe(store, media: media)
            try seedTripLooks(store, media: media)
        default:
            break
        }
    }

    /// 6.5 / U6 的固定衣橱：黑大衣 A、黑大衣 B（相似款）、酒红上装、驼色下装、白衬衫。
    private static func seedWardrobe(_ store: LocalStore, media: MediaStore, batch: Bool = false) throws {
        // 批删候选、手选和最近删除共用这五张种子图。其余旧场景保留原尺寸。
        let data = batch ? photos(1)[0] : seedJPEG()
        let group = batch ? UIImage(data: data)?.cgImage : nil
        func crop(_ box: [Double]) -> Data {
            guard batch else { return data }
            guard let group,
                  let part = group.cropping(to: CropBox.rect(box, in: CGRect(
                    x: 0, y: 0, width: group.width, height: group.height)).integral),
                  let jpeg = UIImage(cgImage: part).jpegData(compressionQuality: 0.9)
            else { preconditionFailure("批删衣橱种子图裁剪失败") }
            return jpeg
        }
        let shirt = batch ? try FixtureLibrary.photos(1, scenario: "item",
            directory: ProcessInfo.processInfo.environment[FixtureLibrary.environmentKey])[0] : data
        try insertItem(store, media: media, data: crop([0.03, 0.06, 0.46, 0.75]), id: "seed_black_coat_a",
                       styleType: "大衣", layers: ["outer"], colorName: "黑色")
        try insertItem(store, media: media, data: crop([0.06, 0.06, 0.40, 0.42]), id: "seed_black_coat_b",
                       styleType: "大衣", layers: ["outer"], colorName: "黑色")
        try insertItem(store, media: media, data: crop([0.52, 0.08, 0.43, 0.36]), id: "seed_wine_top",
                       styleType: "针织衫", layers: ["inner"], colorName: "酒红色")
        try insertItem(store, media: media, data: crop([0.50, 0.45, 0.40, 0.53]), id: "seed_camel_bottom",
                       styleType: "休闲裤", layers: ["bottom"], colorName: "驼色")
        try insertItem(store, media: media, data: shirt, id: "seed_white_shirt",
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
        try insertItem(store, media: media, data: seedJPEG(mark: true), id: "seed_black_coat_b",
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
        // 手动指定：外黑大衣手动指到 A（与 B 是相似款），用来看「自选搭配」与找回不恢复手动指定。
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

    // MARK: - 平铺图走查（透明底，图形全部由程序画出）

    /// 每五件凑一套，同一分层的颜色互不相近，打包后件数正好等于要求的数量。
    private static let boardPieces: [(style: String, layer: String, color: String)] = [
        ("大衣", "outer", "黑色"), ("衬衫", "inner", "白色"), ("牛仔裤", "bottom", "牛仔蓝"),
        ("短靴", "shoes", "黑色"), ("托特包", "bag", "驼色"),
        ("风衣", "outer", "驼色"), ("针织衫", "inner", "酒红色"), ("半身裙", "bottom", "黑色"),
        ("运动鞋", "shoes", "白色"), ("手提包", "bag", "黑色"),
        ("夹克", "outer", "军绿色"), ("T恤", "inner", "藏青色"), ("休闲裤", "bottom", "驼色"),
        ("短靴", "shoes", "深棕色"), ("斜挎包", "bag", "酒红色"),
        ("西装", "outer", "藏青色"), ("卫衣", "inner", "浅灰色"), ("短裤", "bottom", "军绿色"),
        ("乐福鞋", "shoes", "酒红色"), ("双肩包", "bag", "军绿色"),
    ]

    private static func seedBoard(_ store: LocalStore, media: MediaStore, count: Int) throws {
        var slots = [SlotDraft]()
        for (index, piece) in boardPieces.prefix(count).enumerated() {
            let id = String(format: "seed_board_%02d", index)
            let hex = ColorEngine.palette[piece.color] ?? ""
            try insertItem(store, media: media, data: boardImage(piece.style, hex, clear: false), id: id,
                           styleType: piece.style, layers: [piece.layer], colorName: piece.color)
            let cutout = try media.saveCutout(id: id, png: boardImage(piece.style, hex, clear: true))
            try store.setCutout(id: id, cutoutImagePath: cutout, status: CutoutQueue.Status.done)
            slots.append(seedSlot(id + "_slot", piece.layer, piece.style, piece.color, override: .manual(id)))
            if slots.count == 5 || index == count - 1 {
                try insertLook(store, media: media, data: seedJPEG(), id: "seed_board_look_\(index / 5)",
                               season: "spring_autumn", slots: slots)
                slots.removeAll()
            }
        }
    }

    /// 灵感库、衣橱「全部」「暂缺」「断舍离」都长到要滚动：八套各缺一件，十件衣服入库满三十天且没有一套用到。
    private static func seedLongLists(_ store: LocalStore, media: MediaStore) throws {
        for (index, piece) in boardPieces.prefix(10).enumerated() {
            try insertItem(store, media: media, data: seedJPEG(), id: "seed_long_\(index)",
                           styleType: piece.style, layers: [piece.layer], colorName: piece.color)
        }
        for item in try store.context.fetch(FetchDescriptor<WardrobeItemEntity>()) {
            item.createdAt = Date().addingTimeInterval(-30 * 86400)
        }
        try store.context.save()
        for (index, piece) in boardPieces.prefix(8).enumerated() {
            let id = "seed_long_look_\(index)"
            try insertLook(store, media: media, data: seedJPEG(), id: id, season: "spring_autumn",
                           slots: [seedSlot(id + "_slot", piece.layer, piece.style, piece.color, override: .missing)])
        }
    }

    /// 坐标按 600×800 画布的百分比，四周留出透明边。
    private static func boardShapes(_ style: String) -> [[(CGFloat, CGFloat)]] {
        func top(_ hem: CGFloat, _ cuff: CGFloat) -> [(CGFloat, CGFloat)] {
            [(30, 12), (42, 9), (50, 14), (58, 9), (70, 12), (92, cuff - 5), (80, cuff), (72, 32),
             (72, hem), (28, hem), (28, 32), (20, cuff), (8, cuff - 5)]
        }
        func pair(_ shoe: [(CGFloat, CGFloat)]) -> [[(CGFloat, CGFloat)]] { [shoe, shoe.map { ($0.0 + 42, $0.1) }] }
        switch style {
        case "大衣", "风衣": return [top(92, 58)]
        case "T恤": return [top(66, 32)]
        case "牛仔裤", "休闲裤": return [[(32, 6), (68, 6), (74, 94), (56, 94), (50, 36), (44, 94), (26, 94)]]
        case "短裤": return [[(28, 25), (72, 25), (80, 62), (54, 62), (50, 44), (46, 62), (20, 62)]]
        case "半身裙": return [[(36, 20), (64, 20), (82, 78), (18, 78)]]
        case "短靴": return pair([(12, 28), (30, 28), (31, 54), (46, 60), (47, 68), (12, 68)])
        case "运动鞋", "乐福鞋": return pair([(10, 52), (24, 50), (32, 57), (46, 61), (47, 68), (10, 68)])
        case "托特包", "手提包", "斜挎包", "双肩包":
            return [[(34, 42), (34, 24), (66, 24), (66, 42), (61, 42), (61, 28), (39, 28), (39, 42)],
                    [(22, 42), (78, 42), (84, 78), (16, 78)]]
        default: return [top(70, 58)]
        }
    }

    private static func boardImage(_ style: String, _ hex: String, clear: Bool) -> Data {
        let size = CGSize(width: 600, height: 800)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !clear
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let draw: (UIGraphicsImageRendererContext) -> Void = { context in
            if !clear {
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            for shape in boardShapes(style) {
                let path = UIBezierPath()
                for (index, point) in shape.enumerated() {
                    let point = CGPoint(x: point.0 * size.width / 100, y: point.1 * size.height / 100)
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.close()
                path.lineWidth = 6
                path.lineJoinStyle = .round
                UIColor(Color(hex: hex)).setFill()
                UIColor.gray.setStroke()
                path.fill()
                path.stroke()
            }
        }
        return clear ? renderer.pngData(actions: draw) : renderer.jpegData(withCompressionQuality: 0.9, actions: draw)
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
        let paths = try writeSeedMedia(id, media: media, data: data)
        try store.insertItem(ItemDraft(id: id,
                                       styleType: styleType,
                                       fit: "常规",
                                       layers: layers,
                                       colorName: colorName,
                                       colorHex: ColorEngine.palette[colorName] ?? "",
                                       originalImagePath: paths.original,
                                       previewImagePath: paths.preview,
                                       thumbImagePath: paths.thumb))
    }

    private static func insertLook(_ store: LocalStore,
                                   media: MediaStore,
                                   data: Data,
                                   id: String,
                                   season: String,
                                   slots: [SlotDraft]) throws {
        let paths = try writeSeedMedia(id, media: media, data: data)
        _ = try store.insertLook(LookDraft(id: id,
                                           season: season,
                                           coverImagePath: paths.original,
                                           previewImagePath: paths.preview,
                                           thumbImagePath: paths.thumb,
                                           slots: slots))
    }

    /// 种子素材三档落盘：任一档失败抛错并清掉已写临时文件，**绝不把断链路径插进库**（复审 ④）。
    private static func writeSeedMedia(_ id: String, media: MediaStore, data: Data) throws -> MediaPaths {
        try MediaStaging.stage(id: id, data: data, media: media)
    }

    /// 种子图：可解码的小 JPEG，保证验收里卡片能真的出图（不是占位图标）。
    private static func seedJPEG(mark: Bool = false) -> Data {
        let size = CGSize(width: 240, height: 320)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 243 / 255, green: 241 / 255, blue: 236 / 255, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 16, y: 16, width: size.width - 32, height: size.height - 32))
            if mark {
                UIColor.darkGray.setFill()
                ctx.fill(CGRect(x: 70, y: 60, width: 100, height: 200))
            }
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
    private var singles = 0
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
            // 验收 D06 需要稳定观察到「识别中可确认关闭」：把慢识别窗口从 4s 拉长到 8s。
            try? await Task.sleep(for: .seconds(8))
            return .unknown
        case "failure", "manual": return .unknown
        default: return .item
        }
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        guard !imageData.isEmpty else { return nil }
        singles += 1
        if scenario == "batch-upload", singles == 1,
           ProcessInfo.processInfo.environment["OOTD_WALK_WARDROBE_DUPLICATE"] == "failed" { return nil }
        if scenario == "failure" || ProcessInfo.processInfo.environment["OOTD_WALK_SINGLE_FAILURE"] == "1" { return nil }
        if ProcessInfo.processInfo.environment["OOTD_WALKTHROUGH"] == "1" { try? await Task.sleep(for:.seconds(6)) }
        return RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色",
                                 colorHex: "#fbfaf7", layers: ["inner"])
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        splits += 1
        // 走查延迟期间 actor 会接收第二张请求，不能在恢复时用全局计数判断首张失败。
        let requestNumber = splits
        guard !imageData.isEmpty else { return nil }
        if ProcessInfo.processInfo.environment["OOTD_WALKTHROUGH"] == "1" { try? await Task.sleep(for:.seconds(6)) }
        if ProcessInfo.processInfo.environment["OOTD_WALK_SCENARIO"] == "split-jumpsuit" {
            let pieces = [
                RecognizedPiece(layers: ["inner"], styleType: "背心", fit: "常规", colorName: "蓝色",
                                colorHex: "#3266cc", bbox: [0.29, 0.08, 0.42, 0.33]),
                RecognizedPiece(layers: ["bottom"], styleType: "长裤", fit: "常规", colorName: "蓝色",
                                colorHex: "#3266cc", bbox: [0.31, 0.42, 0.38, 0.47]),
            ]
            // 移除背心后只重认剩下的长裤，结果按框的次序回填。
            return splits == 1 ? pieces : [pieces[1]]
        }
        if ["split-retry","batch-upload"].contains(scenario), splits == 1 { return nil }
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
        case "multi-delete", "batch-delete", "batch-anchor", "batch-more-anchor", "batch-scroll":
            if ["batch-delete","batch-anchor","batch-more-anchor"].contains(scenario) && requestNumber == 1 { return nil }
            let anchorRetry = ["batch-anchor","batch-more-anchor"].contains(scenario) && requestNumber == 3
            if anchorRetry, ProcessInfo.processInfo.environment["OOTD_RETRY_AFTER_MEASUREMENT"] == "1" {
                let start = ContinuousClock.now
                while !(await AcceptanceFixture.retryMeasured) {
                    guard !Task.isCancelled, ContinuousClock.now - start < .seconds(30) else { return nil }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            } else if anchorRetry, ProcessInfo.processInfo.environment["OOTD_WALK_RETRY_ON_HOLD"] == "1" {
                // 机器快慢不一，不靠固定秒数猜手指何时按下。等不到就照常返回，由用例判失败。
                let start = ContinuousClock.now
                while !(await AcceptanceFixture.retryHeld), !Task.isCancelled,
                      ContinuousClock.now - start < .seconds(30) {
                    try? await Task.sleep(for:.milliseconds(50))
                }
            } else if anchorRetry {
                try? await Task.sleep(for:.seconds(AcceptanceFixture.Switch.retryDelay ?? (scenario == "batch-more-anchor" ? 18 : 6)))
                if AcceptanceFixture.Switch.retryFails { return nil }
            }
            // 对应 group/delete_01：黑大衣（立领双排扣）/ 酒红上装 / 驼色下装，bbox 固定。
            let pieces = [
                RecognizedPiece(layers: ["outer"], styleType: "立领双排扣", fit: "宽松", colorName: "黑色",
                                colorHex: "#26262a", bbox: [0.06, 0.06, 0.40, 0.42]),
                RecognizedPiece(layers: ["inner"], styleType: "针织衫", fit: "常规", colorName: "酒红色",
                                colorHex: "#762f39", bbox: [0.52, 0.08, 0.36, 0.36]),
                RecognizedPiece(layers: ["bottom"], styleType: "休闲裤", fit: "常规", colorName: "驼色",
                                colorHex: "#b08256", bbox: [0.22, 0.54, 0.50, 0.38]),
            ]
            if anchorRetry { return pieces + pieces }
            if scenario == "batch-scroll" {
                return (0..<splits).map { pieces[$0 % pieces.count] }
            }
            return pieces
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
        if ProcessInfo.processInfo.environment["OOTD_WALK_SCENARIO"] == "look-jumpsuit" {
            return RecognizedLook(season: "spring_autumn", slots: [
                RecognizedSlot(layer: "inner", styleType: "背心", fit: "常规", colorName: "蓝色", colorHex: "#3266cc"),
                RecognizedSlot(layer: "bottom", styleType: "长裤", fit: "常规", colorName: "蓝色", colorHex: "#3266cc"),
            ])
        }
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
