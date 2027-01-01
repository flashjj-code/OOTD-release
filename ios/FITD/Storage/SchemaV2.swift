import Foundation
import SwiftData

/// 第 2 版本地库结构：V1 四个实体 + 回收站实体 `DeletedWardrobeItemEntity`。
///
/// 只新增一个实体、不给旧实体加字段，迁移走轻量阶段；老数据原样保留。
enum OOTDSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [WardrobeItemEntity.self,
         LookEntity.self,
         LookSlotEntity.self,
         AppSettingEntity.self,
         DeletedWardrobeItemEntity.self]
    }
}

/// 迁移计划：V1 → V2 只新增实体。
enum OOTDMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [OOTDSchemaV1.self, OOTDSchemaV2.self] }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: OOTDSchemaV1.self, toVersion: OOTDSchemaV2.self)]
    }
}

// MARK: - 回收站单品

/// 回收站里的衣橱单品：删除时对原 `WardrobeItemEntity` 做的完整快照。
///
/// - 媒体文件不搬、不改路径；找回时按快照原样复位（`id` 沿用原 id）。
/// - 彻底删除、到期清理、导入备份清空回收站时才删媒体文件。
@Model
final class DeletedWardrobeItemEntity {
    @Attribute(.unique) var id: String = ""
    var styleType: String = ""
    var colorName: String = ""
    var colorHex: String = ""
    var mappedPresetColor: String?
    var fit: String = "常规"
    var layers: [String] = []
    var cutoutStatus: String = "pending"
    var originalImagePath: String = ""
    var previewImagePath: String = ""
    var thumbImagePath: String = ""
    var cutoutImagePath: String?
    var createdAt: Date = Date(timeIntervalSince1970: 0)
    var updatedAt: Date = Date(timeIntervalSince1970: 0)
    var deletedAt: Date = Date(timeIntervalSince1970: 0)
    /// 到期时间 = `deletedAt` + 30 天。
    var autoPurgeAt: Date = Date(timeIntervalSince1970: 0)
    /// 审计来源：`app`（App 内删除）/ `ai`（AI 接口）/ `photo`（拍合照删多件）。
    var source: String = "app"

    init(id: String = "",
         styleType: String = "",
         colorName: String = "",
         colorHex: String = "",
         mappedPresetColor: String? = nil,
         fit: String = "常规",
         layers: [String] = [],
         cutoutStatus: String = "pending",
         originalImagePath: String = "",
         previewImagePath: String = "",
         thumbImagePath: String = "",
         cutoutImagePath: String? = nil,
         createdAt: Date = Date(timeIntervalSince1970: 0),
         updatedAt: Date = Date(timeIntervalSince1970: 0),
         deletedAt: Date = Date(timeIntervalSince1970: 0),
         autoPurgeAt: Date = Date(timeIntervalSince1970: 0),
         source: String = "app") {
        self.id = id
        self.styleType = styleType
        self.colorName = colorName
        self.colorHex = colorHex
        self.mappedPresetColor = mappedPresetColor
        self.fit = fit
        self.layers = layers
        self.cutoutStatus = cutoutStatus
        self.originalImagePath = originalImagePath
        self.previewImagePath = previewImagePath
        self.thumbImagePath = thumbImagePath
        self.cutoutImagePath = cutoutImagePath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.autoPurgeAt = autoPurgeAt
        self.source = source
    }
}
