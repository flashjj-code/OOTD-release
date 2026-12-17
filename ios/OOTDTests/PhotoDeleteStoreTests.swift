import XCTest
import Foundation
import SwiftData
@testable import OOTD

/// P4 第 2 轮 ②/③/⑥：LocalStore/Catalog 删除按实际提交计数、读失败抛出（不空结果假成功）、
/// A/B 确认后 B 被移走、跨到期找回/彻删 notFound 刷新角标、零清理重试也刷新、共享媒体彻删保护。
@MainActor
private func makeStore() throws -> (store: LocalStore, media: MediaStore, root: URL) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ootd-p4-store-" + UUID().uuidString.lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let media = MediaStore(root: root)
    let store = try LocalStore.inMemory(media: media)
    return (store, media, root)
}

@MainActor
private func insertItemWithMedia(_ store: LocalStore,
                                 _ media: MediaStore,
                                 id: String,
                                 styleType: String = "大衣",
                                 colorName: String = "黑色") throws -> (original: String, preview: String, thumb: String, cutout: String) {
    let data = Data([0xFF, 0xD8, 0xFF, 0xD9])
    let photo = PreparedPhoto(id: id,
                              originalURL: try media.writeTempJPEG(data, prefix: "original"),
                              previewURL: try media.writeTempJPEG(data, prefix: "preview"),
                              thumbURL: try media.writeTempJPEG(data, prefix: "thumb"))
    let paths = try media.finalize(prepared: photo)
    try store.insertItem(ItemDraft(id: id,
                                   styleType: styleType,
                                   fit: "常规",
                                   layers: ["outer"],
                                   colorName: colorName,
                                   colorHex: ColorEngine.palette[colorName] ?? "#26262a",
                                   originalImagePath: paths.original,
                                   previewImagePath: paths.preview,
                                   thumbImagePath: paths.thumb))
    let cutout = try media.saveCutout(id: id, png: data)
    try store.setCutout(id: id, cutoutImagePath: cutout, status: "done")
    return (paths.original, paths.preview, paths.thumb, cutout)
}

@MainActor
private func insertSharedItem(_ store: LocalStore,
                              id: String,
                              files: (original: String, preview: String, thumb: String, cutout: String)) throws {
    try store.insertItem(ItemDraft(id: id,
                                   styleType: "毛衣",
                                   fit: "常规",
                                   layers: ["mid"],
                                   colorName: "深灰色",
                                   colorHex: ColorEngine.palette["深灰色"] ?? "#5b5c61",
                                   originalImagePath: files.original,
                                   previewImagePath: files.preview,
                                   thumbImagePath: files.thumb))
    try store.setCutout(id: id, cutoutImagePath: files.cutout, status: "done")
}

final class PhotoDeleteStoreTests: XCTestCase {
    // MARK: - ② 实际提交计数 / 读失败 / A·B 状态变化

    @MainActor
    func testDeleteItemsReturnsActualCommittedCountAndKeepsIgnoreMissingContract() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        _ = try insertItemWithMedia(store, media, id: "B")

        XCTAssertEqual(try store.deleteItems(ids: []), 0)
        XCTAssertEqual(try store.deleteItems(ids: ["missing"]), 0, "缺失 id 继续静默忽略，返回 0")
        XCTAssertNotNil(store.item(id: "A"))
        XCTAssertNotNil(store.item(id: "B"))

        // 缺失 id + 已存在 id：只按实际移出计数返回 1（不因 missing 抛错、不谎报 2）。
        XCTAssertEqual(try store.deleteItems(ids: ["A", "missing"]), 1)
        XCTAssertNil(store.item(id: "A"))
        XCTAssertNotNil(store.item(id: "B"))
        XCTAssertEqual(try store.trashItems().map(\.id), ["A"])

        XCTAssertEqual(try store.deleteItems(ids: ["B"]), 1)
        XCTAssertEqual(Set(try store.trashItems().map(\.id)), ["A", "B"])
    }

    /// ② 「A/B 确认后 B 被移走」：确认清单勾选 A、B，提交前 B 已被移出 →
    /// 提交只移出 A（返回 1），B 的旧回收站快照保留；UI outcome 与实际件数一致并提示复核。
    @MainActor
    func testABConfirmThenBMovedBeforeSubmitReturnsOneAndPromptsReview() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        _ = try insertItemWithMedia(store, media, id: "B")
        let bOldNow = Date(timeIntervalSince1970: 1_700_000_000)
        try store.deleteItems(ids: ["B"], source: TrashSource.app.rawValue, now: bOldNow)

        let removed = try store.deleteItems(ids: ["A", "B"], source: TrashSource.photo.rawValue)
        XCTAssertEqual(removed, 1, "只应移出仍在衣橱的 A；B 已被移走、按缺失 id 忽略")
        XCTAssertNil(store.item(id: "A"))
        XCTAssertNil(store.item(id: "B"))

        let trash = try store.trashItems()
        XCTAssertEqual(trash.map(\.id).sorted(), ["A", "B"], "B 的旧快照不能被覆盖/重复")
        let aSnapshot = try XCTUnwrap(trash.first { $0.id == "A" })
        let bSnapshot = try XCTUnwrap(trash.first { $0.id == "B" })
        XCTAssertEqual(aSnapshot.source, "photo")
        XCTAssertEqual(bSnapshot.source, "app", "B 旧快照来源/时间保持")
        XCTAssertEqual(bSnapshot.deletedAt.timeIntervalSince1970, bOldNow.timeIntervalSince1970, accuracy: 0.001)

        let outcome = DeleteSubmitOutcome(removed: removed, checked: 2)
        XCTAssertTrue(outcome.isMismatch)
        XCTAssertEqual(outcome.missingCount, 1)
        XCTAssertEqual(outcome.toastText, "已移出衣橱 · 1 件（勾选 2 件，1 件已不在衣橱，请复核）")
        XCTAssertEqual(outcome.reviewMessage, "实际移出 1 件，勾选 2 件，有 1 件已不在衣橱，请复核")
    }

    /// ② 提交读取失败必须抛出（不能把 fetchItems 失败当空 → 假成功）；数据原样不删。
    @MainActor
    func testDeleteItemsThrowsOnItemReadFailureAndDoesNotDelete() throws {
        let (store, media, _) = try makeStore()
        let files = try insertItemWithMedia(store, media, id: "A")

        store.itemFetchFailureForTesting = AppFailure.storage
        XCTAssertThrowsError(try store.deleteItems(ids: ["A"])) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        store.itemFetchFailureForTesting = nil

        XCTAssertNotNil(store.item(id: "A"))
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertTrue(media.exists(files.original), "读失败不得删除媒体/移动数据")
    }

    /// ② Catalog.deleteItems：返回实际提交计数；读取失败抛出；失败后角标/衣橱状态同步。
    @MainActor
    func testCatalogDeleteItemsReturnsActualCountAndThrowsOnReadFailure() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        _ = try insertItemWithMedia(store, media, id: "B")
        let book = Catalog(store: store, media: media)

        let removed = try book.deleteItems(["A", "missing"])
        XCTAssertEqual(removed, 1)
        XCTAssertNil(book.item(id: "A"))
        XCTAssertNotNil(book.item(id: "B"))
        XCTAssertEqual(try book.trashCount(), 1)

        let before = book.revision
        store.itemFetchFailureForTesting = AppFailure.storage
        XCTAssertThrowsError(try book.deleteItems(["B"])) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        store.itemFetchFailureForTesting = nil
        XCTAssertGreaterThan(book.revision, before, "失败也 reload 同步状态")
        XCTAssertNotNil(book.item(id: "B"))
        XCTAssertEqual(try book.trashCount(), 1)
    }

    // MARK: - ③ 跨到期找回 / 彻删 notFound 刷新；零清理也刷新；清理/读失败可观察

    @MainActor
    func testCatalogTrashFailuresRefreshRevisionAndZeroCleanupStillRefreshes() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        _ = try insertItemWithMedia(store, media, id: "B")
        _ = try insertItemWithMedia(store, media, id: "C")
        let book = Catalog(store: store, media: media)

        // 重试/进入时即使零清理也要 reload 刷新角标/列表。
        let r0 = book.revision
        XCTAssertEqual(try book.purgeExpiredTrashIfNeeded(), 0)
        XCTAssertGreaterThan(book.revision, r0, "零清理也要刷新角标/列表")
        XCTAssertFalse(book.trashUnavailable)
        XCTAssertEqual(book.trashBadge(), .count(0))

        // 跨到期找回：过期未清理项 → 先清快照再 notFound；Catalog 必须刷新（revision++ 且列表/角标更新）。
        let past = Date().addingTimeInterval(-31 * 86_400)
        try store.deleteItems(ids: ["A"], now: past)
        let r1 = book.revision
        XCTAssertThrowsError(try book.restoreTrashItem("A")) { error in
            XCTAssertEqual(error as? AppFailure, .notFound)
        }
        XCTAssertGreaterThan(book.revision, r1, "跨到期找回失败也要刷新列表与角标")
        XCTAssertEqual(try book.trashCount(), 0)

        // 彻删 notFound：同样刷新。
        let r2 = book.revision
        XCTAssertThrowsError(try book.purgeTrashItem("A")) { error in
            XCTAssertEqual(error as? AppFailure, .notFound)
        }
        XCTAssertGreaterThan(book.revision, r2, "彻删 notFound 也要刷新列表与角标")

        // 回收站读失败：清理抛出并通知观察者（Closet 角标显示「未知」、TrashView 错误态）；恢复后零清理重试也刷新。
        try store.deleteItems(ids: ["B"])
        store.trashFetchFailureForTesting = AppFailure.storage
        let r3 = book.revision
        XCTAssertThrowsError(try book.purgeExpiredTrashIfNeeded()) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        XCTAssertGreaterThan(book.revision, r3, "清理/读失败也要通知 UI 显示未知/暂时打不开")
        XCTAssertTrue(book.trashUnavailable, "清理/读失败后保持不可用（角标未知/错误态保留）")
        XCTAssertEqual(book.trashBadge(), .unknown)
        XCTAssertThrowsError(try book.trashCount())
        XCTAssertThrowsError(try book.deleteItems(["C"])) { error in
            XCTAssertEqual(error as? AppFailure, .storage, "已有 id 的删除在回收站读失败时抛出，不假成功")
        }
        XCTAssertNotNil(store.item(id: "C"), "读失败不得删除 C")
        XCTAssertTrue(book.trashUnavailable, "业务失败后的 revision 刷新不得清掉不可用状态")
        store.trashFetchFailureForTesting = nil

        let r4 = book.revision
        XCTAssertEqual(try book.purgeExpiredTrashIfNeeded(), 0)
        XCTAssertGreaterThan(book.revision, r4, "恢复后重试即使零清理也要刷新")
        XCTAssertFalse(book.trashUnavailable, "成功清理/重试后才恢复可用")
        XCTAssertEqual(book.trashBadge(), .count(1))
        XCTAssertEqual(try book.trashCount(), 1)
        XCTAssertEqual(try book.trashItems().map(\.id), ["B"])
    }

    // MARK: - ② 清单读取失败 vs 无匹配；单删 0 件；③ 过期 A + itemFetchFailure 组合

    /// ② 清单读取失败必须抛出（错误提示），与「无匹配/无候选」区分：缺 id → 空清单，拍合照无匹配 → 无候选行。
    @MainActor
    func testDeleteCandidatesReadFailureIsDistinctFromNoMatchAndNoCandidate() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        let book = Catalog(store: store, media: media)

        XCTAssertEqual(try store.wardrobeItemsForDeletion().map(\.id), ["A"])
        XCTAssertEqual(try book.deleteCandidates().map(\.id), ["A"])
        // 无匹配：所选 id 都不在衣橱 → 空清单（不是读取失败）。
        let items = try book.deleteCandidates()
        XCTAssertTrue(DeleteConfirmBuilder.multiSelect(ids: ["missing-a", "missing-b"], items: items).isEmpty)
        XCTAssertFalse(DeleteListNotice.noSelectionMatch.isEmpty)
        XCTAssertNotEqual(DeleteListNotice.noSelectionMatch, DeleteListNotice.readFailure)

        // 读失败 → 抛出（由 Closet/PhotoDeleteFlow 显示「衣橱清单读取失败，请重试」），不返回空清单。
        store.itemFetchFailureForTesting = AppFailure.storage
        XCTAssertThrowsError(try store.wardrobeItemsForDeletion()) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        XCTAssertThrowsError(try book.deleteCandidates()) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        // 读失败期间不能把它当空衣橱去误报「无匹配/无候选」。
        store.itemFetchFailureForTesting = nil
        XCTAssertEqual(try book.deleteCandidates().map(\.id), ["A"])

        // 无候选：拍合照 1 个识别件仍 1 行，但行内候选为空（提示「衣橱里没找到这件」）。
        let rows = DeleteConfirmBuilder.photo(
            pieces: [RecognizedPiece(layers: ["shoes"], styleType: "运动鞋", fit: "常规",
                                    colorName: "军绿色", colorHex: "#6d7150", bbox: [0.1, 0.1, 0.5, 0.5])],
            items: items)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].candidateIds.isEmpty)
        XCTAssertFalse(rows[0].hasCandidates)
    }

    /// ② 单删 0 件：不得报「已移出」成功（返回 0；UI 用准确提示），不新增回收站快照。
    @MainActor
    func testSingleDeleteZeroIsNotSuccessAndAddsNoSnapshot() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        let book = Catalog(store: store, media: media)

        XCTAssertEqual(try book.deleteItem("A"), 1)
        XCTAssertEqual(try book.trashItems().map(\.id), ["A"])

        // 已被移走 / 不在衣橱：再次删除返回 0（旧接口忽略缺失 id 契约），不新增快照、不覆盖旧快照。
        let trashBefore = try book.trashCount()
        XCTAssertEqual(try book.deleteItem("A"), 0)
        XCTAssertEqual(try book.trashCount(), trashBefore)
        XCTAssertEqual(try book.trashItems().map(\.id), ["A"])
        XCTAssertEqual(DeleteListNotice.singleDeleteFailure(removed: 0), DeleteListNotice.singleDeleteGone)
        XCTAssertNil(DeleteListNotice.singleDeleteFailure(removed: 1))
        XCTAssertNotEqual(DeleteListNotice.singleDeleteGone, "已移出衣橱")
    }

    /// ③ 过期 A + itemFetchFailure 组合：过期清理失败 → 角标保持「未知」、TrashView 错误态不被 revision 自动刷新清掉；
    /// 恢复后重试成功 → 过期 A 被清理、角标/列表恢复。
    @MainActor
    func testExpiredItemWithItemFetchFailureKeepsTrashUnknownAndErrorUntilRetrySucceeds() throws {
        let (store, media, _) = try makeStore()
        _ = try insertItemWithMedia(store, media, id: "A")
        let past = Date().addingTimeInterval(-31 * 86_400)
        try store.deleteItems(ids: ["A"], now: past) // 过期未清理的 A 留在回收站
        let book = Catalog(store: store, media: media)
        XCTAssertFalse(book.trashUnavailable)
        XCTAssertEqual(book.trashBadge(), .count(1))
        XCTAssertEqual(try book.trashItems().map(\.id), ["A"])

        // 过期清理需要计算引用集（读衣橱）；itemFetchFailure → 清理失败、A 快照保留。
        store.itemFetchFailureForTesting = AppFailure.storage
        let r0 = book.revision
        XCTAssertThrowsError(try book.purgeExpiredTrashIfNeeded()) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        XCTAssertGreaterThan(book.revision, r0)
        XCTAssertTrue(book.trashUnavailable, "过期清理失败后保持不可用")
        XCTAssertEqual(book.trashBadge(), .unknown, "清理失败后角标保持未知（即使原始 trashCount 能读到 1）")
        XCTAssertEqual(try book.trashCount(), 1, "引用集读取失败不得删除过期快照")
        XCTAssertEqual(try book.trashItems().map(\.id), ["A"])

        // TrashView 错误态：加载失败后，revision 自动刷新不能拿陈旧列表把错误清掉。
        var list = TrashListModel()
        list.load(purge: { _ = try book.purgeExpiredTrashIfNeeded() },
                  read: { try book.trashItems() })
        XCTAssertTrue(list.loaded)
        XCTAssertTrue(list.loadFailed, "清理失败 → 错误态")
        XCTAssertTrue(list.items.isEmpty, "错误态不展示陈旧列表")

        book.reload()
        let stale = try book.trashItems()
        XCTAssertEqual(stale.map(\.id), ["A"], "陈旧过期项仍能被原始读取到")
        list.refresh(unavailable: book.trashUnavailable, read: { stale })
        XCTAssertTrue(list.loadFailed, "revision 自动刷新不得清空错误态")
        XCTAssertTrue(list.items.isEmpty, "不可用时不用陈旧列表覆盖错误态")
        XCTAssertEqual(book.trashBadge(), .unknown, "角标未知保持到重试成功")
        XCTAssertTrue(book.trashUnavailable)

        // 恢复：重试成功 → 过期 A 被清理、不可用清除、角标/列表恢复、错误态清除。
        store.itemFetchFailureForTesting = nil
        let r1 = book.revision
        XCTAssertEqual(try book.purgeExpiredTrashIfNeeded(), 1, "恢复后重试应清掉过期 A")
        XCTAssertGreaterThan(book.revision, r1)
        XCTAssertFalse(book.trashUnavailable)
        XCTAssertEqual(book.trashBadge(), .count(0))
        XCTAssertTrue(try book.trashItems().isEmpty)
        list.load(purge: { _ = try book.purgeExpiredTrashIfNeeded() },
                  read: { try book.trashItems() })
        XCTAssertTrue(list.loaded)
        XCTAssertFalse(list.loadFailed)
        XCTAssertTrue(list.items.isEmpty)
    }

    // MARK: - ⑥ 共享媒体彻删保护（同路径仍被引用时不删文件；读失败不得当空删文件）

    @MainActor
    func testSharedMediaSurvivesPurgeUntilLastReferenceRemovedAndReadFailureProtectsFiles() throws {
        let (store, media, _) = try makeStore()
        let files = try insertItemWithMedia(store, media, id: "A")
        try insertSharedItem(store, id: "B", files: files)

        // 两件都经拍合照来源软删进回收站（同路径被两条快照引用）。
        XCTAssertEqual(try store.deleteItems(ids: ["A"], source: TrashSource.photo.rawValue), 1)
        XCTAssertEqual(try store.deleteItems(ids: ["B"], source: TrashSource.photo.rawValue), 1)
        XCTAssertEqual(try store.trashItems().count, 2)

        // 引用集计算读失败：彻删必须抛错且不删快照/不删文件（不能把读失败当空引用集去删文件）。
        store.itemFetchFailureForTesting = AppFailure.storage
        XCTAssertThrowsError(try store.purgeTrashItem(id: "A")) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        store.itemFetchFailureForTesting = nil
        XCTAssertEqual(try store.trashItems().count, 2)
        XCTAssertTrue(media.exists(files.original))
        XCTAssertTrue(media.exists(files.cutout))

        // 彻删 A：B 快照仍引用同一路径 → 文件保留。
        try store.purgeTrashItem(id: "A")
        XCTAssertEqual(try store.trashItems().map(\.id), ["B"])
        XCTAssertTrue(media.exists(files.original), "同路径仍被 B 引用，文件必须保留")
        XCTAssertTrue(media.exists(files.preview))
        XCTAssertTrue(media.exists(files.thumb))
        XCTAssertTrue(media.exists(files.cutout))

        // 彻删 B（最后一条引用）→ 文件才被删除。
        try store.purgeTrashItem(id: "B")
        XCTAssertTrue(try store.trashItems().isEmpty)
        XCTAssertFalse(media.exists(files.original))
        XCTAssertFalse(media.exists(files.preview))
        XCTAssertFalse(media.exists(files.thumb))
        XCTAssertFalse(media.exists(files.cutout))
    }
}
