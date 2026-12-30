import XCTest
import Foundation
import SwiftData
@testable import OOTD

@MainActor
private func makeStore() throws -> (store: LocalStore, media: MediaStore, root: URL) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ootd-local-tests-" + UUID().uuidString.lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let media = MediaStore(root: root)
    let store = try LocalStore.inMemory(media: media)
    return (store, media, root)
}

private func itemDraft(id: String,
                       colorName: String = "米白色",
                       colorHex: String = "",
                       layers: [String] = ["inner"],
                       styleType: String = "T恤",
                       fit: String = "常规") -> ItemDraft {
    ItemDraft(id: id,
              styleType: styleType,
              fit: fit,
              layers: layers,
              colorName: colorName,
              colorHex: colorHex,
              originalImagePath: "Media/originals/" + id + ".jpg",
              previewImagePath: "Media/previews/" + id + ".jpg",
              thumbImagePath: "Media/thumbs/" + id + ".jpg")
}

private func slotDraft(id: String,
                       layer: String = "inner",
                       styleType: String = "T恤",
                       colorName: String = "米白色",
                       colorHex: String = "",
                       mode: SlotOverride = .auto) -> SlotDraft {
    SlotDraft(id: id,
              layer: layer,
              styleType: styleType,
              fit: "常规",
              colorName: colorName,
              colorHex: colorHex,
              override: mode)
}

private func lookDraft(id: String,
                       season: String = "summer",
                       slots: [SlotDraft]) -> LookDraft {
    LookDraft(id: id,
              season: season,
              coverImagePath: "Media/originals/" + id + ".jpg",
              previewImagePath: "Media/previews/" + id + ".jpg",
              thumbImagePath: "Media/thumbs/" + id + ".jpg",
              slots: slots)
}

final class LocalStoreTests: XCTestCase {
    // MARK: - 落库与颜色

    @MainActor
    func testInsertItemComputesMappedPresetColor() throws {
        let (store, _, _) = try makeStore()
        let draft = itemDraft(id: "item-a",
                              colorName: " 米白 ",
                              colorHex: "#ebe3d3",
                              layers: ["inner", "outer", "inner"],
                              styleType: " T恤 ",
                              fit: "")
        let item = try store.insertItem(draft)
        XCTAssertEqual(item.id, "item-a")
        XCTAssertEqual(item.styleType, "T恤")
        XCTAssertEqual(item.fit, "常规")
        XCTAssertEqual(item.layers, ["outer", "inner"])
        XCTAssertEqual(item.colorName, "米白")
        XCTAssertEqual(item.colorHex, "#ebe3d3")
        XCTAssertEqual(item.mappedPresetColor, "米白色")
        XCTAssertEqual(item.cutoutStatus, "pending")
        XCTAssertEqual(store.wardrobeItems().count, 1)
        XCTAssertEqual(store.item(id: "item-a")?.mappedPresetColor, "米白色")
    }

    @MainActor
    func testMultiColorNamesAreStoredAsOneColor() throws {
        let (store, _, _) = try makeStore()
        let item = try store.insertItem(itemDraft(id: "item-a", colorName: "黑白条纹", colorHex: "#fbfaf7"))
        XCTAssertEqual(item.colorName, "黑色")
        XCTAssertEqual(item.colorHex, "#26262a")
        XCTAssertEqual(item.mappedPresetColor, "黑色")
        try store.updateItem(id: "item-a", patch: ItemPatch(colorName: "白、黑"))
        XCTAssertEqual(store.item(id: "item-a")?.colorName, "白色")
        try store.insertLook(lookDraft(id: "look-1", slots: [slotDraft(id: "slot-1", colorName: "黑白双色", colorHex: "#26262a")]))
        XCTAssertEqual(store.slot(id: "slot-1")?.colorName, "黑色")
    }

    @MainActor
    func testOldMultiColorRecordsBecomeOneColor() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        try store.insertItem(itemDraft(id: "item-b", colorName: "雾霾蓝", colorHex: "#7f95a8"))
        try store.insertLook(lookDraft(id: "look-1", slots: [slotDraft(id: "slot-1")]))
        let rows = try store.context.fetch(FetchDescriptor<WardrobeItemEntity>())
        let row = try XCTUnwrap(rows.first { $0.id == "item-a" })
        (row.colorName, row.colorHex, row.mappedPresetColor) = ("红黑白三色", "#fbfaf7", nil)
        let slot = try XCTUnwrap(try store.context.fetch(FetchDescriptor<LookSlotEntity>()).first)
        (slot.colorName, slot.colorHex, slot.mappedPresetColor) = ("黑白", "#26262a", nil)
        // 本身是一种颜色或拿不准的，名称和色值都不能动。
        let kept = [("item-c", "青花蓝", "#2a4b8d"), ("item-d", "蓝白色", "#eef4fb"), ("item-e", "白金色", "#e5dcc5"),
                    ("item-f", "蓝白", "#fbfaf7"), ("item-g", "黑咖啡色", "#3b2a20")]
        for (id, _, _) in kept { try store.insertItem(itemDraft(id: id)) }
        for row in try store.context.fetch(FetchDescriptor<WardrobeItemEntity>()) {
            guard let value = kept.first(where: { $0.0 == row.id }) else { continue }
            (row.colorName, row.colorHex, row.mappedPresetColor) = (value.1, value.2, nil)
        }
        try store.context.save()
        let old = store.exportSnapshot().data

        func check(_ store: LocalStore) {
            for (id, name, hex) in kept {
                XCTAssertEqual(store.item(id: id)?.colorName, name)
                XCTAssertEqual(store.item(id: id)?.colorHex, hex)
            }
            // 名称收敛时也不覆盖原色值。
            XCTAssertEqual(store.item(id: "item-a")?.colorHex, "#fbfaf7")
            XCTAssertEqual(store.item(id: "item-a")?.colorName, "酒红色")
            XCTAssertEqual(store.item(id: "item-a")?.mappedPresetColor, "酒红色")
            XCTAssertEqual(store.item(id: "item-b")?.colorName, "雾霾蓝")
            XCTAssertEqual(store.item(id: "item-b")?.colorHex, "#7f95a8")
            XCTAssertEqual(store.slot(id: "slot-1")?.colorName, "黑色")
            let options = TripTendencyScoring.themeColorOptions(items: store.wardrobeItems().map(\.engine))
            XCTAssertFalse(options.contains { $0.group.contains("三色") })
        }
        try store.simplifyColors()
        check(store)

        // 旧备份导入后同样收敛。
        let (other, _, _) = try makeStore()
        try other.replaceAll(with: old)
        check(other)
    }

    @MainActor
    func testInsertItemRejectsInvalidColor() throws {
        let (store, _, _) = try makeStore()
        let draft = itemDraft(id: "item-bad", colorName: "海蓝", colorHex: "#1144")
        XCTAssertThrowsError(try store.insertItem(draft)) { error in
            XCTAssertEqual(error as? AppFailure, .invalid)
        }
        XCTAssertTrue(store.wardrobeItems().isEmpty)
    }

    @MainActor
    func testUpdateItemRecomputesColorAndLayers() throws {
        let (store, _, _) = try makeStore()
        let inserted = try store.insertItem(itemDraft(id: "item-a",
                                                      colorName: "米白",
                                                      colorHex: "#ebe3d3",
                                                      layers: ["inner", "outer", "inner"]))
        XCTAssertEqual(inserted.mappedPresetColor, "米白色")
        XCTAssertEqual(inserted.layers, ["outer", "inner"])
        try store.updateItem(id: "item-a",
                             patch: ItemPatch(fit: "宽松",
                                              layers: ["bottom", "inner", "bottom"],
                                              colorName: "黑色"))
        let updated = try XCTUnwrap(store.item(id: "item-a"))
        XCTAssertEqual(updated.colorName, "黑色")
        XCTAssertEqual(updated.colorHex, "#26262a")
        XCTAssertEqual(updated.mappedPresetColor, "黑色")
        XCTAssertEqual(updated.layers, ["inner", "bottom"])
        XCTAssertEqual(updated.fit, "宽松")
    }

    @MainActor
    func testInsertAndUpdateRejectUnknownItem() throws {
        let (store, _, _) = try makeStore()
        XCTAssertThrowsError(try store.updateItem(id: "missing", patch: ItemPatch(fit: "宽松")))
        XCTAssertThrowsError(try store.setCutout(id: "missing", cutoutImagePath: nil, status: "fallback"))
    }

    // MARK: - 三态覆盖

    @MainActor
    func testOverrideThreeStatesAreIndependent() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a", colorName: "米白色"))
        try store.insertItem(itemDraft(id: "item-b", colorName: "黑色", colorHex: "#26262a"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1"),
            slotDraft(id: "slot-2"),
        ]))
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-1")?.overrideItemId)

        try store.setOverride(slotId: "slot-1", itemId: "item-a")
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "manual")
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideItemId, "item-a")
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "auto")

        try store.setMissing(slotId: "slot-2")
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "missing")
        XCTAssertNil(store.slot(id: "slot-2")?.overrideItemId)
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "manual")

        try store.setOverride(slotId: "slot-2", itemId: "item-b")
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "manual")
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideItemId, "item-b")

        try store.clearOverride(slotId: "slot-1")
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-1")?.overrideItemId)
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "manual")

        try store.setMissing(slotId: "slot-2")
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "missing")
        XCTAssertNil(store.slot(id: "slot-2")?.overrideItemId)
    }

    @MainActor
    func testSetOverrideRejectsIncompatibleOrDuplicateItem() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-inner", layers: ["inner"]))
        try store.insertItem(itemDraft(id: "item-bottom", layers: ["bottom"], styleType: "休闲裤"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [slotDraft(id: "slot-1", layer: "inner")]))
        _ = try store.insertLook(lookDraft(id: "look-2", slots: [
            slotDraft(id: "slot-2", layer: "inner"),
            slotDraft(id: "slot-3", layer: "inner"),
        ]))
        XCTAssertThrowsError(try store.setOverride(slotId: "slot-1", itemId: "item-bottom"))
        try store.setOverride(slotId: "slot-2", itemId: "item-inner")
        XCTAssertThrowsError(try store.setOverride(slotId: "slot-3", itemId: "item-inner"))
    }

    @MainActor
    func testDeleteItemsResetsOnlyMatchingManualSlots() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        try store.insertItem(itemDraft(id: "item-b"))
        try store.insertItem(itemDraft(id: "item-c"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", mode: .manual("item-a")),
            slotDraft(id: "slot-2", mode: .missing),
            slotDraft(id: "slot-3", mode: .manual("item-b")),
            slotDraft(id: "slot-4", mode: .manual("item-c")),
        ]))
        _ = try store.insertLook(lookDraft(id: "look-2", slots: [
            slotDraft(id: "slot-5", mode: .manual("item-a")),
        ]))

        try store.deleteItems(ids: ["item-a"])

        XCTAssertNil(store.item(id: "item-a"))
        XCTAssertNotNil(store.item(id: "item-b"))
        XCTAssertNotNil(store.item(id: "item-c"))
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-1")?.overrideItemId)
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "missing")
        XCTAssertNil(store.slot(id: "slot-2")?.overrideItemId)
        XCTAssertEqual(store.slot(id: "slot-3")?.overrideModeRaw, "manual")
        XCTAssertEqual(store.slot(id: "slot-3")?.overrideItemId, "item-b")
        XCTAssertEqual(store.slot(id: "slot-4")?.overrideModeRaw, "manual")
        XCTAssertEqual(store.slot(id: "slot-4")?.overrideItemId, "item-c")
        XCTAssertEqual(store.slot(id: "slot-5")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-5")?.overrideItemId)
    }

    // MARK: - 媒体文件

    @MainActor
    func testDeleteItemMovesToTrashAndPurgeRemovesMediaFiles() throws {
        let (store, media, _) = try makeStore()
        let id = UUID().uuidString.lowercased()
        let data = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let photo = PreparedPhoto(id: id,
                                  originalURL: try media.writeTempJPEG(data, prefix: "original"),
                                  previewURL: try media.writeTempJPEG(data, prefix: "preview"),
                                  thumbURL: try media.writeTempJPEG(data, prefix: "thumb"))
        let paths = try media.finalize(prepared: photo)
        XCTAssertEqual(paths.original, MediaStore.originalRelativePath(id: id))
        XCTAssertEqual(paths.preview, MediaStore.previewRelativePath(id: id))
        XCTAssertEqual(paths.thumb, MediaStore.thumbRelativePath(id: id))
        XCTAssertTrue(media.exists(paths.original))
        XCTAssertEqual(media.relativePath(for: media.url(for: paths.thumb)), paths.thumb)

        var draft = itemDraft(id: id)
        draft.originalImagePath = paths.original
        draft.previewImagePath = paths.preview
        draft.thumbImagePath = paths.thumb
        try store.insertItem(draft)

        let cutout = try media.saveCutout(id: id, png: data)
        try store.setCutout(id: id, cutoutImagePath: cutout, status: "done")
        XCTAssertEqual(store.item(id: id)?.cutoutStatus, "done")
        XCTAssertTrue(media.exists(cutout))

        // 删除 = 进回收站：衣橱看不到，但媒体文件仍在。
        try store.deleteItems(ids: [id])
        XCTAssertTrue(store.wardrobeItems().isEmpty)
        XCTAssertEqual(try store.trashItems().count, 1)
        XCTAssertTrue(media.exists(paths.original))
        XCTAssertTrue(media.exists(paths.preview))
        XCTAssertTrue(media.exists(paths.thumb))
        XCTAssertTrue(media.exists(cutout))

        // 彻底删除才删媒体文件。
        try store.purgeTrashItem(id: id)
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertFalse(media.exists(paths.original))
        XCTAssertFalse(media.exists(paths.preview))
        XCTAssertFalse(media.exists(paths.thumb))
        XCTAssertFalse(media.exists(cutout))
    }

    @MainActor
    func testCleanTemporaryRemovesStaleFiles() throws {
        let (_, media, _) = try makeStore()
        let stale = try media.writeTempJPEG(Data([0x01]), prefix: "stale")
        let fresh = try media.writeTempJPEG(Data([0x02]), prefix: "fresh")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -25 * 60 * 60)],
                                              ofItemAtPath: stale.path)
        media.cleanTemporary(now: Date())
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    @MainActor
    func testPendingCutoutItems() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        try store.insertItem(itemDraft(id: "item-b"))
        try store.setCutout(id: "item-a", cutoutImagePath: nil, status: "fallback")
        let pending = store.pendingCutoutItems()
        XCTAssertEqual(pending.map(\.id), ["item-b"])
    }

    // MARK: - 灵感与槽位

    @MainActor
    func testLooksAndItemsUseCreatedAtDescending() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        try store.insertItem(itemDraft(id: "item-b"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [slotDraft(id: "slot-1")]))
        _ = try store.insertLook(lookDraft(id: "look-2", slots: [
            slotDraft(id: "slot-2"),
            slotDraft(id: "slot-3", layer: "bottom", styleType: "休闲裤"),
        ]))
        XCTAssertEqual(store.wardrobeItems().map(\.id), ["item-b", "item-a"])
        XCTAssertEqual(store.allLooks().map(\.id), ["look-2", "look-1"])
        XCTAssertEqual(store.looks(season: "summer").map(\.id), ["look-2", "look-1"])
        XCTAssertTrue(store.looks(season: "winter").isEmpty)
        XCTAssertEqual(store.look(id: "look-2")?.slots.map(\.sortOrder) ?? [], [0, 1])
        XCTAssertEqual(store.allLooks(), store.allLooks())
    }

    @MainActor
    func testInsertLookRejectsInvalidLayerOrSeason() throws {
        let (store, _, _) = try makeStore()
        XCTAssertThrowsError(try store.insertLook(lookDraft(id: "look-bad",
                                                            slots: [slotDraft(id: "slot-bad", layer: "围巾")]))) { error in
            XCTAssertEqual(error as? AppFailure, .invalid)
        }
        XCTAssertThrowsError(try store.insertLook(lookDraft(id: "look-bad2",
                                                            season: "夏",
                                                            slots: [slotDraft(id: "slot-bad2")])))
        XCTAssertTrue(store.allLooks().isEmpty)
    }

    @MainActor
    func testReplaceSlotsKeepsOverrideWhenUnchanged() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", mode: .manual("item-a")),
        ]))

        try store.replaceSlots(lookId: "look-1",
                               slots: [slotDraft(id: "slot-1", colorName: "白色")],
                               season: "winter")
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "manual")
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideItemId, "item-a")
        XCTAssertEqual(store.slot(id: "slot-1")?.colorName, "白色")
        XCTAssertEqual(store.slot(id: "slot-1")?.mappedPresetColor, "白色")
        XCTAssertEqual(store.look(id: "look-1")?.season, "winter")

        try store.replaceSlots(lookId: "look-1",
                               slots: [slotDraft(id: "slot-1", layer: "bottom", styleType: "休闲裤")],
                               season: nil)
        XCTAssertEqual(store.slot(id: "slot-1")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-1")?.overrideItemId)
        XCTAssertEqual(store.look(id: "look-1")?.season, "winter")

        try store.replaceSlots(lookId: "look-1",
                               slots: [slotDraft(id: "slot-1", layer: "inner"),
                                       slotDraft(id: "slot-2", layer: "bottom", styleType: "休闲裤")],
                               season: nil)
        XCTAssertEqual(store.look(id: "look-1")?.slots.count, 2)
        XCTAssertEqual(store.slot(id: "slot-2")?.overrideModeRaw, "auto")
        XCTAssertNil(store.slot(id: "slot-2")?.overrideItemId)
    }

    @MainActor
    func testDeleteLookRemovesItFromList() throws {
        let (store, _, _) = try makeStore()
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [slotDraft(id: "slot-1")]))
        _ = try store.insertLook(lookDraft(id: "look-2", slots: [slotDraft(id: "slot-2")]))
        try store.deleteLook(id: "look-1")
        XCTAssertEqual(store.allLooks().map(\.id), ["look-2"])
        XCTAssertNil(store.slot(id: "slot-1"))
        XCTAssertNotNil(store.slot(id: "slot-2"))
    }

    // MARK: - 派生结果

    @MainActor
    func testMatchesAndLookCounts() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a", colorName: "米白色"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", layer: "inner", colorName: "米白色"),
            slotDraft(id: "slot-2", layer: "bottom", styleType: "休闲裤", colorName: "黑色", colorHex: "#26262a"),
        ]))
        let rows = store.matches(lookId: "look-1")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].status, "hit")
        XCTAssertEqual(rows[0].item?.id, "item-a")
        XCTAssertEqual(rows[1].status, "miss")
        XCTAssertNil(rows[1].item)
        let counts = store.lookCounts(season: "summer")["look-1"]
        XCTAssertEqual(counts?.hit, 1)
        XCTAssertEqual(counts?.alt, 0)
        XCTAssertEqual(counts?.miss, 1)
        XCTAssertEqual(store.matches(lookId: "missing-look").count, 0)
    }

    @MainActor
    func testNeedsBucketsAndStability() throws {
        let (store, _, _) = try makeStore()
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", layer: "bottom", styleType: "休闲裤", colorName: "黑色", colorHex: "#26262a"),
        ]))
        _ = try store.insertLook(lookDraft(id: "look-2", slots: [
            slotDraft(id: "slot-2", layer: "bottom", styleType: "休闲裤", colorName: "黑色", colorHex: "#26262a"),
        ]))
        let first = store.needs(season: "summer")
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.layer, "bottom")
        XCTAssertEqual(first.first?.lookCount, 2)
        XCTAssertEqual(Set(first.first?.lookIds ?? []), Set(["look-1", "look-2"]))
        XCTAssertEqual(first, store.needs(season: "summer"))
    }

    @MainActor
    func testPackingIsDeterministic() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a", layers: ["inner"]))
        try store.insertItem(itemDraft(id: "item-b",
                                       colorName: "黑色",
                                       colorHex: "#26262a",
                                       layers: ["bottom"],
                                       styleType: "休闲裤"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", layer: "inner", colorName: "米白色"),
            slotDraft(id: "slot-2", layer: "bottom", styleType: "休闲裤", colorName: "黑色", colorHex: "#26262a"),
        ]))
        let plan = store.packing(season: "summer", nights: 1)
        XCTAssertEqual(plan.summary.lookCount, 1)
        XCTAssertEqual(plan.summary.itemCount, 2)
        XCTAssertEqual(plan.items.map(\.item.id), ["item-a", "item-b"])
        XCTAssertEqual(plan.items.map(\.group), ["top", "bottom"])
        XCTAssertEqual(plan, store.packing(season: "summer", nights: 1))
    }

    @MainActor
    func testRemindersSurviveReopenAndEditing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = MediaStore(root: root)
        do {
            let store = try LocalStore.persistent(media: media)
            _ = try store.insertItem(itemDraft(id: "old"))
            let garment = try XCTUnwrap(try store.context.fetch(FetchDescriptor<WardrobeItemEntity>()).first)
            garment.createdAt = Date().addingTimeInterval(-30 * 86400)
            try store.context.save()
            for i in 0..<5 {
                _ = try store.insertLook(lookDraft(id: "l\(i)", slots: [slotDraft(id: "s\(i)", mode: .missing)]))
            }
            let book = Catalog(store: store, media: media)
            let before = try await book.declutter()
            XCTAssertTrue(before.kept.isEmpty)
            XCTAssertEqual(before.items.map(\.selfKey), ["old"])
            try store.setReminder("old", enabled: false)
            let after = try await book.declutter()
            XCTAssertTrue(after.items.isEmpty)
        }
        let store = try LocalStore.persistent(media: media)
        let book = Catalog(store: store, media: media)
        let reopened = try await book.declutter()
        let item = try XCTUnwrap(reopened.kept.first)
        XCTAssertEqual(item.id, "old")
        try book.updateItem("old", garment: item)
        let edited = try await book.declutter()
        XCTAssertEqual(edited.kept.map(\.selfKey), ["old"])
        XCTAssertTrue(edited.items.isEmpty)
        try store.setReminder("old", enabled: true)
        let restored = try await book.declutter()
        XCTAssertTrue(restored.kept.isEmpty)
        XCTAssertEqual(restored.items.map(\.selfKey), ["old"])
        try store.setReminder("old", enabled: false)
        let kept = try await book.declutter()
        XCTAssertTrue(kept.items.isEmpty)
        try store.setReminder("old", enabled: true)
        let again = try await book.declutter()
        XCTAssertEqual(again.items.map(\.selfKey), ["old"])
        store.itemFetchFailureForTesting = AppFailure.storage
        do { _ = try await book.declutter(); XCTFail("读取失败不能当空库") } catch {}
        store.itemFetchFailureForTesting = nil
        let recovered = try await book.declutter()
        XCTAssertEqual(recovered.items.count, 1)
    }

    @MainActor
    func testDeclutterColdStart() async throws {
        let (store, _, _) = try makeStore()
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [slotDraft(id: "slot-1")]))
        let outcome = try await store.declutter(nowMs: 1_800_000_000_000)
        XCTAssertTrue(outcome.coldStart)
        XCTAssertEqual(outcome.totalLooks, 1)
        XCTAssertEqual(outcome.minLooksRequired, 5)
        XCTAssertTrue(outcome.items.isEmpty)
    }

    @MainActor
    func testRelatedLooksPreferManualThenHit() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", mode: .manual("item-a")),
        ]))
        _ = try store.insertLook(lookDraft(id: "look-2", slots: [slotDraft(id: "slot-2")]))
        _ = try store.insertLook(lookDraft(id: "look-3", slots: [
            slotDraft(id: "slot-3", layer: "bottom", styleType: "休闲裤", colorName: "黑色", colorHex: "#26262a"),
        ]))
        let related = store.relatedLooks(itemId: "item-a")
        XCTAssertEqual(related.map(\.id), ["look-2", "look-1"])
        XCTAssertEqual(related.first?.status, "hit")
        XCTAssertEqual(related.last?.status, "manual")
        XCTAssertTrue(store.relatedLooks(itemId: "missing-item").isEmpty)
    }

    // MARK: - 设置与备份

    @MainActor
    func testSettingsRoundTripAndBackupWhitelist() throws {
        let (store, _, _) = try makeStore()
        let defaults = store.settings()
        XCTAssertEqual(defaults.season, "spring_autumn")
        XCTAssertEqual(defaults.tripSeason, "spring_autumn")
        XCTAssertEqual(defaults.visionMode, "cloud")
        XCTAssertEqual(defaults.visionProvider, "zhipu")
        XCTAssertFalse(defaults.visionEnabled)

        var settings = defaults
        settings.season = "winter"
        settings.tripSeason = "summer"
        settings.visionEnabled = true
        settings.visionMode = "local"
        settings.visionProvider = "ark"
        settings.visionModel = "model-x"
        settings.localServerAddress = "http://192.0.2.1:3210"
        store.saveSettings(settings)

        XCTAssertEqual(store.settings(), settings)
        XCTAssertEqual(store.storedSeason(), "winter")
        store.saveSeason("winter")
        XCTAssertEqual(store.storedSeason(), "winter")

        let snapshot = store.exportSnapshot()
        XCTAssertEqual(Set(snapshot.data.settings.keys), Set(LocalSettings.backupSettingKeys))
        XCTAssertEqual(snapshot.data.settings["season"], "winter")
        XCTAssertEqual(snapshot.data.settings["visionEnabled"], "true")
        XCTAssertNil(snapshot.data.settings["visionMode"])
        XCTAssertNil(snapshot.data.settings["localServerAddress"])
    }

    @MainActor
    func testSnapshotRoundTripRestoresOverrides() throws {
        let (store, _, _) = try makeStore()
        try store.insertItem(itemDraft(id: "item-a"))
        try store.insertItem(itemDraft(id: "item-b"))
        _ = try store.insertLook(lookDraft(id: "look-1", slots: [
            slotDraft(id: "slot-1", mode: .manual("item-b")),
            slotDraft(id: "slot-2", mode: .missing),
            slotDraft(id: "slot-3"),
        ]))
        let snapshot = store.exportSnapshot()
        XCTAssertEqual(snapshot.data.wardrobeItems.count, 2)
        XCTAssertEqual(snapshot.data.looks.count, 1)
        XCTAssertEqual(snapshot.data.looks.first?.slots.count, 3)
        XCTAssertEqual(snapshot.mediaPaths.count, 9)
        XCTAssertEqual(Set(snapshot.mediaPaths).count, 9)
        XCTAssertEqual(Set(snapshot.mediaPaths),
                       Set(["Media/originals/item-a.jpg", "Media/previews/item-a.jpg", "Media/thumbs/item-a.jpg",
                            "Media/originals/item-b.jpg", "Media/previews/item-b.jpg", "Media/thumbs/item-b.jpg",
                            "Media/originals/look-1.jpg", "Media/previews/look-1.jpg", "Media/thumbs/look-1.jpg"]))

        let (other, _, _) = try makeStore()
        try other.replaceAll(with: snapshot.data)

        XCTAssertEqual(Set(other.wardrobeItems().map(\.id)), Set(store.wardrobeItems().map(\.id)))
        XCTAssertEqual(Set(other.allLooks().map(\.id)), Set(store.allLooks().map(\.id)))
        XCTAssertEqual(Set(other.wardrobeItems().map(\.colorName)), Set(store.wardrobeItems().map(\.colorName)))
        XCTAssertEqual(Set(other.wardrobeItems().map(\.mappedPresetColor)), Set(store.wardrobeItems().map(\.mappedPresetColor)))
        XCTAssertEqual(other.slot(id: "slot-1")?.overrideModeRaw, "manual")
        XCTAssertEqual(other.slot(id: "slot-1")?.overrideItemId, "item-b")
        XCTAssertEqual(other.slot(id: "slot-2")?.overrideModeRaw, "missing")
        XCTAssertNil(other.slot(id: "slot-2")?.overrideItemId)
        XCTAssertEqual(other.slot(id: "slot-3")?.overrideModeRaw, "auto")
        XCTAssertEqual(other.look(id: "look-1")?.season, "summer")
    }

    @MainActor
    func testFallbackStoreIsUsable() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-fallback-" + UUID().uuidString.lowercased(), isDirectory: true)
        let media = MediaStore(root: root)
        let store = LocalStore.fallback(media: media)
        try store.insertItem(itemDraft(id: "item-a"))
        XCTAssertEqual(store.wardrobeItems().map(\.id), ["item-a"])
    }
}

