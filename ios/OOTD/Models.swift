import Foundation
import UIKit

let seasons = ["summer", "spring_autumn", "winter"]
let layers = EngineLayers.all

func labelFor(_ value: String) -> String {
    let keys = seasons + layers
    let names = ["夏", "春秋", "冬", "外层", "中层", "内搭", "下装", "鞋", "包", "配饰"]
    return keys.firstIndex(of: value).map { names[$0] } ?? value
}

struct Options: Decodable, Equatable {
    var styles: [String] = []
    var stylesByLayer: [String: [String]] = [:]
    var palette: [String: String] = [:]

    private enum CodingKeys: String, CodingKey {
        case styles, stylesByLayer, palette
    }

    init(styles: [String] = [], stylesByLayer: [String: [String]] = [:], palette: [String: String] = [:]) {
        self.styles = styles
        self.stylesByLayer = stylesByLayer
        self.palette = palette
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        styles = try container.decodeIfPresent([String].self, forKey: .styles) ?? []
        stylesByLayer = try container.decodeIfPresent([String: [String]].self, forKey: .stylesByLayer) ?? [:]
        palette = try container.decodeIfPresent([String: String].self, forKey: .palette) ?? [:]
    }
}

/// 表单与图标共用的单品/槽位载体（纯前端值类型，不直接落库）。
struct Garment: Codable, Equatable {
    var selfKey: String { id ?? localKey ?? "" }
    var localKey: String?
    var id: String?
    var layer: String? { didSet { needsLayerConfirmation = nil } }
    var layers: [String]? { didSet { needsLayerConfirmation = nil } }
    // 只在识别草稿上置位，修改分层即解除，不参与保存校验。
    var needsLayerConfirmation: Bool?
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
    var title: String { (color_name ?? "") + (style_type ?? "") }
    var displayTitle: String { AppLanguage.garmentTitle(color: color_name, style: style_type) }
    var paths: [String] { [cutout_image_path, preview_image_path].compactMap { $0 } }
    static func filled(_ value: String?) -> Bool {
        (1...80).contains((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
    }
    func hasColor(in palette: [String: String]) -> Bool {
        guard let name = color_name?.trimmingCharacters(in: .whitespacesAndNewlines),
              Self.filled(name) else { return false }
        if palette[name] != nil { return true }
        return color_hex?.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil
    }
    func valid(section: String) -> Bool {
        switch section {
        case "版型": return Self.filled(fit)
        case "颜色": return Self.filled(color_name)
        case "功能层": return !(layers ?? []).isEmpty
        default: return valid
        }
    }
    var valid: Bool {
        [style_type, color_name].allSatisfy(Self.filled)
            && (Self.filled(layer) || !(layers ?? []).isEmpty)
    }
    mutating func pickColor(_ hex: String) {
        color_hex = hex
        color_name = ""
    }
    static var blank: Self {
        Self(layers: [], style_type: "", fit: "", color_name: "", color_hex: nil)
    }
}

struct Candidate: Identifiable, Equatable {
    let id: String
    let occupied: Bool
    var manuallySpecified = false
    var isDisabled: Bool { manuallySpecified }

    static func manualIDs(in slots: [EngineSlot], excluding slotID: String) -> Set<String> {
        Set(slots.compactMap { $0.id == slotID ? nil : $0.override.manualId })
    }
}

struct Match: Identifiable, Equatable {
    let slot: Garment
    let item: Garment?
    let status: String
    let isEquivalent: Bool
    let fitDifference: String?
    let candidates: [Candidate]
    var id: String { slot.selfKey }
    var tags: String {
        status == "hit" ? "已有" : status == "alt" ? "相近" : "暂缺"
    }
}

struct Detail: Equatable {
    let season: String
    let cover_image_path: String
    let preview_image_path: String
    let matches: [Match]
}

struct Need: Equatable {
    let layer, color_name, style_type, color_hex: String
    let lookCount: Int
    let lookIds: [String]
}

struct Look: Codable, Identifiable, Equatable {
    struct Counts: Codable, Equatable {
        let hit, alt, miss: Int
    }

    let id: String
    let thumb_image_path: String
    let preview_image_path: String
    let counts: Counts
}

extension Look.Counts {
    var libraryCaption: String { caption }
    var displayCaption: String {
        [(hit, "look.count.owned"), (alt, "look.count.similar"), (miss, "look.count.missing")].compactMap { count, key in
            count > 0 ? AppLanguage.text(key, String(count)) : nil
        }.joined(separator: " · ")
    }
    var caption: String {
        [(hit, "已有"), (alt, "相近"), (miss, "暂缺")].compactMap { count, name in
            count > 0 ? "\(count) \(name)" : nil
        }.joined(separator: " · ")
    }
}

extension UIImage {
    /// ImageIO 出的位图默认 scale=1：按点渲染时 SwiftUI 会把它当 @1x 再放大，列表图看着发糊。
    /// 标回目标倍率后，同一张位图按 @3x 解释，清晰度直接对齐屏幕；无位图或已匹配时原样返回。
    func rescaled(to scale: CGFloat) -> UIImage {
        guard let cgImage else { return self }
        guard self.scale != scale else { return self }
        return UIImage(cgImage: cgImage, scale: scale, orientation: imageOrientation)
    }
}

enum ClothingGroup: String, CaseIterable {
    case outer, top, bottom, accessories
    var title: String {
        switch self {
        case .outer: return "外套"
        case .top: return "上装"
        case .bottom: return "下装"
        case .accessories: return "鞋包配饰"
        }
    }
    var keys: [String] {
        switch self {
        case .outer: return ["outer"]
        case .top: return ["mid", "inner"]
        case .bottom: return ["bottom"]
        case .accessories: return ["shoes", "bag", "accessory"]
        }
    }
    func includes(_ item: Garment) -> Bool {
        keys.contains { item.layers?.contains($0) == true }
    }
    static func position(_ item: Garment) -> String {
        layers.first { item.layers?.contains($0) == true } ?? "accessory"
    }
}

struct RelatedLook: Identifiable, Equatable {
    let id: String
    let thumb_image_path: String
    let preview_image_path: String
    let status: String
    var badge: String { status == "alt" ? "相近" : "已有" }
}

struct PackingPlan: Equatable {
    struct Summary: Equatable { let itemCount, lookCount: Int }
    struct Entry: Identifiable, Equatable {
        let item: Garment
        let group: ClothingGroup
        let lookCount: Int
        let lookIds: [String]
        var id: String { item.selfKey }
    }
    struct Outfit: Identifiable, Equatable {
        let id, thumb_image_path, preview_image_path: String
        let itemIds: [String]
        let counts: Look.Counts
    }
    let season: String
    let nights: Int
    let summary: Summary
    let items: [Entry]
    let looks: [Outfit]
    /// V2.3 B5/B6：倾向、主题色（`ColorEngine.group` 原值）、主题色无候选、被跳过的零匹配灵感。
    let tendency: TripTendency
    let themeColor: String?
    let themeColors: [String]
    let themeEmpty: Bool
    let skippedLookIds: [String]

    init(season: String,
         nights: Int,
         summary: Summary,
         items: [Entry],
         looks: [Outfit],
         tendency: TripTendency = .minimal,
         themeColor: String? = nil,
         themeColors: [String] = [],
         themeEmpty: Bool = false,
         skippedLookIds: [String] = []) {
        self.season = season
        self.nights = nights
        self.summary = summary
        self.items = items
        self.looks = looks
        self.tendency = tendency
        self.themeColors = themeColors.isEmpty ? themeColor.map { [$0] } ?? [] : themeColors
        self.themeColor = self.themeColors.first
        self.themeEmpty = themeEmpty
        self.skippedLookIds = skippedLookIds
    }
}

struct DeclutterResult: Equatable {
    let coldStart: Bool
    let totalLooks, minLooksRequired: Int
    let items: [Garment]
    let kept: [Garment]
}

// MARK: - 本地存储快照值类型

func isoString(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

func dateFromISO(_ value: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value) ?? Date(timeIntervalSince1970: 0)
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
    var createdAt: Date
    var updatedAt: Date

    var title: String { colorName + styleType }
    var paths: [String] { [cutoutImagePath, previewImagePath].compactMap { $0 } }

    var engine: EngineItem {
        EngineItem(id: id,
                   styleType: styleType,
                   fit: fit,
                   layers: layers,
                   colorName: colorName,
                   colorHex: colorHex,
                   mappedPresetColor: mappedPresetColor,
                   createdAtMs: Int64((createdAt.timeIntervalSince1970 * 1000).rounded()))
    }

    var garment: Garment {
        Garment(localKey: nil,
                id: id,
                layer: nil,
                layers: layers,
                style_type: styleType,
                fit: fit,
                color_name: colorName,
                color_hex: colorHex,
                bbox: nil,
                cutout_image_path: cutoutImagePath,
                preview_image_path: previewImagePath,
                thumb_image_path: thumbImagePath,
                cutout_status: cutoutStatus,
                slot_id: nil)
    }
}

struct SlotRecord: Identifiable, Equatable {
    var id: String
    var lookId: String
    var layer: String
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
    var sortOrder: Int
    var overrideModeRaw: String
    var overrideItemId: String?

    var override: SlotOverride { SlotOverride(mode: overrideModeRaw, itemId: overrideItemId) }

    var engine: EngineSlot {
        EngineSlot(id: id,
                   lookId: lookId,
                   layer: layer,
                   styleType: styleType,
                   fit: fit,
                   colorName: colorName,
                   colorHex: colorHex,
                   mappedPresetColor: mappedPresetColor,
                   override: override)
    }

    var garment: Garment {
        Garment(localKey: nil,
                id: id,
                layer: layer,
                layers: [layer],
                style_type: styleType,
                fit: fit,
                color_name: colorName,
                color_hex: colorHex,
                bbox: nil,
                cutout_image_path: nil,
                preview_image_path: nil,
                thumb_image_path: nil,
                cutout_status: nil,
                slot_id: id)
    }
}

extension EngineSlot {
    /// 引擎槽位转成表单/图标用的载体（详情页匹配行复用同一套字段）。
    var garment: Garment {
        Garment(localKey: nil,
                id: id,
                layer: layer,
                layers: [layer],
                style_type: styleType,
                fit: fit,
                color_name: colorName,
                color_hex: colorHex,
                bbox: nil,
                cutout_image_path: nil,
                preview_image_path: nil,
                thumb_image_path: nil,
                cutout_status: nil,
                slot_id: id)
    }
}

struct LookRecord: Identifiable, Equatable {
    var id: String
    var season: String
    var coverImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var createdAt: Date
    var updatedAt: Date
    var slots: [SlotRecord]

    var cover: LookCover {
        LookCover(id: id, thumbImagePath: thumbImagePath, previewImagePath: previewImagePath)
    }
}

struct LocalSettings: Equatable {
    static let defaultSeason = "spring_autumn"

    var season: String = defaultSeason
    var tripSeason: String = defaultSeason
    var visionEnabled: Bool = false
    var visionMode: String = "cloud"
    var visionProvider: String = "zhipu"
    var visionModel: String = "glm-4v-flash"
    var localServerAddress: String = ""
    /// AI 助手接口开关（B4）：查看默认开、改动默认关；两者都不进备份。
    var aiReadEnabled: Bool = true
    var aiWriteEnabled: Bool = false

    static let seasonKey = "season"
    static let tripSeasonKey = "tripSeason"
    static let visionEnabledKey = "visionEnabled"
    static let visionModeKey = "visionMode"
    static let visionProviderKey = "visionProvider"
    static let visionModelKey = "visionModel"
    static let localServerAddressKey = "localServerAddress"
    static let aiReadEnabledKey = "aiReadEnabled"
    static let aiWriteEnabledKey = "aiWriteEnabled"
    static let backupSettingKeys = ["season", "tripSeason", "visionProvider", "visionModel", "visionEnabled"]
}

// MARK: - 回收站记录（对外值类型）

/// 删除来源（审计用）：App 内删除 / AI 接口 / 拍合照删多件。
enum TrashSource: String, Equatable, Sendable {
    case app
    case ai
    case photo
}

/// 回收站里一件单品的快照（`DeletedWardrobeItemEntity` 的值类型）。
struct TrashedItem: Identifiable, Equatable, Sendable {
    var id: String
    var styleType: String
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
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

    /// 剩余天数：向上取整，刚删 = 30，到期当天 = 0（已过期为负数，由清理逻辑兜底）。
    func daysLeft(now: Date = Date()) -> Int {
        let seconds = autoPurgeAt.timeIntervalSince(now)
        return max(0, Int(ceil(seconds / 86400.0)))
    }
}

// MARK: - 入库草稿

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

// MARK: - 备份结构

struct BackupManifest: Codable, Equatable {
    var schemaVersion: Int
    var appVersion: String
    var exportedAt: String
    var itemCount: Int
    var lookCount: Int
    var files: [BackupMediaFile]
}

struct BackupMediaFile: Codable, Equatable {
    var path: String
    var size: Int
    var sha256: String
}

struct BackupItem: Codable, Equatable {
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
    var createdAt: String
    var updatedAt: String
}

struct BackupSlot: Codable, Equatable {
    var id: String
    var layer: String
    var styleType: String
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
    var fit: String
    var sortOrder: Int
    var overrideMode: String
    var overrideItemId: String?
}

struct BackupLook: Codable, Equatable {
    var id: String
    var season: String
    var coverImagePath: String
    var previewImagePath: String
    var thumbImagePath: String
    var createdAt: String
    var updatedAt: String
    var slots: [BackupSlot]
}

struct BackupData: Codable, Equatable {
    var wardrobeItems: [BackupItem]
    var looks: [BackupLook]
    var settings: [String: String]
}

struct BackupSnapshot: Equatable {
    var data: BackupData
    var mediaPaths: [String]
}

enum BackupSchema {
    static let version = 1
}

// MARK: - 错误与文案

enum AppFailure: Error, Equatable, Sendable {
    case invalid
    case network
    case vision
    case storage
    /// 找回时原 id 已存在（不覆盖）。
    case exists
    /// 回收站里找不到该单品（或已过期被清理）。
    case notFound
    /// 同一 id 已在最近删除里：再次软删会覆盖旧快照，拒绝。
    case conflict

    var message: String {
        switch self {
        case .invalid, .storage: return AppLanguage.text("重试")
        case .network: return AppLanguage.text("连接失败")
        case .vision: return AppLanguage.text("识图失败")
        case .exists: return AppLanguage.text("该单品已存在")
        case .notFound: return AppLanguage.text("找不到该单品")
        case .conflict: return AppLanguage.text("该单品已在最近删除里")
        }
    }
}

func message(_ error: Error) -> String {
    if let failure = error as? AppFailure { return failure.message }
    if error is URLError { return AppLanguage.text("连接失败") }
    return AppLanguage.text("重试")
}
