import Foundation

// Windows-only stub harness for AICapture.swift + P3 CaptureService.swift (no UIKit/SwiftData/XCTest).
// It mirrors the real API signatures 1:1 for the paths AICapture touches.

typealias AIObject = [String: Any]

let seasons = ["summer", "spring_autumn", "winter"]

enum AppFailure: Error, Equatable {
    case invalid, network, vision, storage, exists, notFound, conflict
    var message: String {
        switch self {
        case .invalid, .storage: return "重试"
        case .network: return "连接失败"
        case .vision: return "识图失败"
        case .exists: return "该单品已存在"
        case .notFound: return "找不到该单品"
        case .conflict: return "该单品已在最近删除里"
        }
    }
}

struct AIFailure: LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? { "[\(code)] \(message)" }
    init(_ code: String, _ message: String) { self.code = code; self.message = message }
    static let invalid = Self("invalid_parameter", "参数不正确")
    static let missing = Self("not_found", "找不到指定记录")
    static let storage = Self("storage_failed", "无法访问本地存储")
    static let vision = Self("vision_failed", "识图失败")
    static let timeout = Self("vision_failed", "识别超时")
}

struct LocalSettings: Equatable {
    var season: String = "winter"
    var aiReadEnabled: Bool = true
    var aiWriteEnabled: Bool = true
}

struct ColorValue: Equatable {
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
}

struct NearestColor: Equatable {
    var name: String
    var d: Double
}

enum ColorFailure: Error { case invalid }

enum ColorEngine {
    static let orderedPalette: [(name: String, hex: String)] = [
        ("黑色", "#26262a"), ("深灰色", "#5b5c61"), ("浅灰色", "#bdbcb8"), ("银色", "#c4c6cc"),
        ("白色", "#fbfaf7"), ("米白色", "#ebe3d3"), ("米色", "#d2bd9b"), ("卡其色", "#ab9569"),
        ("驼色", "#b08256"), ("深棕色", "#5c4031"), ("藏青色", "#2a3854"), ("牛仔蓝", "#5f82aa"),
        ("浅蓝色", "#b4cbe2"), ("军绿色", "#6d7150"), ("酒红色", "#762f39")
    ]
    static let palette: [String: String] = [
        "黑色": "#26262a", "白色": "#fbfaf7", "牛仔蓝": "#5f82aa", "酒红色": "#762f39",
        "深灰色": "#5b5c61", "浅灰色": "#bdbcb8", "银色": "#c4c6cc", "米白色": "#ebe3d3",
        "米色": "#d2bd9b", "卡其色": "#ab9569", "驼色": "#b08256", "深棕色": "#5c4031",
        "藏青色": "#2a3854", "浅蓝色": "#b4cbe2", "军绿色": "#6d7150"
    ]
    static let groupMap: [String: String] = [
        "黑色": "黑色", "深灰色": "深灰色", "浅灰色": "浅灰色", "银色": "浅灰色",
        "白色": "白色系", "米白色": "白色系", "米色": "米卡其系", "卡其色": "米卡其系",
        "驼色": "棕驼系", "深棕色": "棕驼系", "藏青色": "藏青色", "牛仔蓝": "蓝色系",
        "浅蓝色": "蓝色系", "军绿色": "军绿色", "酒红色": "酒红色"
    ]
    static func presetName(_ input: String) -> String? {
        if palette[input] != nil { return input }
        return nil
    }
    static func nearest(hex: String) -> NearestColor {
        for (name, value) in palette where value.lowercased() == hex.lowercased() {
            return NearestColor(name: name, d: 0)
        }
        return NearestColor(name: "黑色", d: 50)
    }
    static func color(name: String, hex: String? = nil) throws -> ColorValue {
        if let preset = palette[name] {
            return ColorValue(colorName: name, colorHex: preset, mappedPresetColor: name)
        }
        guard let hex, hex.range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil else {
            throw ColorFailure.invalid
        }
        let near = nearest(hex: hex)
        return ColorValue(colorName: name, colorHex: hex.lowercased(),
                          mappedPresetColor: near.d <= 12 ? near.name : nil)
    }
    static func group(_ color: ColorValue) -> String {
        guard let mapped = color.mappedPresetColor, !mapped.isEmpty else { return "custom:" + color.colorName }
        return groupMap[mapped] ?? mapped
    }
}

enum EngineLayers {
    static let all = ["outer", "mid", "inner", "bottom", "shoes", "bag", "accessory"]
    static func normalize(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if all.contains(trimmed), seen.insert(trimmed).inserted { result.append(trimmed) }
        }
        return result
    }
}

struct Garment: Codable, Equatable {
    var localKey: String?
    var id: String?
    var layer: String?
    var layers: [String]?
    var style_type: String?
    var fit: String?
    var color_name: String?
    var color_hex: String?
    var bbox: [Double]?
    var cutout_image_path: String?
    var preview_image_path: String?
    var thumb_image_path: String?
    var cutout_status: String?
    var slot_id: String?
    var selfKey: String { id ?? localKey ?? "" }
    var title: String { (color_name ?? "") + (style_type ?? "") }
    static func filled(_ value: String?) -> Bool {
        (1...80).contains((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
    }
    var valid: Bool {
        [style_type, fit, color_name].allSatisfy(Self.filled)
            && (Self.filled(layer) || !(layers ?? []).isEmpty)
    }
    static var blank: Self { Self(layers: [], style_type: "", fit: "", color_name: "", color_hex: nil) }
}

enum SlotOverride: Equatable {
    case auto, missing
    case manual(String)
}

struct ItemDraft {
    var id: String
    var styleType: String
    var fit: String
    var layers: [String]
    var colorName: String
    var colorHex: String
    var originalImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var cutoutStatus: String = "pending"
}

struct SlotDraft {
    var id: String
    var layer: String
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var override: SlotOverride = .auto
}

struct LookDraft {
    var id: String
    var season: String
    var coverImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var slots: [SlotDraft]
}

struct SlotRecord: Equatable {
    var id: String
    var layer: String
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var overrideModeRaw: String
    var overrideItemId: String?
}

struct LookRecord: Equatable {
    var id: String
    var season: String
    var coverImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var slots: [SlotRecord]
}

struct TrashedItem: Identifiable, Equatable {
    var id: String
    var styleType: String
    var colorName: String
    var colorHex: String
    var fit: String
    var layers: [String]
    var cutoutStatus: String
    var originalImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var cutoutImagePath: String?
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date
    var autoPurgeAt: Date
    var source: String
    var title: String { colorName + styleType }
    func daysLeft(now: Date = Date()) -> Int {
        max(0, Int(ceil(autoPurgeAt.timeIntervalSince(now) / 86400.0)))
    }
}

struct WardrobeItem: Identifiable, Equatable {
    var id: String
    var styleType: String
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
    var fit: String
    var layers: [String]
    var originalImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var cutoutImagePath: String?
    var cutoutStatus: String
    var createdAt: Date = Date()
    var title: String { colorName + styleType }
}

struct PreparedPhoto: Equatable {
    var id: String
    var originalURL: URL
    var previewURL: URL
    var thumbURL: URL
}

struct MediaPaths: Equatable {
    var original: String
    var preview: String
    var thumb: String
}

struct CroppedPhoto: Equatable {
    var originalURL: URL
    var previewURL: URL
    var thumbURL: URL
}

@MainActor
final class MediaStore {
    let root: URL
    init(root: URL) { self.root = root.standardizedFileURL }
    var mediaRoot: URL { root.appendingPathComponent("Media", isDirectory: true) }
    var tmpRoot: URL { mediaRoot.appendingPathComponent("tmp", isDirectory: true) }
    var storeFolder: URL { root.appendingPathComponent("Store", isDirectory: true) }
    var storeURL: URL { storeFolder.appendingPathComponent("ootd.store") }
    private var originalsFolder: URL { mediaRoot.appendingPathComponent("originals", isDirectory: true) }
    private var previewsFolder: URL { mediaRoot.appendingPathComponent("previews", isDirectory: true) }
    private var thumbsFolder: URL { mediaRoot.appendingPathComponent("thumbs", isDirectory: true) }
    private var cutoutsFolder: URL { mediaRoot.appendingPathComponent("cutouts", isDirectory: true) }
    func prepare() throws {
        let manager = FileManager.default
        for folder in [mediaRoot, originalsFolder, previewsFolder, thumbsFolder, cutoutsFolder, tmpRoot] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }
    func url(for relativePath: String) -> URL { root.appendingPathComponent(relativePath) }
    func relativePath(for url: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        if fullPath.hasPrefix(rootPath + "/") { return String(fullPath.dropFirst(rootPath.count + 1)) }
        return fullPath
    }
    func exists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: relativePath).path)
    }
    static func originalRelativePath(id: String) -> String { "Media/originals/" + id + ".jpg" }
    static func previewRelativePath(id: String) -> String { "Media/previews/" + id + ".jpg" }
    static func thumbRelativePath(id: String) -> String { "Media/thumbs/" + id + ".jpg" }
    func writeTempJPEG(_ data: Data, prefix: String) throws -> URL {
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        let target = tmpRoot.appendingPathComponent(prefix + "-" + UUID().uuidString.lowercased() + ".jpg")
        try data.write(to: target)
        return target
    }
    func writeTempPNG(_ data: Data, prefix: String) throws -> URL {
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        let target = tmpRoot.appendingPathComponent(prefix + "-" + UUID().uuidString.lowercased() + ".png")
        try data.write(to: target)
        return target
    }
    func finalize(prepared: PreparedPhoto) throws -> MediaPaths {
        let manager = FileManager.default
        for folder in [originalsFolder, previewsFolder, thumbsFolder] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let originals = MediaStore.originalRelativePath(id: prepared.id)
        let previews = MediaStore.previewRelativePath(id: prepared.id)
        let thumbs = MediaStore.thumbRelativePath(id: prepared.id)
        try move(prepared.originalURL, to: url(for: originals))
        try move(prepared.previewURL, to: url(for: previews))
        try move(prepared.thumbURL, to: url(for: thumbs))
        return MediaPaths(original: originals, preview: previews, thumb: thumbs)
    }
    func saveCutout(id: String, png: Data) throws -> String {
        try FileManager.default.createDirectory(at: cutoutsFolder, withIntermediateDirectories: true)
        try png.write(to: cutoutsFolder.appendingPathComponent(id + ".png"))
        return "Media/cutouts/" + id + ".png"
    }
    func removeFiles(_ relativePaths: [String]) {
        for path in Set(relativePaths) {
            let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            try? FileManager.default.removeItem(at: url(for: value))
        }
    }
    private func move(_ source: URL, to target: URL) throws {
        let manager = FileManager.default
        if source.standardizedFileURL.path == target.standardizedFileURL.path { return }
        if manager.fileExists(atPath: target.path) { try? manager.removeItem(at: target) }
        try manager.moveItem(at: source, to: target)
    }
}

enum ImagePipeline {
    static let harnessTmp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".tmp-p2int-stub/tmp", isDirectory: true)
    @MainActor
    static func prepare(data: Data, store: MediaStore) throws -> PreparedPhoto {
        let id = UUID().uuidString.lowercased()
        let original = try store.writeTempJPEG(data, prefix: id + "-original")
        let preview = try store.writeTempJPEG(data, prefix: id + "-preview")
        let thumb = try store.writeTempJPEG(data, prefix: id + "-thumb")
        return PreparedPhoto(id: id, originalURL: original, previewURL: preview, thumbURL: thumb)
    }
    static func downsampledJPEG(url: URL, edge: Int, quality: Double) throws -> Data {
        try Data(contentsOf: url)
    }
    static func crop(originalURL: URL, bbox: [Double]) throws -> CroppedPhoto {
        guard bbox.count == 4, bbox.allSatisfy({ $0.isFinite }) else { throw AppFailure.invalid }
        let x = min(0.95, max(0, bbox[0])), y = min(0.95, max(0, bbox[1]))
        let width = min(1 - x, max(0.05, bbox[2])), height = min(1 - y, max(0.05, bbox[3]))
        guard width * 1000 >= 16, height * 1000 >= 16 else { throw AppFailure.invalid }
        let data = try Data(contentsOf: originalURL)
        let folder = ImagePipeline.harnessTmp.appendingPathComponent("OOTDCrop-" + UUID().uuidString.lowercased())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let o = folder.appendingPathComponent("o.jpg"), p = folder.appendingPathComponent("p.jpg"), t = folder.appendingPathComponent("t.jpg")
        try data.write(to: o); try data.write(to: p); try data.write(to: t)
        return CroppedPhoto(originalURL: o, previewURL: p, thumbURL: t)
    }
}

@MainActor
final class LocalStore {
    let media: MediaStore
    var settings = LocalSettings()
    private(set) var items = [WardrobeItem]()
    private(set) var looks = [LookRecord]()
    /// test hook: fail insert after media finalize (exercises deliver cleanup)
    var failInsertStyleType: String?

    init(media: MediaStore) { self.media = media }
    static func inMemory(media: MediaStore) throws -> LocalStore { LocalStore(media: media) }

    func item(id: String) -> WardrobeItem? { items.first { $0.id == id } }
    func look(id: String) -> LookRecord? { looks.first { $0.id == id } }

    func pendingCutoutItems() -> [WardrobeItem] { items.filter { $0.cutoutStatus == "pending" } }

    func setCutout(id: String, cutoutImagePath: String?, status: String) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw AppFailure.invalid }
        items[index].cutoutImagePath = cutoutImagePath
        items[index].cutoutStatus = status
    }

    func rollbackInsertedItem(id: String) throws {
        items.removeAll { $0.id == id }
    }

    func rollbackInsertedLook(id: String) throws {
        looks.removeAll { $0.id == id }
    }

    @discardableResult
    func insertItem(_ draft: ItemDraft) throws -> WardrobeItem {
        if let fail = failInsertStyleType, draft.styleType == fail { throw AppFailure.storage }
        let color = try ColorEngine.color(name: draft.colorName, hex: draft.colorHex)
        let item = WardrobeItem(id: draft.id.isEmpty ? UUID().uuidString.lowercased() : draft.id,
                                styleType: draft.styleType.trimmingCharacters(in: .whitespacesAndNewlines),
                                colorName: color.colorName, colorHex: color.colorHex,
                                mappedPresetColor: color.mappedPresetColor,
                                fit: draft.fit.isEmpty ? "常规" : draft.fit,
                                layers: EngineLayers.normalize(draft.layers),
                                originalImagePath: draft.originalImagePath,
                                previewImagePath: draft.previewImagePath,
                                thumbImagePath: draft.thumbImagePath,
                                cutoutImagePath: nil, cutoutStatus: draft.cutoutStatus)
        items.append(item)
        return item
    }

    @discardableResult
    func insertLook(_ draft: LookDraft) throws -> LookRecord {
        guard seasons.contains(draft.season) else { throw AppFailure.invalid }
        var slots = [SlotRecord]()
        for slot in draft.slots {
            guard EngineLayers.all.contains(slot.layer) else { throw AppFailure.invalid }
            let color = try ColorEngine.color(name: slot.colorName, hex: slot.colorHex)
            slots.append(SlotRecord(id: slot.id, layer: slot.layer, styleType: slot.styleType,
                                    fit: slot.fit.isEmpty ? "常规" : slot.fit,
                                    colorName: color.colorName, colorHex: color.colorHex,
                                    overrideModeRaw: "auto", overrideItemId: nil))
        }
        let look = LookRecord(id: draft.id, season: draft.season, coverImagePath: draft.coverImagePath,
                              previewImagePath: draft.previewImagePath, thumbImagePath: draft.thumbImagePath,
                              slots: slots)
        looks.append(look)
        return look
    }

    private(set) var trash = [TrashedItem]()
    var trashFetchFailureForTesting: Error?

    func aiItems() throws -> [WardrobeItem] { items }
    func aiLooks() throws -> [LookRecord] { looks }
    func wardrobeItems() -> [WardrobeItem] { items }
    func allLooks() -> [LookRecord] { looks }

    func deleteItems(ids: [String], source: String = "app", now: Date = Date()) throws {
        let wanted = Set(ids)
        let entities = items.filter { wanted.contains($0.id) }
        if entities.contains(where: { item in trash.contains { $0.id == item.id } }) {
            throw AppFailure.conflict
        }
        for item in entities {
            items.removeAll { $0.id == item.id }
            trash.append(TrashedItem(id: item.id, styleType: item.styleType, colorName: item.colorName,
                                     colorHex: item.colorHex, fit: item.fit, layers: item.layers,
                                     cutoutStatus: item.cutoutStatus, originalImagePath: item.originalImagePath,
                                     previewImagePath: item.previewImagePath, thumbImagePath: item.thumbImagePath,
                                     cutoutImagePath: item.cutoutImagePath, createdAt: item.createdAt, updatedAt: Date(),
                                     deletedAt: now, autoPurgeAt: now.addingTimeInterval(30 * 86400), source: source))
        }
    }

    @discardableResult
    func restoreTrashItem(id: String, now: Date = Date()) throws -> TrashedItem {
        guard let index = trash.firstIndex(where: { $0.id == id }) else { throw AppFailure.notFound }
        let snapshot = trash.remove(at: index)
        let item = WardrobeItem(id: snapshot.id, styleType: snapshot.styleType, colorName: snapshot.colorName,
                                colorHex: snapshot.colorHex, mappedPresetColor: nil, fit: snapshot.fit,
                                layers: snapshot.layers, originalImagePath: snapshot.originalImagePath,
                                previewImagePath: snapshot.previewImagePath,
                                thumbImagePath: snapshot.thumbImagePath,
                                cutoutImagePath: snapshot.cutoutImagePath,
                                cutoutStatus: snapshot.cutoutStatus, createdAt: snapshot.createdAt)
        items.append(item)
        return snapshot
    }

    func trashItems() throws -> [TrashedItem] {
        if let failure = trashFetchFailureForTesting { throw failure }
        return trash
    }

    func trashCount() throws -> Int {
        if let failure = trashFetchFailureForTesting { throw failure }
        return trash.count
    }
}

enum AIAccess {
    @MainActor
    static func checked(_ store: LocalStore, write: Bool) throws -> LocalSettings {
        let settings = store.settings
        if write && !settings.aiWriteEnabled {
            throw AIFailure("write_disabled", "AI 改动已关闭。请在 OOTD「设置 → AI 助手」里打开「允许 AI 改动」。")
        }
        if !write && !settings.aiReadEnabled {
            throw AIFailure("read_disabled", "AI 查看已关闭。请在 OOTD「设置 → AI 助手」里打开「允许 AI 查看」。")
        }
        return settings
    }
}

enum ClassifyKind: String, Equatable, Sendable {
    case look, item, multi, unknown
}

struct RecognizedGarment: Equatable, Sendable {
    var styleType: String, fit: String, colorName: String, colorHex: String
    var layers: [String]
}
struct RecognizedSlot: Equatable, Sendable {
    var layer: String, styleType: String, fit: String, colorName: String, colorHex: String
}
struct RecognizedLook: Equatable, Sendable {
    var season: String?
    var slots: [RecognizedSlot]
}
struct RecognizedPiece: Equatable, Sendable {
    var layers: [String], styleType: String, fit: String, colorName: String, colorHex: String
    var bbox: [Double]
}

protocol VisionService: Sendable {
    func classify(imageData: Data) async -> ClassifyKind
    func recognizeSingle(imageData: Data) async -> RecognizedGarment?
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]?
    func recognizeLook(imageData: Data) async -> RecognizedLook?
}
