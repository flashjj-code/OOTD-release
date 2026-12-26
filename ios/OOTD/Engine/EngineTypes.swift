import Foundation

/// 三态槽位覆盖，严格对齐 `server/src/services/matcher.ts` 的 `override?: string | null`：
/// - 键缺省（`undefined`）→ `.auto`（走智能匹配）
/// - `null` → `.missing`（用户主动标为缺失）
/// - 字符串 → `.manual(id)`（手动指定单品）
///
/// 与施工规格书 2.1 节 `LookSlotEntity.overrideModeRaw` 一一对应，
/// 生成黄金向量时 fixture 也按同一约定编码：字段缺省 = auto、null = missing、字符串 = manual。
enum SlotOverride: Equatable, Hashable, Sendable {
    case auto
    case manual(String)
    case missing

    var isManual: Bool {
        if case .manual = self { return true }
        return false
    }

    var manualId: String? {
        if case let .manual(id) = self { return id }
        return nil
    }

    /// 与 `LookSlotEntity.overrideModeRaw` 的存储值互相转换。
    var rawMode: String {
        switch self {
        case .auto: return "auto"
        case .manual: return "manual"
        case .missing: return "missing"
        }
    }

    init(mode: String, itemId: String? = nil) {
        switch mode {
        case "manual":
            self = .manual(itemId ?? "")
        case "missing":
            self = .missing
        default:
            self = .auto
        }
    }
}

/// 与 `colors.ts` 的 `color()` 返回值对齐的颜色三元组。
struct ColorValue: Equatable, Sendable, Codable {
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
}

/// 纯值单品格，对应 server 端 `Item`（无 SwiftData / SwiftUI / UIKit 依赖）。
struct EngineItem: Equatable, Sendable, Codable {
    var id: String
    var styleType: String
    var fit: String
    var layers: [String]
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
    /// 入库时间毫秒戳，用于断舍离的 14 天新衣保护。
    var createdAtMs: Int64

    init(id: String,
         styleType: String,
         fit: String = "常规",
         layers: [String] = [],
         colorName: String,
         colorHex: String,
         mappedPresetColor: String? = nil,
         createdAtMs: Int64 = 0) {
        self.id = id
        self.styleType = styleType
        self.fit = fit
        self.layers = layers
        self.colorName = colorName
        self.colorHex = colorHex
        self.mappedPresetColor = mappedPresetColor
        self.createdAtMs = createdAtMs
    }

    var color: ColorValue {
        ColorValue(colorName: colorName, colorHex: colorHex, mappedPresetColor: mappedPresetColor)
    }
}

/// 纯值槽位格，对应 server 端 `Slot`。
struct EngineSlot: Equatable, Sendable, Codable {
    var id: String
    var lookId: String
    var layer: String
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
    var override: SlotOverride

    enum CodingKeys: String, CodingKey {
        case id, lookId, layer, styleType, fit, colorName, colorHex, mappedPresetColor, override
    }

    init(id: String,
         lookId: String,
         layer: String,
         styleType: String,
         fit: String = "常规",
         colorName: String,
         colorHex: String,
         mappedPresetColor: String? = nil,
         override: SlotOverride = .auto) {
        self.id = id
        self.lookId = lookId
        self.layer = layer
        self.styleType = styleType
        self.fit = fit
        self.colorName = colorName
        self.colorHex = colorHex
        self.mappedPresetColor = mappedPresetColor
        self.override = override
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        lookId = try container.decode(String.self, forKey: .lookId)
        layer = try container.decode(String.self, forKey: .layer)
        styleType = try container.decode(String.self, forKey: .styleType)
        fit = try container.decode(String.self, forKey: .fit)
        colorName = try container.decode(String.self, forKey: .colorName)
        colorHex = try container.decode(String.self, forKey: .colorHex)
        mappedPresetColor = try container.decodeIfPresent(String.self, forKey: .mappedPresetColor)
        if container.contains(.override) {
            if try container.decodeNil(forKey: .override) {
                override = .missing
            } else {
                override = .manual(try container.decode(String.self, forKey: .override))
            }
        } else {
            override = .auto
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(lookId, forKey: .lookId)
        try container.encode(layer, forKey: .layer)
        try container.encode(styleType, forKey: .styleType)
        try container.encode(fit, forKey: .fit)
        try container.encode(colorName, forKey: .colorName)
        try container.encode(colorHex, forKey: .colorHex)
        try container.encodeIfPresent(mappedPresetColor, forKey: .mappedPresetColor)
        switch override {
        case .auto:
            break
        case .missing:
            try container.encodeNil(forKey: .override)
        case let .manual(id):
            try container.encode(id, forKey: .override)
        }
    }

    var color: ColorValue {
        ColorValue(colorName: colorName, colorHex: colorHex, mappedPresetColor: mappedPresetColor)
    }
}

enum MatchStatus {
    static let hit = "hit"
    static let alt = "alt"
    static let miss = "miss"
}

struct MatchCandidate: Equatable, Sendable, Codable {
    var id: String
    var occupied: Bool
}

/// 对齐 `server/src/services/matcher.ts` 的 `match()` 单行输出，并附带 app 层候选池。
struct MatchRow: Equatable, Sendable, Codable {
    var slot: EngineSlot
    var item: EngineItem?
    var status: String
    var isEquivalent: Bool
    var fitDifference: String?
    var candidates: [MatchCandidate]
}

/// 对齐 `server/src/services/matcher.ts` 的 `scan()` 单桶输出。
struct NeedRow: Equatable, Sendable, Codable {
    var layer: String
    var accessoryGroup: String
    var colorGroup: String
    var styleType: String
    var colorName: String
    var colorHex: String
    var lookIds: [String]
    var lookCount: Int
}

/// 出游打包输入里的灵感封面，对齐 `packing.ts` 的 `Cover`。
struct LookCover: Equatable, Sendable, Codable {
    var id: String
    var thumbImagePath: String
    var previewImagePath: String
}

struct StatusCounts: Equatable, Sendable, Codable {
    var hit: Int
    var alt: Int
    var miss: Int

    init(hit: Int = 0, alt: Int = 0, miss: Int = 0) {
        self.hit = hit
        self.alt = alt
        self.miss = miss
    }
}

struct PackingItemRow: Equatable, Sendable, Codable {
    var item: EngineItem
    var group: String
    var lookCount: Int
    var lookIds: [String]
}

struct PackingLookRow: Equatable, Sendable, Codable {
    var id: String
    var thumbImagePath: String
    var previewImagePath: String
    var counts: StatusCounts
    var itemIds: [String]
}

struct PackingSummary: Equatable, Sendable, Codable {
    var itemCount: Int
    var lookCount: Int
}

/// 对齐 `server/src/services/packing.ts` 的 `packing()` 输出。
///
/// V2.3 追加 `tendency` / `themeColor` / `themeEmpty` / `skippedLookIds`。
/// 四个字段在 `init(from:)` 里都有缺省值，旧黄金向量（没有这些键）解出的期望值
/// 与默认极简打包结果完全相等，因此既有对拍不变。
struct PackingResult: Equatable, Sendable, Codable {
    var season: String
    var nights: Int
    var summary: PackingSummary
    var items: [PackingItemRow]
    var looks: [PackingLookRow]
    var tendency: TripTendency
    var themeColor: String?
    var themeColors: [String]
    var themeEmpty: Bool
    var skippedLookIds: [String]

    enum CodingKeys: String, CodingKey {
        case season, nights, summary, items, looks, tendency, themeColor, themeColors, themeEmpty, skippedLookIds
    }

    init(season: String,
         nights: Int,
         summary: PackingSummary,
         items: [PackingItemRow],
         looks: [PackingLookRow],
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        season = try container.decode(String.self, forKey: .season)
        nights = try container.decode(Int.self, forKey: .nights)
        summary = try container.decode(PackingSummary.self, forKey: .summary)
        items = try container.decode([PackingItemRow].self, forKey: .items)
        looks = try container.decode([PackingLookRow].self, forKey: .looks)
        tendency = try container.decodeIfPresent(TripTendency.self, forKey: .tendency) ?? .minimal
        themeColor = try container.decodeIfPresent(String.self, forKey: .themeColor)
        let legacy = themeColor
        themeColors = try container.decodeIfPresent([String].self, forKey: .themeColors) ?? legacy.map { [$0] } ?? []
        themeColor = themeColors.first
        themeEmpty = try container.decodeIfPresent(Bool.self, forKey: .themeEmpty) ?? false
        skippedLookIds = try container.decodeIfPresent([String].self, forKey: .skippedLookIds) ?? []
    }
}

/// 对齐 `server/src/services/declutter.ts` 的 `declutter()` 输出。
struct DeclutterOutcome: Equatable, Sendable, Codable {
    var coldStart: Bool
    var totalLooks: Int
    var minLooksRequired: Int
    var items: [EngineItem]
}

/// 合法功能层固定顺序，与 `Models.swift` 的 `layers` 保持一致。
enum EngineLayers {
    static let all = ["outer", "mid", "inner", "bottom", "shoes", "bag", "accessory"]

    /// 按固定层序去重规范化，越界层直接丢弃。
    static func normalize(_ values: [String]) -> [String] {
        all.filter { values.contains($0) }
    }
}
