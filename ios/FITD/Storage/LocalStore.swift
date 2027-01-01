import Foundation
import SwiftData

/// 单品编辑补丁：nil 表示该字段不动。
struct ItemPatch {
    var styleType: String?
    var fit: String?
    var layers: [String]?
    var colorName: String?
    var colorHex: String?

    init(styleType: String? = nil,
         fit: String? = nil,
         layers: [String]? = nil,
         colorName: String? = nil,
         colorHex: String? = nil) {
        self.styleType = styleType
        self.fit = fit
        self.layers = layers
        self.colorName = colorName
        self.colorHex = colorHex
    }

    var isEmpty: Bool {
        styleType == nil && fit == nil && layers == nil && colorName == nil && colorHex == nil
    }
}

/// 本机仓储的唯一入口：所有读写都走这里，派生结果全部交给已定稿引擎。
///
/// 约定：
/// - 图片字段只存相对 `OOTDLocal/` 的路径；
/// - 颜色三元组在写入时用 `ColorEngine.color(name:hex:)` 算好，失败抛 `AppFailure.invalid`；
/// - 列表顺序一律 `createdAt` 降序，同一时刻用抓取数组顺序兜底；
/// - 覆盖三态（auto / manual / missing）互不干扰，删单品只重置指向它的 manual 槽位。
@MainActor
final class LocalStore {
    let container: ModelContainer
    let context: ModelContext
    let media: MediaStore

    /// 允许落库的设置键，其它键一律忽略，密钥不进来。
    private static let allowedSettingKeys: [String] = [
        LocalSettings.seasonKey,
        LocalSettings.tripSeasonKey,
        LocalSettings.visionEnabledKey,
        LocalSettings.visionModeKey,
        LocalSettings.visionProviderKey,
        LocalSettings.visionModelKey,
        LocalSettings.localServerAddressKey,
        LocalSettings.aiReadEnabledKey,
        LocalSettings.aiWriteEnabledKey,
    ]

    private static let backupSettingKeys: [String] = LocalSettings.backupSettingKeys

    init(container: ModelContainer, media: MediaStore) {
        self.container = container
        self.media = media
        let context = ModelContext(container)
        context.autosaveEnabled = false
        self.context = context
    }

    /// 落盘到 `MediaStore.storeURL`（V2 结构 + V1→V2 轻量迁移）。
    static func persistent(media: MediaStore) throws -> LocalStore {
        try media.prepare()
        let configuration = ModelConfiguration(url: media.storeURL)
        let container = try ModelContainer(for: Schema(versionedSchema: OOTDSchemaV2.self),
                                           migrationPlan: OOTDMigrationPlan.self,
                                           configurations: [configuration])
        let store = LocalStore(container: container, media: media)
        // 失败时旧数据原样保留，下次打开再试。
        try? store.simplifyColors()
        return store
    }

    /// 旧版本存下的多色名一次性收敛成单一颜色。只改名称和对应预设色，原色值不动；拿不准的名称保持原样。
    func simplifyColors() throws {
        let items = try fetchItemsOrThrow(), looks = fetchLooks(), trash = try fetchTrash()
        func plain(_ name: String, _ hex: String) -> ColorValue? {
            ColorEngine.single(name: name, hex: hex, keepUnsure: true).name == name ? nil : try? colorValue(name: name, hex: hex)
        }
        try transaction {
            for row in items {
                guard let color = plain(row.colorName, row.colorHex) else { continue }
                (row.colorName, row.mappedPresetColor) = (color.colorName, color.mappedPresetColor)
            }
            for row in trash {
                guard let color = plain(row.colorName, row.colorHex) else { continue }
                (row.colorName, row.mappedPresetColor) = (color.colorName, color.mappedPresetColor)
            }
            for row in looks.flatMap(\.slots) {
                guard let color = plain(row.colorName, row.colorHex) else { continue }
                (row.colorName, row.mappedPresetColor) = (color.colorName, color.mappedPresetColor)
            }
        }
    }

    /// 内存库，供测试与预览使用（V2 结构）。
    static func inMemory(media: MediaStore) throws -> LocalStore {
        try media.prepare()
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Schema(versionedSchema: OOTDSchemaV2.self),
                                           configurations: [configuration])
        return LocalStore(container: container, media: media)
    }

    /// App 启动兜底：内存库，永不抛错。
    static func fallback(media: MediaStore) -> LocalStore {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: Schema(versionedSchema: OOTDSchemaV2.self),
                                            configurations: [configuration])
        return LocalStore(container: container, media: media)
    }

    // MARK: - 设置

    func settings() -> LocalSettings {
        let values = settingValues()
        var result = LocalSettings()
        if let season = values[LocalSettings.seasonKey], seasons.contains(season) {
            result.season = season
        }
        if let trip = values[LocalSettings.tripSeasonKey], seasons.contains(trip) {
            result.tripSeason = trip
        }
        if let enabled = values[LocalSettings.visionEnabledKey] {
            result.visionEnabled = (enabled == "true")
        }
        if let mode = values[LocalSettings.visionModeKey] {
            result.visionMode = mode
        }
        if let provider = values[LocalSettings.visionProviderKey] {
            result.visionProvider = provider
        }
        result.visionModel = values[LocalSettings.visionModelKey] ?? ""
        result.localServerAddress = values[LocalSettings.localServerAddressKey] ?? ""
        if let read = values[LocalSettings.aiReadEnabledKey] {
            result.aiReadEnabled = (read == "true")
        }
        if let write = values[LocalSettings.aiWriteEnabledKey] {
            result.aiWriteEnabled = (write == "true")
        }
        return result
    }

    /// 只落白名单键；失败不抛（下一次写入会重试），界面拿不到异常也不会崩。
    func saveSettings(_ settings: LocalSettings) {
        let existing = fetchSettings()
        do {
            try transaction {
                for (key, value) in settingValues(settings) {
                    upsertSetting(key, value, into: existing)
                }
            }
        } catch {
            return
        }
    }

    func storedSeason() -> String {
        settings().season
    }

    func saveSeason(_ season: String) {
        let value = seasons.contains(season) ? season : LocalSettings.defaultSeason
        do {
            try transaction {
                upsertSetting(LocalSettings.seasonKey, value, into: fetchSettings())
            }
        } catch {
            return
        }
    }

    // MARK: - 单品

    /// createdAt 降序，同一时刻按抓取数组顺序兜底。
    func wardrobeItems() -> [WardrobeItem] {
        orderedByCreatedDesc(fetchItems(), date: { $0.createdAt }).map { record(for: $0) }
    }

    /// 确认清单/拍合照匹配读取衣橱快照：**读取失败必须抛出**（`AppFailure.storage`），
    /// 不能把读失败当空衣橱 → 误报「无匹配/空清单」（② 清单读取失败 vs 无匹配区分）。
    func wardrobeItemsForDeletion() throws -> [WardrobeItem] {
        let items: [WardrobeItemEntity]
        do {
            items = try fetchItemsOrThrow()
        } catch {
            throw AppFailure.storage
        }
        return orderedByCreatedDesc(items, date: { $0.createdAt }).map { record(for: $0) }
    }

    func item(id: String) -> WardrobeItem? {
        fetchItems().first { $0.id == id }.map { record(for: $0) }
    }

    @discardableResult
    func insertItem(_ draft: ItemDraft) throws -> WardrobeItem {
        let color = try colorValue(name: draft.colorName, hex: draft.colorHex)
        let now = Date()
        let entity = WardrobeItemEntity(
            id: draft.id.isEmpty ? UUID().uuidString.lowercased() : draft.id,
            styleType: trimmed(draft.styleType),
            colorName: color.colorName,
            colorHex: color.colorHex,
            mappedPresetColor: color.mappedPresetColor,
            fit: normalizedFit(draft.fit),
            layers: EngineLayers.normalize(draft.layers),
            originalImagePath: draft.originalImagePath,
            previewImagePath: draft.previewImagePath,
            thumbImagePath: draft.thumbImagePath,
            cutoutImagePath: nil,
            cutoutStatus: normalizedCutoutStatus(draft.cutoutStatus),
            createdAt: now,
            updatedAt: now
        )
        do {
            try transaction { context.insert(entity) }
        } catch {
            throw AppFailure.storage
        }
        return record(for: entity)
    }

    func updateItem(id: String, patch: ItemPatch) throws {
        guard let entity = fetchItems().first(where: { $0.id == id }) else {
            throw AppFailure.invalid
        }
        try transaction {
            try apply(patch: patch, to: entity)
            resetIncompatibleOverrides(for: entity)
        }
    }

    /// 删单品（软删）：事务内把单品移入回收站（**保留媒体文件**），并把指向它的 manual 槽位恢复成 auto。
    /// 不存在的 id 静默忽略（保留旧接口契约；AI 接口的「全有或全无 / not_found」由服务层先校验）。
    /// 返回**实际移出件数**（只数真正从衣橱移进回收站的件数，缺失 id 不计、不报错）。
    /// 读取失败（衣橱/回收站/manual 槽位查询异常）必须抛出，不能把读失败当空列表/空操作假成功。
    /// 同一 id 已在回收站里 → `AppFailure.conflict`（拒绝再次软删，保留旧快照，不覆盖；整批不删）。
    @discardableResult
    func deleteItems(ids: [String], source: String = TrashSource.app.rawValue, now: Date = Date()) throws -> Int {
        let wanted = Set(ids)
        guard !wanted.isEmpty else { return 0 }
        let allItems: [WardrobeItemEntity]
        do {
            allItems = try fetchItemsOrThrow()
        } catch {
            throw AppFailure.storage
        }
        let entities = allItems.filter { wanted.contains($0.id) }
        guard !entities.isEmpty else { return 0 }
        let purgeAt = now.addingTimeInterval(30 * 86400)
        let normalizedSource = normalizedTrashSource(source)
        // 循环外取一次已有回收站记录（避免每件都 fetch）；查询失败必须抛出，不能当空。
        let existingTrashById: [String: DeletedWardrobeItemEntity]
        do {
            existingTrashById = Dictionary(try fetchTrash().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            throw AppFailure.storage
        }
        // 同一 id 已在最近删除里：再次软删会覆盖旧快照（旧删除时间/来源丢失），拒绝并保留旧快照。
        if entities.contains(where: { existingTrashById[$0.id] != nil }) {
            throw AppFailure.conflict
        }
        // 需要回 auto 的 manual 槽位在事务外先读；读失败同样抛出（不能静默漏清槽位或误删）。
        let manualSlots: [LookSlotEntity]
        do {
            manualSlots = try manualSlotEntitiesOrThrow()
        } catch {
            throw AppFailure.storage
        }
        do {
            try transaction {
                for slot in manualSlots {
                    guard let itemId = slot.overrideItemId, wanted.contains(itemId) else { continue }
                    slot.overrideModeRaw = "auto"
                    slot.overrideItemId = nil
                }
                for entity in entities {
                    let trashed = DeletedWardrobeItemEntity(
                        id: entity.id,
                        styleType: entity.styleType,
                        colorName: entity.colorName,
                        colorHex: entity.colorHex,
                        mappedPresetColor: entity.mappedPresetColor,
                        fit: entity.fit,
                        layers: entity.layers,
                        cutoutStatus: entity.cutoutStatus,
                        originalImagePath: entity.originalImagePath,
                        previewImagePath: entity.previewImagePath,
                        thumbImagePath: entity.thumbImagePath,
                        cutoutImagePath: entity.cutoutImagePath,
                        createdAt: entity.createdAt,
                        updatedAt: now,
                        deletedAt: now,
                        autoPurgeAt: purgeAt,
                        source: normalizedSource)
                    context.insert(trashed)
                    context.delete(entity)
                }
            }
        } catch {
            throw AppFailure.storage
        }
        return entities.count
    }

    // MARK: - 补偿（保存失败整批回滚用，复审 ①）

    /// 补偿：硬删「本次刚插入」的单品——**不进回收站**，也不动其它行与媒体文件。
    ///
    /// 只给 `CaptureService` 的保存事务回滚用：调用方必须保证 id 是同一批刚插入的，
    /// 因此这里不复用 `deleteItems`（软删）也不清理手动指定（新行还没有任何引用）。
    func rollbackInsertedItem(id: String) throws {
        guard let entity = fetchItems().first(where: { $0.id == id }) else { return }
        do {
            try transaction { context.delete(entity) }
        } catch {
            throw AppFailure.storage
        }
    }

    /// 补偿：硬删「本次刚插入」的灵感（槽位随 `.cascade` 一起删）；媒体文件由调用方按 id 清理。
    func rollbackInsertedLook(id: String) throws {
        guard let look = fetchLooks().first(where: { $0.id == id }) else { return }
        do {
            try transaction { context.delete(look) }
        } catch {
            throw AppFailure.storage
        }
    }

    // MARK: - 最近删除（回收站）

    /// 回收站列表：最近删除在前（`deletedAt` 降序，同时刻按 id）。查询失败抛出，不当作空。
    func trashItems() throws -> [TrashedItem] {
        try fetchTrash().map { trashItem($0) }.sorted { lhs, rhs in
            if lhs.deletedAt != rhs.deletedAt { return lhs.deletedAt > rhs.deletedAt }
            return lhs.id < rhs.id
        }
    }

    func trashCount() throws -> Int { try fetchTrash().count }

    /// 找回：原 id 已存在 → `AppFailure.exists`；已过期未清理 → 先清理再 `AppFailure.notFound`。
    /// 只恢复单品本身；灵感里原来的手动指定不恢复（删除时已被清成 auto）。
    @discardableResult
    func restoreTrashItem(id: String, now: Date = Date()) throws -> TrashedItem {
        let entity = try trashEntity(id: id)
        if entity.autoPurgeAt <= now {
            // 过期未清理：先清掉快照；只删不再被在用单品/灵感/其他回收站快照引用的文件。
            let candidates = mediaPaths(for: entity)
            let referenced = try referencedMediaPathsOrThrow(excludingTrashIds: [entity.id])
            do {
                try transaction { context.delete(entity) }
            } catch {
                throw AppFailure.storage
            }
            media.removeFiles(candidates.filter { !referenced.contains($0) })
            throw AppFailure.notFound
        }
        let activeItems: [WardrobeItemEntity]
        do {
            activeItems = try fetchItemsOrThrow()
        } catch {
            throw AppFailure.storage
        }
        if activeItems.contains(where: { $0.id == id }) { throw AppFailure.exists }
        let restored = trashItem(entity)
        do {
            try transaction {
                let item = WardrobeItemEntity(id: entity.id,
                                              styleType: entity.styleType,
                                              colorName: entity.colorName,
                                              colorHex: entity.colorHex,
                                              mappedPresetColor: entity.mappedPresetColor,
                                              fit: entity.fit,
                                              layers: entity.layers,
                                              originalImagePath: entity.originalImagePath,
                                              previewImagePath: entity.previewImagePath,
                                              thumbImagePath: entity.thumbImagePath,
                                              cutoutImagePath: entity.cutoutImagePath,
                                              cutoutStatus: entity.cutoutStatus,
                                              createdAt: entity.createdAt,
                                              updatedAt: now)
                context.insert(item)
                context.delete(entity)
            }
        } catch {
            throw AppFailure.storage
        }
        return restored
    }

    /// 彻底删除：删回收站实体；**只删不再被任何在用单品/灵感/其他回收站快照引用的媒体文件**
    /// （同 id 重建复用图片、或另一条记录仍引用同一相对路径时，文件必须留着）。
    func purgeTrashItem(id: String) throws {
        let entity = try trashEntity(id: id)
        let candidates = mediaPaths(for: entity)
        // 事务前算引用集：此时要删的快照仍在库里，按 id 排除它。
        let referenced = try referencedMediaPathsOrThrow(excludingTrashIds: [entity.id])
        do {
            try transaction { context.delete(entity) }
        } catch {
            throw AppFailure.storage
        }
        media.removeFiles(candidates.filter { !referenced.contains($0) })
    }

    /// 到期清理（幂等）：`autoPurgeAt <= now` 的全部删实体，再删不再被引用的文件；返回清理件数。
    /// 回收站查询失败会抛出 `AppFailure.storage`，不会把查询异常当空。
    @discardableResult
    func purgeExpiredTrash(now: Date = Date()) throws -> Int {
        let all: [DeletedWardrobeItemEntity]
        do {
            all = try fetchTrash()
        } catch {
            throw AppFailure.storage
        }
        let expired = all.filter { $0.autoPurgeAt <= now }
        guard !expired.isEmpty else { return 0 }
        let expiredIds = Set(expired.map(\.id))
        let candidates = expired.flatMap { mediaPaths(for: $0) }
        let referenced = try referencedMediaPathsOrThrow(excludingTrashIds: expiredIds)
        do {
            try transaction {
                for entity in expired { context.delete(entity) }
            }
        } catch {
            throw AppFailure.storage
        }
        media.removeFiles(candidates.filter { !referenced.contains($0) })
        return expired.count
    }

    func batchUpdate(ids: [String], patch: ItemPatch) throws {
        let wanted = Set(ids)
        guard !wanted.isEmpty, !patch.isEmpty else { return }
        let entities = fetchItems().filter { wanted.contains($0.id) }
        guard !entities.isEmpty else { return }
        try transaction {
            for entity in entities {
                try apply(patch: patch, to: entity)
                resetIncompatibleOverrides(for: entity)
            }
        }
    }

    func setCutout(id: String, cutoutImagePath: String?, status: String) throws {
        guard let entity = fetchItems().first(where: { $0.id == id }) else {
            throw AppFailure.invalid
        }
        let path = (cutoutImagePath?.isEmpty == false) ? cutoutImagePath : nil
        try transaction {
            entity.cutoutImagePath = path
            entity.cutoutStatus = normalizedCutoutStatus(status)
            entity.updatedAt = Date()
        }
    }

    func pendingCutoutItems() -> [WardrobeItem] {
        wardrobeItems().filter { $0.cutoutStatus == "pending" }
    }

    // MARK: - 灵感

    func allLooks() -> [LookRecord] {
        orderedByCreatedDesc(fetchLooks(), date: { $0.createdAt }).map { record(for: $0) }
    }

    func looks(season: String) -> [LookRecord] {
        allLooks().filter { $0.season == season }
    }

    func look(id: String) -> LookRecord? {
        fetchLooks().first { $0.id == id }.map { record(for: $0) }
    }

    @discardableResult
    func insertLook(_ draft: LookDraft) throws -> LookRecord {
        let season = try validatedSeason(draft.season)
        var prepared = [(draft: SlotDraft, color: ColorValue)]()
        for slot in draft.slots {
            var value = slot
            value.layer = try validatedLayer(slot.layer)
            let color = try colorValue(name: slot.colorName, hex: slot.colorHex)
            prepared.append((value, color))
        }
        let now = Date()
        let look = LookEntity(id: draft.id.isEmpty ? UUID().uuidString.lowercased() : draft.id,
                              season: season,
                              coverImagePath: draft.coverImagePath,
                              previewImagePath: draft.previewImagePath,
                              thumbImagePath: draft.thumbImagePath,
                              createdAt: now,
                              updatedAt: now)
        do {
            try transaction {
                context.insert(look)
                for (index, entry) in prepared.enumerated() {
                    let state = overrideValues(entry.draft.override)
                    let slot = LookSlotEntity(id: entry.draft.id.isEmpty ? UUID().uuidString.lowercased() : entry.draft.id,
                                              layer: entry.draft.layer,
                                              styleType: trimmed(entry.draft.styleType),
                                              colorName: entry.color.colorName,
                                              colorHex: entry.color.colorHex,
                                              mappedPresetColor: entry.color.mappedPresetColor,
                                              fit: normalizedFit(entry.draft.fit),
                                              sortOrder: index,
                                              overrideModeRaw: state.mode,
                                              overrideItemId: state.itemId)
                    context.insert(slot)
                    slot.look = look
                }
            }
        } catch {
            throw AppFailure.storage
        }
        return record(for: look)
    }

    func updateLook(id: String, season: String?) throws {
        guard let look = fetchLooks().first(where: { $0.id == id }) else {
            throw AppFailure.invalid
        }
        try transaction {
            if let season {
                look.season = try validatedSeason(season)
            }
            look.updatedAt = Date()
        }
    }

    /// 整组替换槽位。同 id 且 layer 与 styleType 未变的槽位保留原有覆盖；
    /// 变了或新加的槽位一律 auto / nil（与后端 `setSlots` 一致）。
    func replaceSlots(lookId: String, slots: [SlotDraft], season: String?) throws {
        guard let look = fetchLooks().first(where: { $0.id == lookId }) else {
            throw AppFailure.invalid
        }
        var prepared = [(id: String, draft: SlotDraft, color: ColorValue)]()
        var seenIds = Set<String>()
        for slot in slots {
            var value = slot
            value.layer = try validatedLayer(slot.layer)
            let color = try colorValue(name: slot.colorName, hex: slot.colorHex)
            let slotId = value.id.isEmpty ? UUID().uuidString.lowercased() : value.id
            guard !seenIds.contains(slotId) else { throw AppFailure.invalid }
            seenIds.insert(slotId)
            prepared.append((slotId, value, color))
        }
        let nextSeason = try season.map { try validatedSeason($0) }
        let existing = sortedSlots(look.slots)
        try transaction {
            if let nextSeason {
                look.season = nextSeason
            }
            var keptIds = Set<String>()
            for (index, entry) in prepared.enumerated() {
                let styleType = trimmed(entry.draft.styleType)
                let fit = normalizedFit(entry.draft.fit)
                if let old = existing.first(where: { $0.id == entry.id }) {
                    keptIds.insert(old.id)
                    let unchanged = old.layer == entry.draft.layer && old.styleType == styleType
                    old.layer = entry.draft.layer
                    old.styleType = styleType
                    old.fit = fit
                    old.colorName = entry.color.colorName
                    old.colorHex = entry.color.colorHex
                    old.mappedPresetColor = entry.color.mappedPresetColor
                    old.sortOrder = index
                    if !unchanged {
                        old.overrideModeRaw = "auto"
                        old.overrideItemId = nil
                    }
                } else {
                    let slot = LookSlotEntity(id: entry.id,
                                              layer: entry.draft.layer,
                                              styleType: styleType,
                                              colorName: entry.color.colorName,
                                              colorHex: entry.color.colorHex,
                                              mappedPresetColor: entry.color.mappedPresetColor,
                                              fit: fit,
                                              sortOrder: index,
                                              overrideModeRaw: "auto",
                                              overrideItemId: nil)
                    context.insert(slot)
                    slot.look = look
                }
            }
            for old in existing where !keptIds.contains(old.id) {
                context.delete(old)
            }
            look.updatedAt = Date()
        }
    }

    func deleteLook(id: String) throws {
        guard let look = fetchLooks().first(where: { $0.id == id }) else { return }
        let paths = [look.coverImagePath, look.previewImagePath, look.thumbImagePath].filter { !$0.isEmpty }
        try transaction { context.delete(look) }
        media.removeFiles(paths)
    }

    func slot(id: String) -> SlotRecord? {
        fetchSlots().first { $0.id == id }.map { slotRecord(for: $0, lookId: $0.look?.id ?? "") }
    }

    /// 手动指定单品：必须存在、与槽位兼容，且同一套灵感里没被别的槽位占用。
    func setOverride(slotId: String, itemId: String) throws {
        let target = trimmed(itemId)
        guard !target.isEmpty else { throw AppFailure.invalid }
        guard let slot = fetchSlots().first(where: { $0.id == slotId }) else {
            throw AppFailure.invalid
        }
        guard let item = fetchItems().first(where: { $0.id == target }) else {
            throw AppFailure.invalid
        }
        guard MatcherEngine.compatible(slot: engineSlot(for: slot), item: engineItem(for: item)) else {
            throw AppFailure.invalid
        }
        let lookId = slot.look?.id ?? ""
        let occupied = fetchSlots().contains { other in
            other.id != slot.id
                && other.overrideModeRaw == "manual"
                && other.overrideItemId == target
                && (other.look?.id ?? "") == lookId
        }
        guard !occupied else { throw AppFailure.invalid }
        try transaction {
            slot.overrideModeRaw = "manual"
            slot.overrideItemId = target
        }
    }

    func setMissing(slotId: String) throws {
        guard let slot = fetchSlots().first(where: { $0.id == slotId }) else {
            throw AppFailure.invalid
        }
        try transaction {
            slot.overrideModeRaw = "missing"
            slot.overrideItemId = nil
        }
    }

    func clearOverride(slotId: String) throws {
        guard let slot = fetchSlots().first(where: { $0.id == slotId }) else {
            throw AppFailure.invalid
        }
        try transaction {
            slot.overrideModeRaw = "auto"
            slot.overrideItemId = nil
        }
    }

    // MARK: - 派生结果（全部交给引擎）

    func engineItems() -> [EngineItem] {
        wardrobeItems().map(\.engine)
    }

    func engineSlots() -> [EngineSlot] {
        allLooks().flatMap { $0.slots.map(\.engine) }
    }

    /// 指定季度的槽位，按灵感 createdAt 降序、槽位 sortOrder 升序。
    private func engineSlots(season: String) -> [EngineSlot] {
        looks(season: season).flatMap { $0.slots.map(\.engine) }
    }

    func matches(lookId: String) -> [MatchRow] {
        guard let look = look(id: lookId) else { return [] }
        return MatcherEngine.match(slots: look.slots.map(\.engine), items: engineItems())
    }

    func lookCounts(season: String) -> [String: Look.Counts] {
        Self.lookCounts(records: looks(season: season), items: engineItems())
    }

    nonisolated static func lookCounts(records: [LookRecord], items: [EngineItem],
                                       cancelled: () -> Bool = { false }) -> [String: Look.Counts] {
        var result = [String: Look.Counts]()
        for look in records {
            if cancelled() { break }
            let rows = MatcherEngine.match(slots: look.slots.map(\.engine), items: items)
            var hit = 0
            var alt = 0
            var miss = 0
            for row in rows {
                switch row.status {
                case MatchStatus.hit: hit += 1
                case MatchStatus.alt: alt += 1
                default: miss += 1
                }
            }
            result[look.id] = Look.Counts(hit: hit, alt: alt, miss: miss)
        }
        return result
    }

    func needs(season: String) -> [NeedRow] {
        NeedsEngine.scan(slots: engineSlots(season: season), items: engineItems())
    }

    /// 出游打包（V2.3 B5/B6 扩参：倾向、主题色、自选灵感；缺省值与旧调用完全兼容）。
    func packing(season: String,
                 nights: Int,
                 tendency: TripTendency = .minimal,
                 themeColor: String? = nil,
                 themeColors: [String] = [],
                 selectedLookIds: Set<String>? = nil) -> PackingResult {
        let seasonLooks = looks(season: season)
        let plan = PackingEngine.plan(season: season,
                                  nights: nights,
                                  covers: seasonLooks.map(\.cover),
                                  slots: seasonLooks.flatMap { $0.slots.map(\.engine) },
                                  items: engineItems(),
                                  tendency: tendency,
                                  themeColor: themeColor,
                                  selectedLookIds: selectedLookIds,
                                  themeColors: themeColors)
        return mergingTwins(plan)
    }

    /// 同一张照片存过几次就有几条记录，灵感各自匹配到不同的一条时，打包只带一件。
    func mergingTwins(_ plan: PackingResult) -> PackingResult {
        let paths = Dictionary(fetchItems().map { ($0.id, $0.thumbImagePath) }, uniquingKeysWith: { first, _ in first })
        return Self.mergingTwins(plan, urls: paths.mapValues { media.url(for: $0) })
    }

    nonisolated static func mergingTwins(_ plan: PackingResult, urls: [String: URL]) -> PackingResult {
        var prints = [String: PhotoPrint?]()
        func print(_ id: String) -> PhotoPrint? {
            if let known = prints[id] { return known }
            let value = urls[id].flatMap { PhotoPrint(url: $0) }
            prints[id] = .some(value)
            return value
        }
        return PackingEngine.merging(plan) { a, b in
            guard let left = print(a.id), let right = print(b.id) else { return false }
            return left.matches(right)
        }
    }

    private static let keptPrefix = "declutter.keep."

    func keptItemIDs() throws -> Set<String> {
        let settings = try context.fetch(FetchDescriptor<AppSettingEntity>())
        return Set(settings.filter { $0.key.hasPrefix(Self.keptPrefix) }.map(\.value))
    }

    private func writeReminder(_ id: String, enabled: Bool) throws {
        let settings = try context.fetch(FetchDescriptor<AppSettingEntity>())
        let key = Self.keptPrefix + id
        if enabled {
            if let setting = settings.first(where: { $0.key == key }) { context.delete(setting) }
        } else {
            upsertSetting(key, id, into: settings)
        }
    }

    func setReminder(_ id: String, enabled: Bool) throws {
        guard try fetchItemsOrThrow().contains(where: { $0.id == id }) else { throw AppFailure.invalid }
        try transaction { try writeReminder(id, enabled: enabled) }
    }

    func declutter(nowMs: Int64) async throws -> DeclutterResult {
        let records = try aiItems()
        let looks = try aiLooks()
        let kept = try keptItemIDs()
        let count = looks.count
        let slots = looks.flatMap { $0.slots.map(\.engine) }
        let candidates = records.filter { !kept.contains($0.id) }.map(\.engine)
        let outcome = await Task.detached(priority: .userInitiated) {
            DeclutterEngine.evaluate(totalLooks: count, slots: slots, items: candidates, nowMs: nowMs)
        }.value
        try Task.checkCancellation()
        let items = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return DeclutterResult(coldStart: outcome.coldStart,
                               totalLooks: outcome.totalLooks,
                               minLooksRequired: outcome.minLooksRequired,
                               items: outcome.items.compactMap { items[$0.id]?.garment },
                               kept: records.filter { kept.contains($0.id) }.map(\.garment))
    }

    /// 对齐 `/api/wardrobe/:id/looks`：manual 优先，其次 hit，再次 alt，灵感按 createdAt 降序。
    func relatedLooks(itemId: String) -> [RelatedLook] {
        guard let entity = fetchItems().first(where: { $0.id == itemId }) else { return [] }
        let item = engineItem(for: entity)
        var result = [RelatedLook]()
        for look in allLooks() {
            let statuses = look.slots.map { DeclutterEngine.eligibility(slot: $0.engine, item: item) }
            let status: String
            if statuses.contains("manual") {
                status = "manual"
            } else if statuses.contains(MatchStatus.hit) {
                status = MatchStatus.hit
            } else if statuses.contains(MatchStatus.alt) {
                status = MatchStatus.alt
            } else {
                continue
            }
            result.append(RelatedLook(id: look.id,
                                      thumb_image_path: look.thumbImagePath,
                                      preview_image_path: look.previewImagePath,
                                      status: status))
        }
        return result
    }

    // MARK: - 备份

    /// 只收被引用的媒体相对路径（去重保序），设置只收白名单键。
    func exportSnapshot() -> BackupSnapshot {
        let items = wardrobeItems()
        let looks = allLooks()
        let current = settings()
        var stored = [String: String]()
        for (key, value) in settingValues(current) where LocalStore.backupSettingKeys.contains(key) {
            stored[key] = value
        }
        var paths = [String]()
        var seen = Set<String>()
        func append(_ path: String) {
            guard !path.isEmpty, !seen.contains(path) else { return }
            seen.insert(path)
            paths.append(path)
        }
        for item in items {
            append(item.originalImagePath)
            append(item.previewImagePath)
            append(item.thumbImagePath)
            append(item.cutoutImagePath ?? "")
        }
        for look in looks {
            append(look.coverImagePath)
            append(look.previewImagePath)
            append(look.thumbImagePath)
        }
        let data = BackupData(wardrobeItems: items.map(backupItem),
                              looks: looks.map(backupLook),
                              settings: stored)
        return BackupSnapshot(data: data, mediaPaths: paths)
    }

    /// 用备份数据整体覆盖：同一个事务内按 id 合并删除与写入，白名单设置之外的键保持不动。
    func replaceAll(with data: BackupData) throws {
        let backupKeys = Set(LocalStore.backupSettingKeys)
        let incomingSettings = data.settings.filter { backupKeys.contains($0.key) }
        let existingItems = fetchItems()
        let existingLooks = fetchLooks()
        let existingSettings = fetchSettings()
        let existingTrash: [DeletedWardrobeItemEntity]
        do {
            existingTrash = try fetchTrash()
        } catch {
            // 查询失败必须传播：调用方（BackupService）会回滚数据库与媒体，不能把异常当空继续导入。
            throw AppFailure.storage
        }
        let incomingItemIds = Set(data.wardrobeItems.map(\.id))
        let incomingLookIds = Set(data.looks.map(\.id))
        do {
            try transaction {
                for entity in existingItems where !incomingItemIds.contains(entity.id) {
                    context.delete(entity)
                }
                var itemIndex = [String: WardrobeItemEntity]()
                for entity in existingItems where incomingItemIds.contains(entity.id) {
                    itemIndex[entity.id] = entity
                }
                for backup in data.wardrobeItems {
                    let entity: WardrobeItemEntity
                    if let found = itemIndex[backup.id] {
                        entity = found
                    } else {
                        entity = WardrobeItemEntity(id: backup.id)
                        context.insert(entity)
                    }
                    apply(backup: backup, to: entity)
                }
                for entity in existingLooks where !incomingLookIds.contains(entity.id) {
                    context.delete(entity)
                }
                var lookIndex = [String: LookEntity]()
                for entity in existingLooks where incomingLookIds.contains(entity.id) {
                    lookIndex[entity.id] = entity
                }
                for backup in data.looks {
                    let look: LookEntity
                    if let found = lookIndex[backup.id] {
                        look = found
                    } else {
                        look = LookEntity(id: backup.id)
                        context.insert(look)
                    }
                    look.season = try validatedSeason(backup.season)
                    look.coverImagePath = backup.coverImagePath
                    look.previewImagePath = backup.previewImagePath
                    look.thumbImagePath = backup.thumbImagePath
                    look.createdAt = dateFromISO(backup.createdAt)
                    look.updatedAt = dateFromISO(backup.updatedAt)
                    let ordered = backup.slots.enumerated()
                        .sorted { lhs, rhs in
                            if lhs.element.sortOrder != rhs.element.sortOrder {
                                return lhs.element.sortOrder < rhs.element.sortOrder
                            }
                            return lhs.offset < rhs.offset
                        }
                        .map(\.element)
                    let incomingSlotIds = Set(ordered.map(\.id))
                    let oldSlots = look.slots
                    for slot in oldSlots where !incomingSlotIds.contains(slot.id) {
                        context.delete(slot)
                    }
                    var slotIndex = [String: LookSlotEntity]()
                    for slot in oldSlots where incomingSlotIds.contains(slot.id) {
                        slotIndex[slot.id] = slot
                    }
                    for (index, backupSlot) in ordered.enumerated() {
                        let slot: LookSlotEntity
                        if let found = slotIndex[backupSlot.id] {
                            slot = found
                        } else {
                            slot = LookSlotEntity(id: backupSlot.id)
                            context.insert(slot)
                            slot.look = look
                        }
                        apply(backup: backupSlot,
                              sortOrder: index,
                              to: slot,
                              itemIds: incomingItemIds)
                    }
                }
                for entity in existingSettings where backupKeys.contains(entity.key) && incomingSettings[entity.key] == nil {
                    context.delete(entity)
                }
                for (key, value) in incomingSettings {
                    upsertSetting(key, value, into: existingSettings)
                }
                // 回收站不进备份：导入会用备份整体覆盖，清空回收站记录。
                // 这里**不删文件**：BackupService 导入时先把旧 Media 整体移到 rollback 目录、把备份解出的新 Media 换入 live，
                // 旧回收站的文件已随 rollback 一起丢弃；而且同名相对路径此时可能正是刚随备份恢复回来的单品图片，
                // 在这里 removeFiles 会把刚导入的单品图片删坏（盲审 M1）。
                for entity in existingTrash {
                    context.delete(entity)
                }
            }
        } catch {
            throw AppFailure.storage
        }
        // 旧备份可能带多色名。收敛失败不影响已恢复的数据，下次打开再试。
        try? simplifyColors()
    }

    // MARK: - 抓取与排序

    /// 非抛出抓取（仅用于展示/派生查询；读失败为空不用于写路径的「实际提交计数」）。
    private func fetchItems() -> [WardrobeItemEntity] {
        (try? context.fetch(FetchDescriptor<WardrobeItemEntity>())) ?? []
    }

    /// 抛出版抓取：写路径（deleteItems / 引用集计算 / 找回存在性校验）不得把读失败当空。
    private func fetchItemsOrThrow() throws -> [WardrobeItemEntity] {
        if let failure = itemFetchFailureForTesting { throw failure }
        return try context.fetch(FetchDescriptor<WardrobeItemEntity>())
    }

    private func fetchLooks() -> [LookEntity] {
        (try? context.fetch(FetchDescriptor<LookEntity>())) ?? []
    }

    private func fetchLooksOrThrow() throws -> [LookEntity] {
        try context.fetch(FetchDescriptor<LookEntity>())
    }

    private func fetchSlots() -> [LookSlotEntity] {
        (try? context.fetch(FetchDescriptor<LookSlotEntity>())) ?? []
    }

    private func fetchSettings() -> [AppSettingEntity] {
        (try? context.fetch(FetchDescriptor<AppSettingEntity>())) ?? []
    }

    /// 只取 overrideModeRaw == "manual" 的槽位，再在内存里按被删 id 过滤。
    private func manualSlotEntities() -> [LookSlotEntity] {
        let descriptor = FetchDescriptor<LookSlotEntity>(
            predicate: #Predicate<LookSlotEntity> { $0.overrideModeRaw == "manual" }
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 抛出式 manual 槽位抓取：删除路径读失败要抛出，不静默漏清 manual 槽位。
    private func manualSlotEntitiesOrThrow() throws -> [LookSlotEntity] {
        let descriptor = FetchDescriptor<LookSlotEntity>(
            predicate: #Predicate<LookSlotEntity> { $0.overrideModeRaw == "manual" }
        )
        return try context.fetch(descriptor)
    }

    private func orderedByCreatedDesc<Element>(_ elements: [Element], date: (Element) -> Date) -> [Element] {
        elements.enumerated()
            .sorted { lhs, rhs in
                let left = date(lhs.element)
                let right = date(rhs.element)
                if left != right { return left > right }
                return lhs.offset > rhs.offset
            }
            .map(\.element)
    }

    private func sortedSlots(_ slots: [LookSlotEntity]) -> [LookSlotEntity] {
        slots.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.sortOrder != rhs.element.sortOrder {
                    return lhs.element.sortOrder < rhs.element.sortOrder
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - 值类型转换

    private func record(for entity: WardrobeItemEntity) -> WardrobeItem {
        WardrobeItem(id: entity.id,
                     styleType: entity.styleType,
                     colorName: entity.colorName,
                     colorHex: entity.colorHex,
                     mappedPresetColor: entity.mappedPresetColor,
                     fit: entity.fit,
                     layers: entity.layers,
                     originalImagePath: entity.originalImagePath,
                     previewImagePath: entity.previewImagePath,
                     thumbImagePath: entity.thumbImagePath,
                     cutoutImagePath: entity.cutoutImagePath,
                     cutoutStatus: entity.cutoutStatus,
                     createdAt: entity.createdAt,
                     updatedAt: entity.updatedAt)
    }

    private func record(for look: LookEntity) -> LookRecord {
        LookRecord(id: look.id,
                   season: look.season,
                   coverImagePath: look.coverImagePath,
                   previewImagePath: look.previewImagePath,
                   thumbImagePath: look.thumbImagePath,
                   createdAt: look.createdAt,
                   updatedAt: look.updatedAt,
                   slots: sortedSlots(look.slots).map { slotRecord(for: $0, lookId: look.id) })
    }

    private func slotRecord(for slot: LookSlotEntity, lookId: String) -> SlotRecord {
        SlotRecord(id: slot.id,
                   lookId: lookId,
                   layer: slot.layer,
                   styleType: slot.styleType,
                   fit: slot.fit,
                   colorName: slot.colorName,
                   colorHex: slot.colorHex,
                   mappedPresetColor: slot.mappedPresetColor,
                   sortOrder: slot.sortOrder,
                   overrideModeRaw: slot.overrideModeRaw,
                   overrideItemId: slot.overrideItemId)
    }

    private func engineItem(for entity: WardrobeItemEntity) -> EngineItem {
        EngineItem(id: entity.id,
                   styleType: entity.styleType,
                   fit: entity.fit,
                   layers: entity.layers,
                   colorName: entity.colorName,
                   colorHex: entity.colorHex,
                   mappedPresetColor: entity.mappedPresetColor,
                   createdAtMs: Int64((entity.createdAt.timeIntervalSince1970 * 1000).rounded()))
    }

    private func engineSlot(for slot: LookSlotEntity) -> EngineSlot {
        EngineSlot(id: slot.id,
                   lookId: slot.look?.id ?? "",
                   layer: slot.layer,
                   styleType: slot.styleType,
                   fit: slot.fit,
                   colorName: slot.colorName,
                   colorHex: slot.colorHex,
                   mappedPresetColor: slot.mappedPresetColor,
                   override: SlotOverride(mode: slot.overrideModeRaw, itemId: slot.overrideItemId))
    }

    private func backupItem(_ item: WardrobeItem) -> BackupItem {
        BackupItem(id: item.id,
                   styleType: item.styleType,
                   colorName: item.colorName,
                   colorHex: item.colorHex,
                   mappedPresetColor: item.mappedPresetColor,
                   fit: item.fit,
                   layers: item.layers,
                   originalImagePath: item.originalImagePath,
                   previewImagePath: item.previewImagePath,
                   thumbImagePath: item.thumbImagePath,
                   cutoutImagePath: item.cutoutImagePath,
                   cutoutStatus: item.cutoutStatus,
                   createdAt: isoString(item.createdAt),
                   updatedAt: isoString(item.updatedAt))
    }

    private func backupLook(_ look: LookRecord) -> BackupLook {
        BackupLook(id: look.id,
                   season: look.season,
                   coverImagePath: look.coverImagePath,
                   previewImagePath: look.previewImagePath,
                   thumbImagePath: look.thumbImagePath,
                   createdAt: isoString(look.createdAt),
                   updatedAt: isoString(look.updatedAt),
                   slots: look.slots.map { slot in
                       BackupSlot(id: slot.id,
                                  layer: slot.layer,
                                  styleType: slot.styleType,
                                  colorName: slot.colorName,
                                  colorHex: slot.colorHex,
                                  mappedPresetColor: slot.mappedPresetColor,
                                  fit: slot.fit,
                                  sortOrder: slot.sortOrder,
                                  overrideMode: slot.overrideModeRaw,
                                  overrideItemId: slot.overrideItemId)
                   })
    }

    // MARK: - 写入细节

    // 备份解压期间，Intent 或抠图仍可能提交写入。安装前须确认没有并发提交。
    private(set) var commitRevision = 0

    private func transaction(_ body: () throws -> Void) throws {
        do {
            try body()
            try context.save()
            commitRevision += 1
        } catch {
            context.rollback()
            throw error
        }
    }

    private func apply(patch: ItemPatch, to entity: WardrobeItemEntity) throws {
        if let styleType = patch.styleType {
            entity.styleType = trimmed(styleType)
        }
        if let fit = patch.fit {
            entity.fit = normalizedFit(fit)
        }
        if let layers = patch.layers {
            entity.layers = EngineLayers.normalize(layers)
        }
        if patch.colorName != nil || patch.colorHex != nil {
            let color = try colorValue(name: patch.colorName ?? entity.colorName,
                                       hex: patch.colorHex ?? entity.colorHex)
            entity.colorName = color.colorName
            entity.colorHex = color.colorHex
            entity.mappedPresetColor = color.mappedPresetColor
        }
        entity.updatedAt = Date()
    }

    /// 层或款式变化后，指向该单品但已不兼容的手动覆盖恢复自动（与后端 `updateItem` 一致）。
    private func resetIncompatibleOverrides(for entity: WardrobeItemEntity) {
        let item = engineItem(for: entity)
        for slot in manualSlotEntities() {
            guard slot.overrideItemId == entity.id else { continue }
            if !MatcherEngine.compatible(slot: engineSlot(for: slot), item: item) {
                slot.overrideModeRaw = "auto"
                slot.overrideItemId = nil
            }
        }
    }

    private func apply(backup: BackupItem, to entity: WardrobeItemEntity) {
        entity.styleType = trimmed(backup.styleType)
        entity.colorName = trimmed(backup.colorName)
        entity.colorHex = backup.colorHex
        entity.mappedPresetColor = backup.mappedPresetColor
        entity.fit = normalizedFit(backup.fit)
        entity.layers = EngineLayers.normalize(backup.layers)
        entity.originalImagePath = backup.originalImagePath
        entity.previewImagePath = backup.previewImagePath
        entity.thumbImagePath = backup.thumbImagePath
        entity.cutoutImagePath = backup.cutoutImagePath
        entity.cutoutStatus = normalizedCutoutStatus(backup.cutoutStatus)
        entity.createdAt = dateFromISO(backup.createdAt)
        entity.updatedAt = dateFromISO(backup.updatedAt)
    }

    private func apply(backup: BackupSlot, sortOrder: Int, to slot: LookSlotEntity, itemIds: Set<String>) {
        slot.layer = backup.layer
        slot.styleType = trimmed(backup.styleType)
        slot.colorName = trimmed(backup.colorName)
        slot.colorHex = backup.colorHex
        slot.mappedPresetColor = backup.mappedPresetColor
        slot.fit = normalizedFit(backup.fit)
        slot.sortOrder = sortOrder
        let mode = overrideValues(SlotOverride(mode: backup.overrideMode, itemId: backup.overrideItemId))
        if mode.mode == "manual", let itemId = mode.itemId, itemIds.contains(itemId) {
            slot.overrideModeRaw = "manual"
            slot.overrideItemId = itemId
        } else {
            slot.overrideModeRaw = (mode.mode == "missing") ? "missing" : "auto"
            slot.overrideItemId = nil
        }
    }

    private func mediaPaths(for entity: WardrobeItemEntity) -> [String] {
        [entity.originalImagePath,
         entity.previewImagePath,
         entity.thumbImagePath,
         entity.cutoutImagePath ?? ""]
            .filter { !$0.isEmpty }
    }

    /// 测试注入：模拟回收站查询失败（验证导入/清理不会把查询异常当空）。
    var trashFetchFailureForTesting: Error?

    /// 测试注入：模拟衣橱单品查询失败（验证删除/引用集计算不会把读失败当空结果假成功）。
    var itemFetchFailureForTesting: Error?

    /// 取回收站实体；查询失败直接抛出（**不能当空**：导入/清理若把异常当空，会漏删旧记录或留下悬空路径）。
    private func fetchTrash() throws -> [DeletedWardrobeItemEntity] {
        if let failure = trashFetchFailureForTesting { throw failure }
        return try context.fetch(FetchDescriptor<DeletedWardrobeItemEntity>())
    }

    /// 按 id 取一条回收站实体；查不到 → `AppFailure.notFound`，查询异常 → `AppFailure.storage`。
    private func trashEntity(id: String) throws -> DeletedWardrobeItemEntity {
        let all: [DeletedWardrobeItemEntity]
        do {
            all = try fetchTrash()
        } catch {
            throw AppFailure.storage
        }
        guard let entity = all.first(where: { $0.id == id }) else { throw AppFailure.notFound }
        return entity
    }

    /// 仍被引用的媒体路径：在用单品四路 + 灵感三路 + 回收站快照（排除即将删除的快照 id）。
    /// 任何一路查询异常 → `AppFailure.storage`（调用方不得把异常当空去删文件；这也是共享媒体彻删保护的一部分）。
    private func referencedMediaPathsOrThrow(excludingTrashIds: Set<String> = []) throws -> Set<String> {
        var paths = Set<String>()
        let items: [WardrobeItemEntity]
        let looks: [LookEntity]
        let trash: [DeletedWardrobeItemEntity]
        do {
            items = try fetchItemsOrThrow()
            looks = try fetchLooksOrThrow()
            trash = try fetchTrash()
        } catch {
            throw AppFailure.storage
        }
        for item in items {
            for path in mediaPaths(for: item) { paths.insert(path) }
        }
        for look in looks {
            for path in [look.coverImagePath, look.previewImagePath, look.thumbImagePath] where !path.isEmpty {
                paths.insert(path)
            }
        }
        for entity in trash where !excludingTrashIds.contains(entity.id) {
            for path in mediaPaths(for: entity) { paths.insert(path) }
        }
        return paths
    }

    private func trashItem(_ entity: DeletedWardrobeItemEntity) -> TrashedItem {
        TrashedItem(id: entity.id,
                    styleType: entity.styleType,
                    colorName: entity.colorName,
                    colorHex: entity.colorHex,
                    mappedPresetColor: entity.mappedPresetColor,
                    fit: entity.fit,
                    layers: entity.layers,
                    cutoutStatus: entity.cutoutStatus,
                    originalImagePath: entity.originalImagePath,
                    previewImagePath: entity.previewImagePath,
                    thumbImagePath: entity.thumbImagePath,
                    cutoutImagePath: entity.cutoutImagePath,
                    createdAt: entity.createdAt,
                    updatedAt: entity.updatedAt,
                    deletedAt: entity.deletedAt,
                    autoPurgeAt: entity.autoPurgeAt,
                    source: entity.source)
    }

    /// 回收站快照的媒体路径（与单品同一套：原图/预览/缩略/抠图）。
    private func mediaPaths(for entity: DeletedWardrobeItemEntity) -> [String] {
        [entity.originalImagePath,
         entity.previewImagePath,
         entity.thumbImagePath,
         entity.cutoutImagePath ?? ""]
            .filter { !$0.isEmpty }
    }

    private func normalizedTrashSource(_ source: String) -> String {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return TrashSource(rawValue: value)?.rawValue ?? TrashSource.app.rawValue
    }

    // MARK: - 设置读写细节

    private func settingValues() -> [String: String] {
        var result = [String: String]()
        for entity in fetchSettings() where LocalStore.allowedSettingKeys.contains(entity.key) {
            result[entity.key] = entity.value
        }
        return result
    }

    private func settingValues(_ settings: LocalSettings) -> [(String, String)] {
        [(LocalSettings.seasonKey, settings.season),
         (LocalSettings.tripSeasonKey, settings.tripSeason),
         (LocalSettings.visionEnabledKey, settings.visionEnabled ? "true" : "false"),
         (LocalSettings.visionModeKey, settings.visionMode),
         (LocalSettings.visionProviderKey, settings.visionProvider),
         (LocalSettings.visionModelKey, settings.visionModel),
         (LocalSettings.localServerAddressKey, settings.localServerAddress),
         (LocalSettings.aiReadEnabledKey, settings.aiReadEnabled ? "true" : "false"),
         (LocalSettings.aiWriteEnabledKey, settings.aiWriteEnabled ? "true" : "false")]
    }

    private func upsertSetting(_ key: String, _ value: String, into existing: [AppSettingEntity]) {
        if let entity = existing.first(where: { $0.key == key }) {
            entity.value = value
            entity.updatedAt = Date()
        } else {
            context.insert(AppSettingEntity(key: key, value: value, updatedAt: Date()))
        }
    }

    // MARK: - 字段规范化

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedFit(_ value: String) -> String {
        let candidate = trimmed(value)
        return candidate.isEmpty ? "常规" : candidate
    }

    private func normalizedCutoutStatus(_ value: String) -> String {
        let candidate = trimmed(value)
        switch candidate {
        case "done", "fallback", "pending": return candidate
        default: return "fallback"
        }
    }

    private func validatedLayer(_ value: String) throws -> String {
        let candidate = trimmed(value)
        guard EngineLayers.all.contains(candidate) else { throw AppFailure.invalid }
        return candidate
    }

    private func validatedSeason(_ value: String) throws -> String {
        let candidate = trimmed(value)
        guard seasons.contains(candidate) else { throw AppFailure.invalid }
        return candidate
    }

    private func colorValue(name: String, hex: String) throws -> ColorValue {
        let color = ColorEngine.single(name: trimmed(name), hex: hex.isEmpty ? nil : hex, keepUnsure: true)
        do {
            return try ColorEngine.color(name: color.name, hex: color.hex)
        } catch {
            throw AppFailure.invalid
        }
    }

    /// 三态写入值：manual 必须有非空单品 id，否则退化为 auto。
    private func overrideValues(_ value: SlotOverride) -> (mode: String, itemId: String?) {
        switch value {
        case .auto:
            return ("auto", nil)
        case .missing:
            return ("missing", nil)
        case let .manual(id):
            let candidate = trimmed(id)
            return candidate.isEmpty ? ("auto", nil) : ("manual", candidate)
        }
    }
}

// Intent 读取不能沿用界面查询失败时返回空数组的兜底。
extension LocalStore {
    func aiItems() throws -> [WardrobeItem] {
        let items = try fetchItemsOrThrow()
        return orderedByCreatedDesc(items, date: { $0.createdAt }).map { record(for: $0) }
    }

    func aiLooks() throws -> [LookRecord] {
        let looks = try context.fetch(FetchDescriptor<LookEntity>())
        return orderedByCreatedDesc(looks, date: { $0.createdAt }).map { record(for: $0) }
    }

    /// 多件裁切只提交一次，任一件保存失败时一起回滚。
    func insertCapturedItems(_ drafts: [ItemDraft]) throws -> [WardrobeItem] {
        let entities = try drafts.map { draft -> WardrobeItemEntity in
            let color = try colorValue(name: draft.colorName, hex: draft.colorHex)
            let now = Date()
            return WardrobeItemEntity(
                id: draft.id.isEmpty ? UUID().uuidString.lowercased() : draft.id,
                styleType: trimmed(draft.styleType),
                colorName: color.colorName,
                colorHex: color.colorHex,
                mappedPresetColor: color.mappedPresetColor,
                fit: normalizedFit(draft.fit),
                layers: EngineLayers.normalize(draft.layers),
                originalImagePath: draft.originalImagePath,
                previewImagePath: draft.previewImagePath,
                thumbImagePath: draft.thumbImagePath,
                cutoutImagePath: nil,
                cutoutStatus: normalizedCutoutStatus(draft.cutoutStatus),
                createdAt: now,
                updatedAt: now
            )
        }
        try transaction { for entity in entities { context.insert(entity) } }
        return entities.map { record(for: $0) }
    }
}
