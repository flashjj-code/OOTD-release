import XCTest
import Foundation
import SwiftData
@testable import OOTD

/// 回收站（最近删除）基础单测：软删/找回/彻底删/到期清理/备份交互/V1→V2 迁移。
@MainActor
private func makeTrashStore() throws -> (store: LocalStore, media: MediaStore, root: URL) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ootd-trash-tests-" + UUID().uuidString.lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let media = MediaStore(root: root)
    let store = try LocalStore.inMemory(media: media)
    return (store, media, root)
}

private func trashItemDraft(id: String,
                            colorName: String = "黑色",
                            colorHex: String = "#26262a",
                            layers: [String] = ["outer"],
                            styleType: String = "大衣",
                            fit: String = "宽松") -> ItemDraft {
    ItemDraft(id: id,
              styleType: styleType,
              fit: fit,
              layers: layers,
              colorName: colorName,
              colorHex: colorHex,
              originalImagePath: "Media/originals/\(id).jpg",
              previewImagePath: "Media/previews/\(id).jpg",
              thumbImagePath: "Media/thumbs/\(id).jpg")
}

final class TrashTests: XCTestCase {
    private static let day: TimeInterval = 86400

    @MainActor
    private func insertItemWithMedia(_ store: LocalStore, _ media: MediaStore, id: String) throws -> (original: String, preview: String, thumb: String, cutout: String) {
        let data = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let photo = PreparedPhoto(id: id,
                                  originalURL: try media.writeTempJPEG(data, prefix: "original"),
                                  previewURL: try media.writeTempJPEG(data, prefix: "preview"),
                                  thumbURL: try media.writeTempJPEG(data, prefix: "thumb"))
        let paths = try media.finalize(prepared: photo)
        var draft = trashItemDraft(id: id)
        draft.originalImagePath = paths.original
        draft.previewImagePath = paths.preview
        draft.thumbImagePath = paths.thumb
        try store.insertItem(draft)
        let cutout = try media.saveCutout(id: id, png: data)
        try store.setCutout(id: id, cutoutImagePath: cutout, status: "done")
        return (paths.original, paths.preview, paths.thumb, cutout)
    }

    // MARK: - 删除 → 回收站 → 找回

    @MainActor
    func testDeleteGoesToTrashKeepsFilesAndSnapshot() throws {
        let (store, media, _) = try makeTrashStore()
        let id = "item-a"
        let files = try insertItemWithMedia(store, media, id: id)
        let now = Date()
        try store.deleteItems(ids: [id], source: TrashSource.photo.rawValue, now: now)

        XCTAssertTrue(store.wardrobeItems().isEmpty)
        XCTAssertNil(store.item(id: id))
        let trash = try store.trashItems()
        XCTAssertEqual(trash.count, 1)
        let item = try XCTUnwrap(trash.first)
        XCTAssertEqual(item.id, id)
        XCTAssertEqual(item.styleType, "大衣")
        XCTAssertEqual(item.colorName, "黑色")
        XCTAssertEqual(item.fit, "宽松")
        XCTAssertEqual(item.layers, ["outer"])
        XCTAssertEqual(item.source, "photo")
        XCTAssertEqual(item.deletedAt.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(item.autoPurgeAt.timeIntervalSince(now), 30 * Self.day, accuracy: 0.001)
        XCTAssertEqual(item.daysLeft(now: now), 30)
        // 媒体文件仍在。
        XCTAssertTrue(media.exists(files.original))
        XCTAssertTrue(media.exists(files.preview))
        XCTAssertTrue(media.exists(files.thumb))
        XCTAssertTrue(media.exists(files.cutout))
    }

    @MainActor
    func testRestoreBringsItemBackWithoutManualSlotOverride() throws {
        let (store, media, _) = try makeTrashStore()
        let id = "item-a"
        _ = try insertItemWithMedia(store, media, id: id)
        _ = try store.insertLook(LookDraft(id: "look-1",
                                           season: "summer",
                                           coverImagePath: "",
                                           previewImagePath: "",
                                           thumbImagePath: "",
                                           slots: [SlotDraft(id: "slot-1", layer: "outer", styleType: "大衣",
                                                             fit: "宽松", colorName: "黑色", colorHex: "#26262a",
                                                             override: .manual(id))]))
        try store.deleteItems(ids: [id])
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-1")?.overrideItemId)

        let restored = try store.restoreTrashItem(id: id)
        XCTAssertEqual(restored.id, id)
        XCTAssertNotNil(store.item(id: id))
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertEqual(store.item(id: id)?.styleType, "大衣")
        XCTAssertEqual(store.item(id: id)?.layers, ["outer"])
        XCTAssertEqual(store.item(id: id)?.cutoutStatus, "done")
        // 找回只恢复单品本身：灵感里原来的手动指定不恢复。
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-1")?.overrideItemId)
    }

    @MainActor
    func testRestoreWhenItemAlreadyExistsThrowsExists() throws {
        let (store, media, _) = try makeTrashStore()
        let id = "item-a"
        _ = try insertItemWithMedia(store, media, id: id)
        try store.deleteItems(ids: [id])
        try store.insertItem(trashItemDraft(id: id))
        XCTAssertThrowsError(try store.restoreTrashItem(id: id)) { error in
            XCTAssertEqual(error as? AppFailure, .exists)
        }
        XCTAssertNotNil(store.item(id: id))
        XCTAssertEqual(try store.trashItems().count, 1)
    }

    @MainActor
    func testRestoreUnknownIdThrowsNotFound() throws {
        let (store, _, _) = try makeTrashStore()
        XCTAssertThrowsError(try store.restoreTrashItem(id: "missing")) { error in
            XCTAssertEqual(error as? AppFailure, .notFound)
        }
    }

    // MARK: - 彻底删除 / 到期清理

    @MainActor
    func testPurgeTrashItemRemovesFiles() throws {
        let (store, media, _) = try makeTrashStore()
        let files = try insertItemWithMedia(store, media, id: "item-a")
        try store.deleteItems(ids: ["item-a"])
        try store.purgeTrashItem(id: "item-a")
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertFalse(media.exists(files.original))
        XCTAssertFalse(media.exists(files.preview))
        XCTAssertFalse(media.exists(files.thumb))
        XCTAssertFalse(media.exists(files.cutout))
    }

    @MainActor
    func testPurgeExpiredTrashOnlyRemovesExpired() throws {
        let (store, media, _) = try makeTrashStore()
        let oldPrefixed = try insertItemWithMedia(store, media, id: "old")
        let freshFiles = try insertItemWithMedia(store, media, id: "fresh")
        let now = Date()
        // old：31 天前删的（已过期）；fresh：1 天前删的（还在保留期）。
        try store.deleteItems(ids: ["old"], now: now.addingTimeInterval(-31 * Self.day))
        try store.deleteItems(ids: ["fresh"], now: now.addingTimeInterval(-1 * Self.day))
        let purged = try store.purgeExpiredTrash(now: now)
        XCTAssertEqual(purged, 1)
        let remaining = try store.trashItems()
        XCTAssertEqual(remaining.map(\.id), ["fresh"])
        XCTAssertFalse(media.exists(oldPrefixed.original))
        XCTAssertTrue(media.exists(freshFiles.original))
        // 幂等：再清一次无事发生。
        XCTAssertEqual(try store.purgeExpiredTrash(now: now), 0)
    }

    @MainActor
    func testRestoreExpiredItemPurgesThenThrowsNotFound() throws {
        let (store, media, _) = try makeTrashStore()
        let files = try insertItemWithMedia(store, media, id: "old")
        let now = Date()
        try store.deleteItems(ids: ["old"], now: now.addingTimeInterval(-31 * Self.day))
        XCTAssertThrowsError(try store.restoreTrashItem(id: "old", now: now)) { error in
            XCTAssertEqual(error as? AppFailure, .notFound)
        }
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertFalse(media.exists(files.original))
    }

    // MARK: - 备份交互

    @MainActor
    func testBackupExcludesTrash() throws {
        let (store, media, _) = try makeTrashStore()
        _ = try insertItemWithMedia(store, media, id: "keep")
        let trashFiles = try insertItemWithMedia(store, media, id: "gone")
        try store.deleteItems(ids: ["gone"], source: TrashSource.ai.rawValue)
        let snapshot = store.exportSnapshot()
        XCTAssertEqual(snapshot.data.wardrobeItems.map(\.id), ["keep"])
        XCTAssertFalse(snapshot.mediaPaths.contains(trashFiles.original))
        XCTAssertFalse(snapshot.mediaPaths.contains(trashFiles.cutout))
    }

    /// 盲审 M1 回归：备份里含 X，X 之后被删进回收站，再导入这份备份 →
    /// X 随备份回到衣橱，它的四个文件必须都还在（旧实现会在 replaceAll 里误删刚导入的图片）。
    @MainActor
    func testImportBackupRestoresItemThatWasInTrashWithoutDeletingItsMedia() throws {
        let (store, media, _) = try makeTrashStore()
        let keepFiles = try insertItemWithMedia(store, media, id: "keep")
        let goneFiles = try insertItemWithMedia(store, media, id: "gone")
        // 1. 删除前做备份（备份里含 keep + gone）。
        let backup = store.exportSnapshot()
        XCTAssertEqual(Set(backup.data.wardrobeItems.map(\.id)), ["keep", "gone"])
        // 2. gone 被删进回收站。
        try store.deleteItems(ids: ["gone"], source: TrashSource.app.rawValue)
        XCTAssertEqual(try store.trashItems().map(\.id), ["gone"])
        // 3. 导入那份备份：gone 回到衣橱、回收站清空；gone 的四个文件都必须还在（模拟 BackupService 已把新 Media 换入 live）。
        try store.replaceAll(with: backup.data)
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertNotNil(store.item(id: "keep"))
        XCTAssertNotNil(store.item(id: "gone"))
        XCTAssertTrue(media.exists(goneFiles.original))
        XCTAssertTrue(media.exists(goneFiles.preview))
        XCTAssertTrue(media.exists(goneFiles.thumb))
        XCTAssertTrue(media.exists(goneFiles.cutout))
        XCTAssertTrue(media.exists(keepFiles.original))
    }

    // MARK: - 迁移

    /// 重建一个与已删单品同 id、复用同一批图片路径的新单品（模拟「删了又重建，图片路径按 id 复用」）。
    @MainActor
    private func recreateItem(_ store: LocalStore, id: String, files: (original: String, preview: String, thumb: String, cutout: String), styleType: String = "大衣") throws {
        var draft = trashItemDraft(id: id, styleType: styleType)
        draft.originalImagePath = files.original
        draft.previewImagePath = files.preview
        draft.thumbImagePath = files.thumb
        try store.insertItem(draft)
        try store.setCutout(id: id, cutoutImagePath: files.cutout, status: "done")
    }

    @MainActor
    private func copyZipOutsideMedia(_ zipURL: URL) throws -> URL {
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-backup-copy-" + UUID().uuidString.lowercased() + ".zip")
        try FileManager.default.copyItem(at: zipURL, to: copy)
        return copy
    }

    // MARK: - 第 2 轮复审回归

    /// 再软删冲突：同一 id 已在回收站时再次软删 → 拒绝并保留旧快照；整批全有或全无。
    @MainActor
    func testDeleteRejectsWhenIdAlreadyInTrashAndKeepsOldSnapshot() throws {
        let (store, media, _) = try makeTrashStore()
        let oldFiles = try insertItemWithMedia(store, media, id: "x")
        let oldNow = Date(timeIntervalSince1970: 1_700_000_000)
        try store.deleteItems(ids: ["x"], source: TrashSource.photo.rawValue, now: oldNow)
        let before = try XCTUnwrap(try store.trashItems().first)
        XCTAssertEqual(before.styleType, "大衣")
        XCTAssertEqual(before.source, "photo")

        // 同 id 重建（新内容/新来源），再删一次：必须冲突拒绝。
        _ = try recreateItem(store, id: "x", files: oldFiles, styleType: "风衣")
        try store.insertItem(trashItemDraft(id: "y"))
        XCTAssertThrowsError(try store.deleteItems(ids: ["x", "y"], source: TrashSource.ai.rawValue)) { error in
            XCTAssertEqual(error as? AppFailure, .conflict)
        }
        // 旧快照原样保留（不被覆盖、删除时间/来源不变）；x/y 都还在衣橱（整批回滚）。
        let after = try XCTUnwrap(try store.trashItems().first)
        XCTAssertEqual(try store.trashItems().count, 1)
        XCTAssertEqual(after.styleType, "大衣")
        XCTAssertEqual(after.source, "photo")
        XCTAssertEqual(after.deletedAt.timeIntervalSince1970, oldNow.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(store.item(id: "x")?.styleType, "风衣")
        XCTAssertNotNil(store.item(id: "y"))
    }

    /// 彻底删除回收站项时，同 id 重建的新单品正复用同一批图片路径 → 文件必须保留。
    @MainActor
    func testPurgeTrashKeepsFilesStillUsedByRecreatedItemWithSameId() throws {
        let (store, media, _) = try makeTrashStore()
        let files = try insertItemWithMedia(store, media, id: "x")
        try store.deleteItems(ids: ["x"])
        try recreateItem(store, id: "x", files: files)
        try store.purgeTrashItem(id: "x")
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertNotNil(store.item(id: "x"))
        XCTAssertTrue(media.exists(files.original))
        XCTAssertTrue(media.exists(files.preview))
        XCTAssertTrue(media.exists(files.thumb))
        XCTAssertTrue(media.exists(files.cutout))
    }

    /// 到期清理：过期的回收站快照与在用单品复用同一路径 → 清掉快照但文件保留。
    @MainActor
    func testPurgeExpiredTrashKeepsFilesReferencedByActiveItem() throws {
        let (store, media, _) = try makeTrashStore()
        let files = try insertItemWithMedia(store, media, id: "x")
        let now = Date()
        try store.deleteItems(ids: ["x"], now: now.addingTimeInterval(-31 * Self.day))
        try recreateItem(store, id: "x", files: files)
        XCTAssertEqual(try store.purgeExpiredTrash(now: now), 1)
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertNotNil(store.item(id: "x"))
        XCTAssertTrue(media.exists(files.original))
        XCTAssertTrue(media.exists(files.cutout))
    }

    /// 过期未清理项寻找回：先清快照再 notFound；被在用单品引用的文件不删。
    @MainActor
    func testRestoreExpiredKeepsFilesReferencedByActiveItem() throws {
        let (store, media, _) = try makeTrashStore()
        let files = try insertItemWithMedia(store, media, id: "x")
        let now = Date()
        try store.deleteItems(ids: ["x"], now: now.addingTimeInterval(-31 * Self.day))
        try recreateItem(store, id: "x", files: files)
        XCTAssertThrowsError(try store.restoreTrashItem(id: "x", now: now)) { error in
            XCTAssertEqual(error as? AppFailure, .notFound)
        }
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertNotNil(store.item(id: "x"))
        XCTAssertTrue(media.exists(files.original))
    }

    /// 两条回收站快照共用同一路径（同 id 不可共存，不同 id 手工共用）：删一条时文件保留，最后一条删掉才删文件。
    @MainActor
    func testTwoTrashSnapshotsSharingPathKeepFileUntilLastRemoved() throws {
        let (store, media, _) = try makeTrashStore()
        let files = try insertItemWithMedia(store, media, id: "a")
        var shared = trashItemDraft(id: "b")
        shared.originalImagePath = files.original
        shared.previewImagePath = files.preview
        shared.thumbImagePath = files.thumb
        try store.insertItem(shared)
        try store.setCutout(id: "b", cutoutImagePath: files.cutout, status: "done")
        try store.deleteItems(ids: ["a"])
        try store.deleteItems(ids: ["b"])
        try store.purgeTrashItem(id: "a")
        XCTAssertEqual(try store.trashItems().map(\.id), ["b"])
        // b 仍引用同一路径 → 文件保留。
        XCTAssertTrue(media.exists(files.original))
        try store.purgeTrashItem(id: "b")
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertFalse(media.exists(files.original))
        XCTAssertFalse(media.exists(files.cutout))
    }

    /// 回收站查询异常不可当空：所有走回收站查询的入口都抛错，不静默返回空/成功。
    @MainActor
    func testTrashQueryFailureIsNotTreatedAsEmpty() throws {
        let (store, media, _) = try makeTrashStore()
        _ = try insertItemWithMedia(store, media, id: "x")
        try store.deleteItems(ids: ["x"])
        let snapshot = store.exportSnapshot()
        try store.insertItem(trashItemDraft(id: "y"))

        store.trashFetchFailureForTesting = AppFailure.storage
        XCTAssertThrowsError(try store.trashItems())
        XCTAssertThrowsError(try store.trashCount())
        XCTAssertThrowsError(try store.purgeExpiredTrash())
        XCTAssertThrowsError(try store.purgeTrashItem(id: "x"))
        XCTAssertThrowsError(try store.restoreTrashItem(id: "x"))
        XCTAssertThrowsError(try store.deleteItems(ids: ["y"])) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        XCTAssertThrowsError(try store.replaceAll(with: snapshot.data))
        store.trashFetchFailureForTesting = nil

        // 全部拒绝生效：数据与回收站原样。
        XCTAssertNotNil(store.item(id: "y"))
        XCTAssertEqual(try store.trashItems().map(\.id), ["x"])
        XCTAssertTrue(media.exists("Media/originals/x.jpg"))
    }

    /// 真实 BackupService 导入：备份含 X → X 删进回收站 → 导入备份：X 回到衣橱、四图内容一致、回收站清空、
    /// 旧站独有（不在备份里）的文件被清掉。
    @MainActor
    func testBackupServiceImportRestoresMediaInTrashAndDropsOldOnlyFiles() throws {
        let (store, media, _) = try makeTrashStore()
        let keepFiles = try insertItemWithMedia(store, media, id: "keep")
        let goneFiles = try insertItemWithMedia(store, media, id: "gone")
        let gonePaths = [("original", goneFiles.original), ("preview", goneFiles.preview),
                         ("thumb", goneFiles.thumb), ("cutout", goneFiles.cutout)]
        var goneBytes = [String: Data]()
        for (name, path) in gonePaths {
            goneBytes[name] = try Data(contentsOf: media.url(for: path))
        }
        let zipURL = try BackupService(store: store, media: media).export()
        let zipCopy = try copyZipOutsideMedia(zipURL)

        // 备份之后：gone 被删进回收站；再新增一件「旧站独有」的 extra 并删进回收站（不在备份里）。
        try store.deleteItems(ids: ["gone"])
        let extraFiles = try insertItemWithMedia(store, media, id: "extra")
        try store.deleteItems(ids: ["extra"])
        XCTAssertEqual(Set(try store.trashItems().map(\.id)), ["gone", "extra"])

        try BackupService(store: store, media: media).`import`(from: zipCopy)

        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertNotNil(store.item(id: "keep"))
        XCTAssertNotNil(store.item(id: "gone"))
        XCTAssertNil(store.item(id: "extra"))
        // X 的四个文件都在且内容与备份前一致。
        for (name, path) in gonePaths {
            XCTAssertTrue(media.exists(path), "\(name) 文件应在导入后保留")
            XCTAssertEqual(try Data(contentsOf: media.url(for: path)), goneBytes[name])
        }
        XCTAssertTrue(media.exists(keepFiles.original))
        // 备份里没有的旧站独有文件随旧 Media 一起丢弃。
        XCTAssertFalse(media.exists(extraFiles.original))
        XCTAssertFalse(media.exists(extraFiles.cutout))
    }

    /// 真实 BackupService 导入 + 注入回收站查询失败：导入失败并回滚数据库与媒体（原样可继续用）。
    @MainActor
    func testBackupServiceImportRollsBackWhenTrashQueryFails() throws {
        let (store, media, _) = try makeTrashStore()
        let keepFiles = try insertItemWithMedia(store, media, id: "keep")
        let zipURL = try BackupService(store: store, media: media).export()
        let zipCopy = try copyZipOutsideMedia(zipURL)

        // 导入前现场：keep + extra 在衣橱，d 在回收站（都比备份新/不同）。
        let extraFiles = try insertItemWithMedia(store, media, id: "extra")
        let dFiles = try insertItemWithMedia(store, media, id: "d")
        try store.deleteItems(ids: ["d"])

        store.trashFetchFailureForTesting = AppFailure.storage
        XCTAssertThrowsError(try BackupService(store: store, media: media).`import`(from: zipCopy))
        store.trashFetchFailureForTesting = nil

        // 数据库与媒体都回到导入前：keep+extra 在、d 仍在回收站、文件都在。
        XCTAssertEqual(Set(store.wardrobeItems().map(\.id)), ["keep", "extra"])
        XCTAssertEqual(try store.trashItems().map(\.id), ["d"])
        XCTAssertTrue(media.exists(keepFiles.original))
        XCTAssertTrue(media.exists(extraFiles.original))
        XCTAssertTrue(media.exists(dFiles.original))
        XCTAssertTrue(media.exists(dFiles.cutout))
    }

    // MARK: - 迁移

    /// V1 真库迁移到 V2：单品（含图片路径/抠图状态）、灵感槽位手动指定、设置都保留；迁移后再打开一次仍一致。
    @MainActor
    func testMigrationFromV1KeepsDataAndAddsTrashEntity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-v1-migration-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let media = MediaStore(root: root)
        try media.prepare()

        // 1. 用 V1 结构建库并写：单品（四路图片路径 + 抠图 done）、带手动槽位的灵感、设置（季节）。
        do {
            let config = ModelConfiguration(url: media.storeURL)
            let container = try ModelContainer(for: Schema(versionedSchema: OOTDSchemaV1.self),
                                               configurations: [config])
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let item = WardrobeItemEntity(id: "v1-item",
                                          styleType: "大衣",
                                          colorName: "黑色",
                                          colorHex: "#26262a",
                                          mappedPresetColor: "黑色",
                                          fit: "宽松",
                                          layers: ["outer"],
                                          originalImagePath: "Media/originals/v1-item.jpg",
                                          previewImagePath: "Media/previews/v1-item.jpg",
                                          thumbImagePath: "Media/thumbs/v1-item.jpg",
                                          cutoutImagePath: "Media/cutouts/v1-item.png",
                                          cutoutStatus: "done")
            context.insert(item)
            let look = LookEntity(id: "v1-look", season: "winter")
            let slot = LookSlotEntity(id: "v1-slot", layer: "outer", styleType: "大衣",
                                      colorName: "黑色", colorHex: "#26262a",
                                      mappedPresetColor: "黑色", fit: "宽松",
                                      sortOrder: 0, look: look,
                                      overrideModeRaw: "manual", overrideItemId: "v1-item")
            context.insert(look)
            context.insert(slot)
            context.insert(AppSettingEntity(key: LocalSettings.seasonKey, value: "winter"))
            context.insert(AppSettingEntity(key: LocalSettings.tripSeasonKey, value: "summer"))
            try context.save()
        }

        // 2. 用 V2 结构 + 轻量迁移打开：老数据不丢、回收站为空。
        do {
            let store = try LocalStore.persistent(media: media)
            XCTAssertEqual(store.wardrobeItems().map(\.id), ["v1-item"])
            let item = try XCTUnwrap(store.item(id: "v1-item"))
            XCTAssertEqual(item.styleType, "大衣")
            XCTAssertEqual(item.originalImagePath, "Media/originals/v1-item.jpg")
            XCTAssertEqual(item.previewImagePath, "Media/previews/v1-item.jpg")
            XCTAssertEqual(item.thumbImagePath, "Media/thumbs/v1-item.jpg")
            XCTAssertEqual(item.cutoutImagePath, "Media/cutouts/v1-item.png")
            XCTAssertEqual(item.cutoutStatus, "done")
            let looks = store.allLooks()
            XCTAssertEqual(looks.map(\.id), ["v1-look"])
            XCTAssertEqual(looks.first?.slots.first?.overrideModeRaw, "manual")
            XCTAssertEqual(looks.first?.slots.first?.overrideItemId, "v1-item")
            let settings = store.settings()
            XCTAssertEqual(settings.season, "winter")
            XCTAssertEqual(settings.tripSeason, "summer")
            XCTAssertTrue(try store.trashItems().isEmpty)
        }

        // 3. 同一库再打开一次（不重复迁移）：单品/槽位/设置/图片路径仍一致。
        //    注意顺序：删除会把手动槽位重置成 auto 且找回不恢复（B3），所以先核对槽位，
        //    再在这个重开的库上走「迁移后回收站可用」。
        let reopened = try LocalStore.persistent(media: media)
        XCTAssertEqual(reopened.wardrobeItems().map(\.id), ["v1-item"])
        XCTAssertEqual(reopened.item(id: "v1-item")?.cutoutImagePath, "Media/cutouts/v1-item.png")
        XCTAssertEqual(reopened.allLooks().first?.slots.first?.overrideModeRaw, "manual")
        XCTAssertEqual(reopened.allLooks().first?.slots.first?.overrideItemId, "v1-item")
        XCTAssertEqual(reopened.settings().season, "winter")
        XCTAssertEqual(reopened.settings().tripSeason, "summer")
        XCTAssertTrue(try reopened.trashItems().isEmpty)

        // 4. 迁移后回收站可用：删除进回收站 → 找回；找回只恢复单品本身，手动槽位保持 auto。
        try reopened.deleteItems(ids: ["v1-item"], source: TrashSource.ai.rawValue)
        XCTAssertEqual(try reopened.trashItems().map(\.id), ["v1-item"])
        XCTAssertThrowsError(try reopened.restoreTrashItem(id: "nonexistent"))
        _ = try reopened.restoreTrashItem(id: "v1-item")
        XCTAssertEqual(reopened.wardrobeItems().map(\.id), ["v1-item"])
        XCTAssertEqual(reopened.allLooks().first?.slots.first?.overrideModeRaw, "auto")
        XCTAssertNil(reopened.allLooks().first?.slots.first?.overrideItemId)
    }

    /// 盲审建议 4：迁移后的库用 V2 结构再打开一次（不应重复跑迁移、不报错、数据仍在）。
    @MainActor
    func testReopeningV2StoreAfterMigrationKeepsData() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-v2-reopen-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let media = MediaStore(root: root)
        try media.prepare()

        // 已在 V2 结构上写数据（新库不需要迁移）。
        do {
            let store = try LocalStore.persistent(media: media)
            try store.insertItem(trashItemDraft(id: "item-a"))
            try store.deleteItems(ids: ["item-a"])
        }
        // 再次打开同一个库：迁移计划不应重复执行，数据与回收站都在。
        let reopened = try LocalStore.persistent(media: media)
        XCTAssertTrue(reopened.wardrobeItems().isEmpty)
        XCTAssertEqual(try reopened.trashItems().map(\.id), ["item-a"])
        _ = try reopened.restoreTrashItem(id: "item-a")
        XCTAssertEqual(reopened.wardrobeItems().map(\.id), ["item-a"])
    }
}


