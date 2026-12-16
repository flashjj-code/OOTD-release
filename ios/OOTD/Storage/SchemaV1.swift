import Foundation
import SwiftData

/// 第 1 版本地库结构。
///
/// 字段与 `server/src/db/schema.ts` 一一对齐：日期统一用 `Date`，
/// 图片字段只存相对 `OOTDLocal/` 的路径，`overrideModeRaw` 与 `overrideItemId`
/// 严格分离三态（auto / manual / missing）。所有属性都带默认值，
/// 建实体时只需传关心的字段。
enum OOTDSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [WardrobeItemEntity.self, LookEntity.self, LookSlotEntity.self, AppSettingEntity.self]
    }
}

/// 迁移计划：目前只有 1 个版本，暂不设迁移阶段。
enum OOTDMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [OOTDSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

// MARK: - 单品

@Model
final class WardrobeItemEntity {
    @Attribute(.unique) var id: String = ""
    var styleType: String = ""
    var colorName: String = ""
    var colorHex: String = ""
    /// 写入时用 `ColorEngine.color(name:hex:)` 立即算好，读取时不再重复计算色差。
    var mappedPresetColor: String?
    var fit: String = "常规"
    var layers: [String] = []
    var originalImagePath: String = ""
    var previewImagePath: String = ""
    var thumbImagePath: String = ""
    var cutoutImagePath: String?
    var cutoutStatus: String = "pending"
    var createdAt: Date = Date(timeIntervalSince1970: 0)
    var updatedAt: Date = Date(timeIntervalSince1970: 0)

    init(id: String = UUID().uuidString.lowercased(),
         styleType: String = "",
         colorName: String = "",
         colorHex: String = "",
         mappedPresetColor: String? = nil,
         fit: String = "常规",
         layers: [String] = [],
         originalImagePath: String = "",
         previewImagePath: String = "",
         thumbImagePath: String = "",
         cutoutImagePath: String? = nil,
         cutoutStatus: String = "pending",
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = id
        self.styleType = styleType
        self.colorName = colorName
        self.colorHex = colorHex
        self.mappedPresetColor = mappedPresetColor
        self.fit = fit
        self.layers = layers
        self.originalImagePath = originalImagePath
        self.previewImagePath = previewImagePath
        self.thumbImagePath = thumbImagePath
        self.cutoutImagePath = cutoutImagePath
        self.cutoutStatus = cutoutStatus
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 灵感

@Model
final class LookEntity {
    @Attribute(.unique) var id: String = ""
    var season: String = "spring_autumn"
    var coverImagePath: String = ""
    var previewImagePath: String = ""
    var thumbImagePath: String = ""
    var createdAt: Date = Date(timeIntervalSince1970: 0)
    var updatedAt: Date = Date(timeIntervalSince1970: 0)

    @Relationship(deleteRule: .cascade, inverse: \LookSlotEntity.look)
    var slots: [LookSlotEntity] = []

    init(id: String = UUID().uuidString.lowercased(),
         season: String = "spring_autumn",
         coverImagePath: String = "",
         previewImagePath: String = "",
         thumbImagePath: String = "",
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = id
        self.season = season
        self.coverImagePath = coverImagePath
        self.previewImagePath = previewImagePath
        self.thumbImagePath = thumbImagePath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 灵感槽位

@Model
final class LookSlotEntity {
    @Attribute(.unique) var id: String = ""
    var layer: String = ""
    var styleType: String = ""
    var colorName: String = ""
    var colorHex: String = ""
    var mappedPresetColor: String?
    var fit: String = "常规"
    var sortOrder: Int = 0
    var look: LookEntity?
    /// 三态覆盖：`auto` 走智能匹配、`manual` 手动指定、`missing` 主动标为缺失。
    var overrideModeRaw: String = "auto"
    /// 仅 `overrideModeRaw == "manual"` 时非空，切到 auto 或 missing 必须置 nil。
    var overrideItemId: String?

    init(id: String = UUID().uuidString.lowercased(),
         layer: String = "",
         styleType: String = "",
         colorName: String = "",
         colorHex: String = "",
         mappedPresetColor: String? = nil,
         fit: String = "常规",
         sortOrder: Int = 0,
         look: LookEntity? = nil,
         overrideModeRaw: String = "auto",
         overrideItemId: String? = nil) {
        self.id = id
        self.layer = layer
        self.styleType = styleType
        self.colorName = colorName
        self.colorHex = colorHex
        self.mappedPresetColor = mappedPresetColor
        self.fit = fit
        self.sortOrder = sortOrder
        self.look = look
        self.overrideModeRaw = overrideModeRaw
        self.overrideItemId = overrideItemId
    }
}

// MARK: - 设置

@Model
final class AppSettingEntity {
    @Attribute(.unique) var key: String = ""
    var value: String = ""
    var updatedAt: Date = Date(timeIntervalSince1970: 0)

    init(key: String = "",
         value: String = "",
         updatedAt: Date = Date()) {
        self.key = key
        self.value = value
        self.updatedAt = updatedAt
    }
}