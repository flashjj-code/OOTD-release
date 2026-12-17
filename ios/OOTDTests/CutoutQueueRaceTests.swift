import XCTest
@testable import OOTD

// V2.3 P2 集成追加：双 CutoutQueue 同库同 ID 竞态验证（AIAccess/Intent 队列 vs Catalog 队列）。
//
// 真实拓扑：`AIServiceProvider` 为 AI 写入/找回维护一个 CutoutQueue，`Catalog` 自己也持有一个；
// 两实例共享同一个 LocalStore/MediaStore。本文件用同库上的两个 CutoutQueue 实例 + 可控顺序/结果的
// `CutoutEngine` 复现「先成功后失败」「先失败后成功」「找回时旧任务回写」「旧任务回写已删除/重建项」
// 「跨库互扰」等序列。
//
// 生产默认 `crossInstanceDedupe = true`（同库同 id 同图跨实例只跑一次）；为验证乱序写回保护，
// 部分序列显式关闭该开关强制双任务交错。

final class CutoutQueueRaceTests: XCTestCase {

    // MARK: - 1. 跨实例去重 + 成功后不降级

    @MainActor func testDualQueuesDeduplicateSameStoreSameItemAndKeepDone() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-dedupe")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media

        let aiCall = CutoutRaceRecorder()
        let catalogCall = CutoutRaceRecorder()
        let aiGate = CutoutRaceGate()
        let catalogGate = CutoutRaceGate()
        let donePNG = cutoutPNG(0xA1)
        let aiQueue = CutoutQueue(store: store, media: media,
                                  engine: GatedRaceEngine(outcome: .done(pngData: donePNG, dominantPresetColor: nil),
                                                          gate: aiGate, recorder: aiCall))
        let catalogQueue = CutoutQueue(store: store, media: media,
                                       engine: GatedRaceEngine(outcome: .fallback, gate: catalogGate, recorder: catalogCall))
        defer {
            // 若断言失败导致任务仍挂起，释放闸门避免留下永不结束的任务。
            Task { await aiGate.release(); await catalogGate.release() }
        }

        aiQueue.enqueue(itemId: "race-dedupe")
        catalogQueue.enqueue(itemId: "race-dedupe")

        try await waitUntil("AI 队列任务启动") { await aiCall.count() == 1 }
        try await Task.sleep(nanoseconds: 30_000_000)
        let catalogCalls = await catalogCall.count()
        XCTAssertEqual(catalogCalls, 0, "跨实例去重：同库同 id 同图只应跑一次")
        XCTAssertEqual(aiQueue.activeCount, 1)
        XCTAssertEqual(catalogQueue.activeCount, 0)

        await aiGate.release()
        try await waitUntil("AI 任务写回 done") { store.item(id: "race-dedupe")?.cutoutStatus == "done" }
        let saved = try XCTUnwrap(store.item(id: "race-dedupe"))
        let path = try XCTUnwrap(saved.cutoutImagePath)
        XCTAssertEqual(path, "Media/cutouts/race-dedupe.png")
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), donePNG)
        XCTAssertEqual(aiQueue.activeCount, 0)
        XCTAssertEqual(catalogQueue.activeCount, 0)

        // 先成功后失败：done 已落库后，另一实例再入队（引擎会 fallback）不得降级/覆盖。
        let postDoneCall = CutoutRaceRecorder()
        let postDoneQueue = CutoutQueue(store: store, media: media,
                                        engine: ImmediateRaceEngine(outcome: .fallback, recorder: postDoneCall))
        postDoneQueue.enqueue(itemId: "race-dedupe")
        try await Task.sleep(nanoseconds: 30_000_000)
        let postDoneCalls = await postDoneCall.count()
        XCTAssertEqual(postDoneCalls, 0, "已有有效 done 时不再启动抠图")
        let after = try XCTUnwrap(store.item(id: "race-dedupe"))
        XCTAssertEqual(after.cutoutStatus, "done")
        XCTAssertEqual(after.cutoutImagePath, path)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), donePNG)
        XCTAssertEqual(postDoneQueue.activeCount, 0)
    }

    // MARK: - 2. 强制双任务：先成功后失败 / 先失败后成功 / 新旧 done 覆盖

    @MainActor func testForcedSuccessThenFallbackKeepsDone() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-s-f")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-s-f"
        let donePNG = cutoutPNG(0xB1)
        let doneGate = CutoutRaceGate()
        let failGate = CutoutRaceGate()
        let doneRec = CutoutRaceRecorder()
        let failRec = CutoutRaceRecorder()
        let doneQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: donePNG, dominantPresetColor: nil), gate: doneGate, recorder: doneRec),
            crossInstanceDedupe: false)
        let failQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .fallback, gate: failGate, recorder: failRec), crossInstanceDedupe: false)
        defer { Task { await doneGate.release(); await failGate.release() } }

        // 先入队旧失败任务（token 1），再入队新成功任务（token 2）；成功先完成、旧失败后完成。
        failQueue.enqueue(itemId: id)
        doneQueue.enqueue(itemId: id)
        try await waitUntil("done 任务启动") { await doneRec.count() == 1 }
        try await waitUntil("fallback 任务启动") { await failRec.count() == 1 }

        await doneGate.release()
        try await waitUntil("done 写回") { store.item(id: id)?.cutoutStatus == "done" }
        let path = try XCTUnwrap(store.item(id: id)?.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), donePNG)

        await failGate.release()
        try await waitUntil("fallback 任务结束") { failQueue.activeCount == 0 && doneQueue.activeCount == 0 }
        let final = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(final.cutoutStatus, "done", "后到的失败不得把成功状态降级")
        XCTAssertEqual(final.cutoutImagePath, path)
        XCTAssertTrue(media.exists(path))
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), donePNG)
    }

    @MainActor func testForcedFallbackThenSuccessUpgradesToDone() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-f-s")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-f-s"
        let donePNG = cutoutPNG(0xC1)
        let failGate = CutoutRaceGate()
        let doneGate = CutoutRaceGate()
        let failRec = CutoutRaceRecorder()
        let doneRec = CutoutRaceRecorder()
        let failQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .fallback, gate: failGate, recorder: failRec), crossInstanceDedupe: false)
        let doneQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: donePNG, dominantPresetColor: nil), gate: doneGate, recorder: doneRec),
            crossInstanceDedupe: false)
        defer { Task { await failGate.release(); await doneGate.release() } }

        // 先失败落库，再投递成功任务升级为 done。
        failQueue.enqueue(itemId: id)
        try await waitUntil("fallback 任务启动") { await failRec.count() == 1 }
        await failGate.release()
        try await waitUntil("fallback 写回") { store.item(id: id)?.cutoutStatus == "fallback" }
        XCTAssertNil(store.item(id: id)?.cutoutImagePath)
        XCTAssertFalse(media.exists("Media/cutouts/\(id).png"))

        doneQueue.enqueue(itemId: id)
        try await waitUntil("done 任务启动") { await doneRec.count() == 1 }
        await doneGate.release()
        try await waitUntil("done 升级") { store.item(id: id)?.cutoutStatus == "done" }
        let final = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(final.cutoutImagePath, "Media/cutouts/\(id).png")
        XCTAssertEqual(try Data(contentsOf: media.url(for: "Media/cutouts/\(id).png")), donePNG)
        XCTAssertEqual(failQueue.activeCount, 0)
        XCTAssertEqual(doneQueue.activeCount, 0)
    }

    @MainActor func testOlderDoneTaskCannotOverwriteNewerDonePNG() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-old-new")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-old-new"
        let oldPNG = cutoutPNG(0xD1)
        let newPNG = cutoutPNG(0xD2)
        let oldGate = CutoutRaceGate()
        let newGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let newRec = CutoutRaceRecorder()
        let oldQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: oldPNG, dominantPresetColor: nil), gate: oldGate, recorder: oldRec),
            crossInstanceDedupe: false)
        let newQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec),
            crossInstanceDedupe: false)
        defer { Task { await oldGate.release(); await newGate.release() } }

        oldQueue.enqueue(itemId: id) // token 1（旧）
        newQueue.enqueue(itemId: id) // token 2（新）
        try await waitUntil("旧任务启动") { await oldRec.count() == 1 }
        try await waitUntil("新任务启动") { await newRec.count() == 1 }

        await newGate.release()
        try await waitUntil("新任务写回") { store.item(id: id)?.cutoutStatus == "done" }
        let path = try XCTUnwrap(store.item(id: id)?.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), newPNG)

        await oldGate.release()
        try await waitUntil("旧任务结束") { oldQueue.activeCount == 0 && newQueue.activeCount == 0 }
        let final = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(final.cutoutStatus, "done")
        XCTAssertEqual(final.cutoutImagePath, path)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), newPNG, "旧任务不得覆盖新任务写出的 PNG")
    }

    @MainActor func testNewerEnqueuedTaskWinsEvenIfOlderFinishesFirst() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-old-first")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-old-first"
        let oldPNG = cutoutPNG(0xD3)
        let newPNG = cutoutPNG(0xD4)
        let oldGate = CutoutRaceGate()
        let newGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let newRec = CutoutRaceRecorder()
        let oldQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: oldPNG, dominantPresetColor: nil), gate: oldGate, recorder: oldRec),
            crossInstanceDedupe: false)
        let newQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec),
            crossInstanceDedupe: false)
        defer { Task { await oldGate.release(); await newGate.release() } }

        oldQueue.enqueue(itemId: id) // token 1（旧）
        newQueue.enqueue(itemId: id) // token 2（新）
        try await waitUntil("旧任务启动") { await oldRec.count() == 1 }
        try await waitUntil("新任务启动") { await newRec.count() == 1 }

        await oldGate.release()
        try await waitUntil("旧任务结束") { oldQueue.activeCount == 0 }
        XCTAssertEqual(store.item(id: id)?.cutoutStatus, "pending", "旧任务在更新任务入队后应失效")
        XCTAssertFalse(media.exists("Media/cutouts/\(id).png"))

        await newGate.release()
        try await waitUntil("新任务写回") { store.item(id: id)?.cutoutStatus == "done" }
        let final = try XCTUnwrap(store.item(id: id))
        let path = try XCTUnwrap(final.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), newPNG)
        XCTAssertEqual(newQueue.activeCount, 0)
    }

    // MARK: - 3. 删除 / 找回 / 同 id 重建

    @MainActor func testOldTaskOnDeletedItemLeavesNoOrphanAndRestoreCompletes() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-delete")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-delete"
        let oldGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let oldQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: cutoutPNG(0xE1), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
        defer { Task { await oldGate.release() } }

        oldQueue.enqueue(itemId: id)
        try await waitUntil("旧任务启动") { await oldRec.count() == 1 }

        try store.deleteItems(ids: [id])
        XCTAssertNil(store.item(id: id))
        let snapshot = try XCTUnwrap(try store.trashItems().first { $0.id == id })
        XCTAssertEqual(snapshot.cutoutStatus, "pending")
        XCTAssertNil(snapshot.cutoutImagePath)

        await oldGate.release()
        try await waitUntil("旧任务结束") { oldQueue.activeCount == 0 }
        XCTAssertNil(store.item(id: id), "已删除项不得被旧任务回写")
        let trashAfter = try XCTUnwrap(try store.trashItems().first { $0.id == id })
        XCTAssertEqual(trashAfter.cutoutStatus, "pending")
        XCTAssertNil(trashAfter.cutoutImagePath)
        XCTAssertFalse(media.exists("Media/cutouts/\(id).png"), "删除期间完成的任务不得留孤儿 PNG")

        // 找回后仍 pending：Catalog 重新入队，新任务正常完成。
        let restored = try store.restoreTrashItem(id: id)
        XCTAssertEqual(restored.cutoutStatus, "pending")
        let catalogRec = CutoutRaceRecorder()
        let catalogPNG = cutoutPNG(0xE2)
        let catalogQueue = CutoutQueue(store: store, media: media, engine: ImmediateRaceEngine(
            outcome: .done(pngData: catalogPNG, dominantPresetColor: nil), recorder: catalogRec))
        catalogQueue.enqueue(itemId: id)
        try await waitUntil("找回后任务写回") { store.item(id: id)?.cutoutStatus == "done" }
        let final = try XCTUnwrap(store.item(id: id))
        let path = try XCTUnwrap(final.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), catalogPNG)
    }

    @MainActor func testRestoreWhileOldTaskInFlightDeduplicatesAndCompletesSameImage() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-restore")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-restore"
        let oldPNG = cutoutPNG(0xF1)
        let oldGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let aiQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: oldPNG, dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
        let catalogGate = CutoutRaceGate()
        let catalogRec = CutoutRaceRecorder()
        let catalogQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .fallback, gate: catalogGate, recorder: catalogRec))
        defer { Task { await oldGate.release(); await catalogGate.release() } }

        aiQueue.enqueue(itemId: id)
        try await waitUntil("AI 旧任务启动") { await oldRec.count() == 1 }

        try store.deleteItems(ids: [id])
        let restored = try store.restoreTrashItem(id: id)
        XCTAssertEqual(restored.cutoutStatus, "pending")
        // 找回后 Catalog 会重新入队；同库同 id 同图在 AI 队列仍在途 → 跨实例去重，不重复跑引擎。
        catalogQueue.enqueue(itemId: id)
        try await Task.sleep(nanoseconds: 30_000_000)
        let catalogCalls = await catalogRec.count()
        XCTAssertEqual(catalogCalls, 0, "找回时同图仍在途应跨实例去重")
        XCTAssertEqual(catalogQueue.activeCount, 0)

        await oldGate.release()
        try await waitUntil("旧任务在找回后写回") { store.item(id: id)?.cutoutStatus == "done" }
        let final = try XCTUnwrap(store.item(id: id))
        let path = try XCTUnwrap(final.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), oldPNG)
        XCTAssertEqual(aiQueue.activeCount, 0)
        XCTAssertEqual(catalogQueue.activeCount, 0)
    }

    @MainActor func testRestoredDoneSnapshotIsNotOverwrittenByOldTask() async throws {
        // 旧任务成功 / 旧任务失败两种结果都不得覆盖「找回的 done 快照」。
        try await assertOldTaskCannotOverwriteRestoredDone(
            itemID: "race-restore-done", outcome: .done(pngData: cutoutPNG(0x11), dominantPresetColor: nil))
        try await assertOldTaskCannotOverwriteRestoredDone(
            itemID: "race-restore-done-fallback", outcome: .fallback)
    }

    @MainActor
    private func assertOldTaskCannotOverwriteRestoredDone(itemID: String, outcome: CutoutOutcome) async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: itemID)
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = itemID
        let gate = CutoutRaceGate()
        let rec = CutoutRaceRecorder()
        let queue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: outcome, gate: gate, recorder: rec))
        defer { Task { await gate.release() } }

        queue.enqueue(itemId: id)
        try await waitUntil("旧任务启动") { await rec.count() == 1 }

        // 旧任务仍在途时，另一路径已写出成功抠图（模拟先完成并落库）。
        let existingPNG = cutoutPNG(0x22)
        let existing = try media.saveCutout(id: id, png: existingPNG)
        try store.setCutout(id: id, cutoutImagePath: existing, status: "done")

        try store.deleteItems(ids: [id])
        let restored = try store.restoreTrashItem(id: id)
        XCTAssertEqual(restored.cutoutStatus, "done")
        XCTAssertEqual(restored.cutoutImagePath, existing)
        XCTAssertEqual(try Data(contentsOf: media.url(for: existing)), existingPNG)

        await gate.release()
        try await waitUntil("旧任务结束") { queue.activeCount == 0 }
        let final = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(final.cutoutStatus, "done")
        XCTAssertEqual(final.cutoutImagePath, existing)
        XCTAssertEqual(try Data(contentsOf: media.url(for: existing)), existingPNG,
                       "找回的 done 快照不得被删除前启动的旧任务覆盖")
    }

    @MainActor func testOldTaskIsStaleAfterRestoreStartsNewerTask() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-restore-newer")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-restore-newer"
        let oldGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let oldQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: cutoutPNG(0x31), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
        let newGate = CutoutRaceGate()
        let newRec = CutoutRaceRecorder()
        // 关闭去重以强制「找回后新任务」与「删除前旧任务」同时存在（验证旧任务不能回写）。
        let newQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .fallback, gate: newGate, recorder: newRec), crossInstanceDedupe: false)
        defer { Task { await oldGate.release(); await newGate.release() } }

        oldQueue.enqueue(itemId: id)
        try await waitUntil("旧任务启动") { await oldRec.count() == 1 }

        try store.deleteItems(ids: [id])
        let restored = try store.restoreTrashItem(id: id)
        XCTAssertEqual(restored.cutoutStatus, "pending")
        newQueue.enqueue(itemId: id)
        try await waitUntil("新任务启动") { await newRec.count() == 1 }

        await newGate.release()
        try await waitUntil("新任务写回 fallback") { store.item(id: id)?.cutoutStatus == "fallback" }
        XCTAssertNil(store.item(id: id)?.cutoutImagePath)

        await oldGate.release()
        try await waitUntil("旧任务结束") { oldQueue.activeCount == 0 && newQueue.activeCount == 0 }
        let final = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(final.cutoutStatus, "fallback", "旧任务成功不得覆盖找回后新任务的较新结果")
        XCTAssertNil(final.cutoutImagePath)
        XCTAssertFalse(media.exists("Media/cutouts/\(id).png"))
    }

    @MainActor func testRecreatedSameIdOldTaskCannotWriteBackToNewItem() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-recreate")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-recreate"
        let oldGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let oldQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: cutoutPNG(0x41), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
        defer { Task { await oldGate.release() } }

        oldQueue.enqueue(itemId: id)
        try await waitUntil("旧任务启动") { await oldRec.count() == 1 }

        try store.deleteItems(ids: [id])
        try await Task.sleep(nanoseconds: 10_000_000)
        let newItem = try insertRaceItem(store: store, media: media, id: id, styleType: "衬衫",
                                         original: "Media/originals/\(id)-new.jpg",
                                         preview: "Media/previews/\(id)-new.jpg",
                                         thumb: "Media/thumbs/\(id)-new.jpg")
        XCTAssertEqual(newItem.styleType, "衬衫")

        let newGate = CutoutRaceGate()
        let newRec = CutoutRaceRecorder()
        let newPNG = cutoutPNG(0x42)
        let newQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec))
        defer { Task { await newGate.release() } }
        newQueue.enqueue(itemId: id)
        try await waitUntil("新项任务启动") { await newRec.count() == 1 }

        await newGate.release()
        try await waitUntil("新项写回") { store.item(id: id)?.cutoutStatus == "done" }
        let path = try XCTUnwrap(store.item(id: id)?.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), newPNG)

        await oldGate.release()
        try await waitUntil("旧任务结束") { oldQueue.activeCount == 0 && newQueue.activeCount == 0 }
        let final = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(final.styleType, "衬衫")
        XCTAssertEqual(final.cutoutStatus, "done")
        XCTAssertEqual(final.cutoutImagePath, path)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), newPNG,
                       "同 id 重建后旧图任务不得写回新项或覆盖新 PNG")
    }

    @MainActor func testOldTaskFinishingBeforeNewItemTaskDoesNotBlockIt() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandbox = try makeRaceSandbox(itemID: "race-recreate-early")
        defer { cleanUp(sandbox.root) }
        let store = sandbox.store
        let media = sandbox.media
        let id = "race-recreate-early"
        let oldGate = CutoutRaceGate()
        let oldRec = CutoutRaceRecorder()
        let oldQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: cutoutPNG(0x51), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
        defer { Task { await oldGate.release() } }

        oldQueue.enqueue(itemId: id)
        try await waitUntil("旧任务启动") { await oldRec.count() == 1 }

        try store.deleteItems(ids: [id])
        try await Task.sleep(nanoseconds: 10_000_000)
        _ = try insertRaceItem(store: store, media: media, id: id, styleType: "衬衫",
                               original: "Media/originals/\(id)-new.jpg",
                               preview: "Media/previews/\(id)-new.jpg",
                               thumb: "Media/thumbs/\(id)-new.jpg")

        let newGate = CutoutRaceGate()
        let newRec = CutoutRaceRecorder()
        let newPNG = cutoutPNG(0x52)
        let newQueue = CutoutQueue(store: store, media: media, engine: GatedRaceEngine(
            outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec))
        defer { Task { await newGate.release() } }
        newQueue.enqueue(itemId: id)
        try await waitUntil("新项任务启动") { await newRec.count() == 1 }

        // 旧任务先结束：token 已过期 → 不得写回新项。
        await oldGate.release()
        try await waitUntil("旧任务结束") { oldQueue.activeCount == 0 }
        let mid = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(mid.cutoutStatus, "pending")
        XCTAssertNil(mid.cutoutImagePath)
        XCTAssertFalse(media.exists("Media/cutouts/\(id).png"))

        await newGate.release()
        try await waitUntil("新项任务写回") { store.item(id: id)?.cutoutStatus == "done" }
        let final = try XCTUnwrap(store.item(id: id))
        let path = try XCTUnwrap(final.cutoutImagePath)
        XCTAssertEqual(try Data(contentsOf: media.url(for: path)), newPNG)
        XCTAssertEqual(newQueue.activeCount, 0)
    }

    // MARK: - 4. 跨库隔离（AppStore 单例库 vs 测试/验收库）

    @MainActor func testSameItemIDInDifferentStoresDoesNotCrossDedupeOrWrite() async throws {
        CutoutQueue.resetSharedStateForTesting()
        let sandboxA = try makeRaceSandbox(itemID: "same-id")
        let sandboxB = try makeRaceSandbox(itemID: "same-id")
        defer {
            cleanUp(sandboxA.root)
            cleanUp(sandboxB.root)
        }
        let id = "same-id"
        let pngA = cutoutPNG(0xA1)
        let pngB = cutoutPNG(0xB1)
        let gateA = CutoutRaceGate()
        let gateB = CutoutRaceGate()
        let recA = CutoutRaceRecorder()
        let recB = CutoutRaceRecorder()
        let queueA = CutoutQueue(store: sandboxA.store, media: sandboxA.media, engine: GatedRaceEngine(
            outcome: .done(pngData: pngA, dominantPresetColor: nil), gate: gateA, recorder: recA))
        let queueB = CutoutQueue(store: sandboxB.store, media: sandboxB.media, engine: GatedRaceEngine(
            outcome: .done(pngData: pngB, dominantPresetColor: nil), gate: gateB, recorder: recB))
        defer { Task { await gateA.release(); await gateB.release() } }

        queueA.enqueue(itemId: id)
        queueB.enqueue(itemId: id)
        try await waitUntil("A 库任务启动") { await recA.count() == 1 }
        try await waitUntil("B 库任务启动") { await recB.count() == 1 }

        await gateA.release()
        await gateB.release()
        try await waitUntil("A 库完成") { sandboxA.store.item(id: id)?.cutoutStatus == "done" }
        try await waitUntil("B 库完成") { sandboxB.store.item(id: id)?.cutoutStatus == "done" }

        let pathA = try XCTUnwrap(sandboxA.store.item(id: id)?.cutoutImagePath)
        let pathB = try XCTUnwrap(sandboxB.store.item(id: id)?.cutoutImagePath)
        XCTAssertEqual(pathA, "Media/cutouts/\(id).png")
        XCTAssertEqual(pathB, "Media/cutouts/\(id).png")
        XCTAssertNotEqual(sandboxA.root, sandboxB.root)
        XCTAssertEqual(try Data(contentsOf: sandboxA.media.url(for: pathA)), pngA)
        XCTAssertEqual(try Data(contentsOf: sandboxB.media.url(for: pathB)), pngB)
        XCTAssertEqual(queueA.activeCount, 0)
        XCTAssertEqual(queueB.activeCount, 0)
    }

    // MARK: - 夹具

    private struct Sandbox {
        let store: LocalStore
        let media: MediaStore
        let root: URL
    }

    @MainActor
    private func makeRaceSandbox(itemID: String) throws -> Sandbox {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OOTDCutoutRace-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let media = MediaStore(root: root)
        try media.prepare()
        let store = try LocalStore.inMemory(media: media)
        _ = try insertRaceItem(store: store, media: media, id: itemID)
        return Sandbox(store: store, media: media, root: root)
    }

    @MainActor
    @discardableResult
    private func insertRaceItem(store: LocalStore, media: MediaStore, id: String, styleType: String = "T恤",
                                original: String? = nil, preview: String? = nil,
                                thumb: String? = nil) throws -> WardrobeItem {
        let originalPath = original ?? MediaStore.originalRelativePath(id: id)
        let previewPath = preview ?? MediaStore.previewRelativePath(id: id)
        let thumbPath = thumb ?? MediaStore.thumbRelativePath(id: id)
        for path in [originalPath, previewPath, thumbPath] {
            let url = media.url(for: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xff, 0xd8, 0xff, 0xe0]).write(to: url)
        }
        return try store.insertItem(ItemDraft(id: id, styleType: styleType, fit: "常规", layers: ["inner"],
                                              colorName: "白色", colorHex: "#fbfaf7",
                                              originalImagePath: originalPath, previewImagePath: previewPath,
                                              thumbImagePath: thumbPath))
    }

    private func cleanUp(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private func cutoutPNG(_ marker: UInt8) -> Data {
        Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, marker, marker, marker, marker])
    }

    @MainActor
    private func waitUntil(_ message: String, timeout: TimeInterval = 5,
                           _ condition: @MainActor () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await condition()) {
            if Date() >= deadline {
                XCTFail("等待超时：\(message)")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

// MARK: - 测试替身

private actor CutoutRaceGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    func release() {
        open = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending { continuation.resume() }
    }
}

private actor CutoutRaceRecorder {
    private(set) var callCount = 0
    func record() { callCount += 1 }
    func count() -> Int { callCount }
}

private struct GatedRaceEngine: CutoutEngine {
    let outcome: CutoutOutcome
    let gate: CutoutRaceGate
    let recorder: CutoutRaceRecorder

    func cutout(imageURL: URL) async -> CutoutOutcome {
        await recorder.record()
        await gate.wait()
        return outcome
    }
}

private struct ImmediateRaceEngine: CutoutEngine {
    let outcome: CutoutOutcome
    let recorder: CutoutRaceRecorder

    func cutout(imageURL: URL) async -> CutoutOutcome {
        await recorder.record()
        return outcome
    }
}
