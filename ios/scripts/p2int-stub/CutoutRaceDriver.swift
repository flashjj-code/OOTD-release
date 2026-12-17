import Foundation

// Windows 无 UIKit/Combine 下的 CutoutQueue 纯逻辑驱动：编译仓库真实
// ios/OOTD/Media/CutoutQueue.swift（构建副本仅去掉 `import Combine` 与 `@Published` 包装器，
// 其余逻辑逐行一致），在内存 LocalStore/MediaStore 桩上跑双队列竞态序列。

protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

enum CutoutOutcome: Sendable {
    case done(pngData: Data, dominantPresetColor: String?)
    case fallback
}

protocol CutoutEngine: Sendable {
    func cutout(imageURL: URL) async -> CutoutOutcome
}

struct FallbackCutoutEngine: CutoutEngine {
    func cutout(imageURL: URL) async -> CutoutOutcome { .fallback }
}

enum CutoutEngineFactory {
    static func make() -> CutoutEngine { FallbackCutoutEngine() }
}

actor RaceGate {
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

actor RaceRecorder {
    private(set) var callCount = 0
    func record() { callCount += 1 }
    func count() -> Int { callCount }
}

struct GatedEngine: CutoutEngine {
    let outcome: CutoutOutcome
    let gate: RaceGate
    let recorder: RaceRecorder
    func cutout(imageURL: URL) async -> CutoutOutcome {
        await recorder.record()
        await gate.wait()
        return outcome
    }
}

struct ImmediateEngine: CutoutEngine {
    let outcome: CutoutOutcome
    let recorder: RaceRecorder
    func cutout(imageURL: URL) async -> CutoutOutcome {
        await recorder.record()
        return outcome
    }
}

var failures = [String]()
func expect(_ condition: Bool, _ message: String) {
    if condition { print("  PASS: \(message)") } else { print("  FAIL: \(message)"); failures.append(message) }
}

func cutoutPNG(_ marker: UInt8) -> Data {
    Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, marker, marker, marker, marker])
}

@MainActor
func sandbox(_ id: String) throws -> (store: LocalStore, media: MediaStore, root: URL) {
    let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".p2int-stub-tmp/cutout-race", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let root = base.appendingPathComponent(UUID().uuidString)
    let media = MediaStore(root: root)
    try media.prepare()
    let store = LocalStore(media: media)
    store.settings = LocalSettings(season: "winter", aiReadEnabled: true, aiWriteEnabled: true)
    _ = try insertItem(store: store, media: media, id: id)
    return (store, media, root)
}

@MainActor
@discardableResult
func insertItem(store: LocalStore, media: MediaStore, id: String, styleType: String = "T恤",
                original: String? = nil, preview: String? = nil, thumb: String? = nil) throws -> WardrobeItem {
    let o = original ?? MediaStore.originalRelativePath(id: id)
    let p = preview ?? MediaStore.previewRelativePath(id: id)
    let t = thumb ?? MediaStore.thumbRelativePath(id: id)
    for path in [o, p, t] {
        let url = media.url(for: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xff, 0xd8, 0xff, 0xe0]).write(to: url)
    }
    return try store.insertItem(ItemDraft(id: id, styleType: styleType, fit: "常规", layers: ["inner"],
                                          colorName: "白色", colorHex: "#fbfaf7",
                                          originalImagePath: o, previewImagePath: p, thumbImagePath: t))
}

@MainActor
func waitUntil(_ label: String, timeout: TimeInterval = 5, _ condition: @MainActor () async -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() >= deadline {
            expect(false, "等待超时：\(label)")
            return
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

@MainActor
func data(_ media: MediaStore, _ path: String) -> Data {
    (try? Data(contentsOf: media.url(for: path))) ?? Data()
}

@main
struct CutoutRaceDriver {
    static func main() async {
        await runAll()
        if failures.isEmpty {
            print("ALL CUTOUT RACE CASES PASSED")
        } else {
            print("FAILURES(\(failures.count)): \(failures)")
            exit(1)
        }
    }

    @MainActor
    static func runAll() async {
        // 1. 跨实例去重 + 成功后不降级
        do {
            print("case1 dual queue dedupe + done stays")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("dedupe")
            let aiCall = RaceRecorder(), catalogCall = RaceRecorder()
            let aiGate = RaceGate(), catalogGate = RaceGate()
            let donePNG = cutoutPNG(0xA1)
            let aiQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: donePNG, dominantPresetColor: nil), gate: aiGate, recorder: aiCall))
            let catalogQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .fallback, gate: catalogGate, recorder: catalogCall))
            aiQueue.enqueue(itemId: "dedupe")
            catalogQueue.enqueue(itemId: "dedupe")
            await waitUntil("ai started") { await aiCall.count() == 1 }
            try? await Task.sleep(nanoseconds: 20_000_000)
            let catalogCalls = await catalogCall.count()
            expect(catalogCalls == 0, "dedupe: catalog queue did not start engine")
            expect(aiQueue.activeCount == 1 && catalogQueue.activeCount == 0, "dedupe activeCount")
            await aiGate.release()
            await waitUntil("done") { box.store.item(id: "dedupe")?.cutoutStatus == "done" }
            let saved = box.store.item(id: "dedupe")!
            expect(saved.cutoutImagePath == "Media/cutouts/dedupe.png", "done path")
            expect(data(box.media, "Media/cutouts/dedupe.png") == donePNG, "done bytes")
            let postCall = RaceRecorder()
            let postQueue = CutoutQueue(store: box.store, media: box.media, engine: ImmediateEngine(
                outcome: .fallback, recorder: postCall))
            postQueue.enqueue(itemId: "dedupe")
            try? await Task.sleep(nanoseconds: 20_000_000)
            let postCalls = await postCall.count()
            expect(postCalls == 0, "post-done enqueue does not start engine")
            expect(box.store.item(id: "dedupe")?.cutoutStatus == "done", "post-done stays done")
            expect(data(box.media, "Media/cutouts/dedupe.png") == donePNG, "post-done bytes unchanged")
            await catalogGate.release()
        }

        // 2. 先成功后失败：旧失败任务后完成不得覆盖已落库 done
        do {
            print("case2 success then old-fallback keeps done")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-s-f")
            let id = "race-s-f"
            let donePNG = cutoutPNG(0xB1)
            let doneGate = RaceGate(), failGate = RaceGate()
            let doneRec = RaceRecorder(), failRec = RaceRecorder()
            let doneQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: donePNG, dominantPresetColor: nil), gate: doneGate, recorder: doneRec),
                crossInstanceDedupe: false)
            let failQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .fallback, gate: failGate, recorder: failRec), crossInstanceDedupe: false)
            failQueue.enqueue(itemId: id) // token1 旧失败
            doneQueue.enqueue(itemId: id) // token2 新成功
            await waitUntil("done started") { await doneRec.count() == 1 }
            await waitUntil("fail started") { await failRec.count() == 1 }
            await doneGate.release()
            await waitUntil("done committed") { box.store.item(id: id)?.cutoutStatus == "done" }
            let path = box.store.item(id: id)?.cutoutImagePath ?? ""
            expect(data(box.media, path) == donePNG, "success png committed")
            await failGate.release()
            await waitUntil("fail finished") { failQueue.activeCount == 0 && doneQueue.activeCount == 0 }
            let final = box.store.item(id: id)!
            expect(final.cutoutStatus == "done", "late old fallback cannot downgrade done")
            expect(final.cutoutImagePath == path, "done path kept")
            expect(data(box.media, path) == donePNG, "done bytes kept")
        }

        // 3. 先失败后成功：fallback 落库后新任务 done 升级
        do {
            print("case3 fallback then success upgrades to done")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-f-s")
            let id = "race-f-s"
            let donePNG = cutoutPNG(0xC1)
            let failGate = RaceGate(), doneGate = RaceGate()
            let failRec = RaceRecorder(), doneRec = RaceRecorder()
            let failQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .fallback, gate: failGate, recorder: failRec))
            let doneQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: donePNG, dominantPresetColor: nil), gate: doneGate, recorder: doneRec))
            failQueue.enqueue(itemId: id)
            await waitUntil("fail started") { await failRec.count() == 1 }
            await failGate.release()
            await waitUntil("fallback committed") { box.store.item(id: id)?.cutoutStatus == "fallback" }
            expect(box.store.item(id: id)?.cutoutImagePath == nil, "fallback no path")
            expect(!box.media.exists("Media/cutouts/\(id).png"), "fallback no png")
            doneQueue.enqueue(itemId: id)
            await waitUntil("done started") { await doneRec.count() == 1 }
            await doneGate.release()
            await waitUntil("done committed") { box.store.item(id: id)?.cutoutStatus == "done" }
            expect(data(box.media, "Media/cutouts/\(id).png") == donePNG, "fallback upgraded to done")
        }

        // 4. 旧 done 不得覆盖新 done 的 PNG（新任务先完成）
        do {
            print("case4 older done cannot overwrite newer done PNG")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-old-new")
            let id = "race-old-new"
            let oldPNG = cutoutPNG(0xD1), newPNG = cutoutPNG(0xD2)
            let oldGate = RaceGate(), newGate = RaceGate()
            let oldRec = RaceRecorder(), newRec = RaceRecorder()
            let oldQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: oldPNG, dominantPresetColor: nil), gate: oldGate, recorder: oldRec),
                crossInstanceDedupe: false)
            let newQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec),
                crossInstanceDedupe: false)
            oldQueue.enqueue(itemId: id)
            newQueue.enqueue(itemId: id)
            await waitUntil("old started") { await oldRec.count() == 1 }
            await waitUntil("new started") { await newRec.count() == 1 }
            await newGate.release()
            await waitUntil("new committed") { box.store.item(id: id)?.cutoutStatus == "done" }
            await oldGate.release()
            await waitUntil("both finished") { oldQueue.activeCount == 0 && newQueue.activeCount == 0 }
            expect(data(box.media, "Media/cutouts/\(id).png") == newPNG, "newer PNG preserved")
        }

        // 5. 更新任务入队后，旧任务先完成也必须失效
        do {
            print("case5 newer enqueued wins even if older finishes first")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-old-first")
            let id = "race-old-first"
            let oldPNG = cutoutPNG(0xD3), newPNG = cutoutPNG(0xD4)
            let oldGate = RaceGate(), newGate = RaceGate()
            let oldRec = RaceRecorder(), newRec = RaceRecorder()
            let oldQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: oldPNG, dominantPresetColor: nil), gate: oldGate, recorder: oldRec),
                crossInstanceDedupe: false)
            let newQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec),
                crossInstanceDedupe: false)
            oldQueue.enqueue(itemId: id)
            newQueue.enqueue(itemId: id)
            await waitUntil("old started") { await oldRec.count() == 1 }
            await waitUntil("new started") { await newRec.count() == 1 }
            await oldGate.release()
            await waitUntil("old finished") { oldQueue.activeCount == 0 }
            expect(box.store.item(id: id)?.cutoutStatus == "pending", "old task ignored after newer enqueue")
            expect(!box.media.exists("Media/cutouts/\(id).png"), "old task wrote no png")
            await newGate.release()
            await waitUntil("new committed") { box.store.item(id: id)?.cutoutStatus == "done" }
            expect(data(box.media, "Media/cutouts/\(id).png") == newPNG, "new task result committed")
        }

        // 6. 删除期间旧任务不写回、不留孤儿；找回后重新入队完成
        do {
            print("case6 deleted item old task no orphan; restore completes")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-delete")
            let id = "race-delete"
            let oldGate = RaceGate(), oldRec = RaceRecorder()
            let oldQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: cutoutPNG(0xE1), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
            oldQueue.enqueue(itemId: id)
            await waitUntil("old started") { await oldRec.count() == 1 }
            try! box.store.deleteItems(ids: [id])
            await oldGate.release()
            await waitUntil("old finished") { oldQueue.activeCount == 0 }
            expect(box.store.item(id: id) == nil, "deleted item not written back")
            let snap = try! box.store.trashItems().first { $0.id == id }!
            expect(snap.cutoutStatus == "pending" && snap.cutoutImagePath == nil, "trash snapshot unchanged")
            expect(!box.media.exists("Media/cutouts/\(id).png"), "no orphan png")
            let restored = try! box.store.restoreTrashItem(id: id)
            expect(restored.cutoutStatus == "pending", "restored pending")
            let newPNG = cutoutPNG(0xE2)
            let queue = CutoutQueue(store: box.store, media: box.media, engine: ImmediateEngine(
                outcome: .done(pngData: newPNG, dominantPresetColor: nil), recorder: RaceRecorder()))
            queue.enqueue(itemId: id)
            await waitUntil("restored done") { box.store.item(id: id)?.cutoutStatus == "done" }
            expect(data(box.media, "Media/cutouts/\(id).png") == newPNG, "restore re-enqueue done")
        }

        // 7. 找回时同图在途：跨实例去重，旧任务在找回后完成
        do {
            print("case7 restore while old task in flight deduplicates and completes")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-restore")
            let id = "race-restore"
            let oldPNG = cutoutPNG(0xF1)
            let oldGate = RaceGate(), oldRec = RaceRecorder()
            let aiQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: oldPNG, dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
            let catGate = RaceGate(), catRec = RaceRecorder()
            let catQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .fallback, gate: catGate, recorder: catRec))
            aiQueue.enqueue(itemId: id)
            await waitUntil("ai started") { await oldRec.count() == 1 }
            try! box.store.deleteItems(ids: [id])
            let restored = try! box.store.restoreTrashItem(id: id)
            expect(restored.cutoutStatus == "pending", "restored pending")
            catQueue.enqueue(itemId: id)
            try? await Task.sleep(nanoseconds: 20_000_000)
            let catCalls = await catRec.count()
            expect(catCalls == 0 && catQueue.activeCount == 0, "restore enqueue deduped")
            await oldGate.release()
            await waitUntil("old completes after restore") { box.store.item(id: id)?.cutoutStatus == "done" }
            expect(data(box.media, "Media/cutouts/\(id).png") == oldPNG, "old task result valid for restored same image")
            await catGate.release()
        }

        // 8. 找回的 done 快照不被旧任务（done/fallback）覆盖
        for (marker, outcomeName) in [(UInt8(0x11), "done"), (UInt8(0x12), "fallback")] {
            print("case8 restored done snapshot not overwritten by old \(outcomeName)")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-restore-done-\(outcomeName)")
            let id = "race-restore-done-\(outcomeName)"
            let gate = RaceGate(), rec = RaceRecorder()
            let outcome: CutoutOutcome = outcomeName == "done"
                ? .done(pngData: cutoutPNG(marker), dominantPresetColor: nil)
                : .fallback
            let queue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: outcome, gate: gate, recorder: rec))
            queue.enqueue(itemId: id)
            await waitUntil("old started") { await rec.count() == 1 }
            let existingPNG = cutoutPNG(0x22)
            let existing = try! box.media.saveCutout(id: id, png: existingPNG)
            try! box.store.setCutout(id: id, cutoutImagePath: existing, status: "done")
            try! box.store.deleteItems(ids: [id])
            let restored = try! box.store.restoreTrashItem(id: id)
            expect(restored.cutoutStatus == "done" && restored.cutoutImagePath == existing, "restored done snapshot")
            await gate.release()
            await waitUntil("old finished") { queue.activeCount == 0 }
            let final = box.store.item(id: id)!
            expect(final.cutoutStatus == "done" && final.cutoutImagePath == existing, "restored done kept")
            expect(data(box.media, existing) == existingPNG, "restored png bytes kept")
        }

        // 9. 找回后新任务存在时，旧任务不得回写
        do {
            print("case9 old task stale after restore starts newer task")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-restore-newer")
            let id = "race-restore-newer"
            let oldGate = RaceGate(), oldRec = RaceRecorder()
            let oldQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: cutoutPNG(0x31), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
            let newGate = RaceGate(), newRec = RaceRecorder()
            let newQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .fallback, gate: newGate, recorder: newRec), crossInstanceDedupe: false)
            oldQueue.enqueue(itemId: id)
            await waitUntil("old started") { await oldRec.count() == 1 }
            try! box.store.deleteItems(ids: [id])
            _ = try! box.store.restoreTrashItem(id: id)
            newQueue.enqueue(itemId: id)
            await waitUntil("new started") { await newRec.count() == 1 }
            await newGate.release()
            await waitUntil("new fallback committed") { box.store.item(id: id)?.cutoutStatus == "fallback" }
            await oldGate.release()
            await waitUntil("both finished") { oldQueue.activeCount == 0 && newQueue.activeCount == 0 }
            let final = box.store.item(id: id)!
            expect(final.cutoutStatus == "fallback", "old success cannot override newer restore task")
            expect(!box.media.exists("Media/cutouts/\(id).png"), "old task wrote no png")
        }

        // 10. 同 id 重建（新图）：旧任务不得写回新项/覆盖新 PNG（两种完成顺序）
        for oldFirst in [false, true] {
            print("case10 recreated same-id item ignores old task (oldFirst=\(oldFirst))")
            CutoutQueue.resetSharedStateForTesting()
            let box = try! sandbox("race-recreate-\(oldFirst)")
            let id = "race-recreate-\(oldFirst)"
            let oldGate = RaceGate(), oldRec = RaceRecorder()
            let oldQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: cutoutPNG(0x41), dominantPresetColor: nil), gate: oldGate, recorder: oldRec))
            oldQueue.enqueue(itemId: id)
            await waitUntil("old started") { await oldRec.count() == 1 }
            try! box.store.deleteItems(ids: [id])
            try? await Task.sleep(nanoseconds: 10_000_000)
            _ = try! insertItem(store: box.store, media: box.media, id: id, styleType: "衬衫",
                                original: "Media/originals/\(id)-new.jpg",
                                preview: "Media/previews/\(id)-new.jpg",
                                thumb: "Media/thumbs/\(id)-new.jpg")
            let newGate = RaceGate(), newRec = RaceRecorder()
            let newPNG = cutoutPNG(0x42)
            let newQueue = CutoutQueue(store: box.store, media: box.media, engine: GatedEngine(
                outcome: .done(pngData: newPNG, dominantPresetColor: nil), gate: newGate, recorder: newRec))
            newQueue.enqueue(itemId: id)
            await waitUntil("new started") { await newRec.count() == 1 }
            if oldFirst {
                await oldGate.release()
                await waitUntil("old finished") { oldQueue.activeCount == 0 }
                let mid = box.store.item(id: id)!
                expect(mid.cutoutStatus == "pending" && mid.cutoutImagePath == nil, "old task dropped before new done")
                expect(!box.media.exists("Media/cutouts/\(id).png"), "old task wrote no png for new item")
                await newGate.release()
                await waitUntil("new done") { box.store.item(id: id)?.cutoutStatus == "done" }
            } else {
                await newGate.release()
                await waitUntil("new done") { box.store.item(id: id)?.cutoutStatus == "done" }
                expect(data(box.media, "Media/cutouts/\(id).png") == newPNG, "new png committed")
                await oldGate.release()
                await waitUntil("old finished") { oldQueue.activeCount == 0 }
            }
            let final = box.store.item(id: id)!
            expect(final.styleType == "衬衫", "new item intact")
            expect(final.cutoutStatus == "done" && final.cutoutImagePath == "Media/cutouts/\(id).png", "new item done")
            expect(data(box.media, "Media/cutouts/\(id).png") == newPNG, "old task did not overwrite new png")
        }

        // 11. 跨库同 id 隔离（AppStore 单例库 vs 测试库）
        do {
            print("case11 cross-store same id isolated")
            CutoutQueue.resetSharedStateForTesting()
            let boxA = try! sandbox("shared-id")
            let boxB = try! sandbox("shared-id")
            let pngA = cutoutPNG(0xA1), pngB = cutoutPNG(0xB1)
            let gateA = RaceGate(), gateB = RaceGate()
            let recA = RaceRecorder(), recB = RaceRecorder()
            let queueA = CutoutQueue(store: boxA.store, media: boxA.media, engine: GatedEngine(
                outcome: .done(pngData: pngA, dominantPresetColor: nil), gate: gateA, recorder: recA))
            let queueB = CutoutQueue(store: boxB.store, media: boxB.media, engine: GatedEngine(
                outcome: .done(pngData: pngB, dominantPresetColor: nil), gate: gateB, recorder: recB))
            queueA.enqueue(itemId: "shared-id")
            queueB.enqueue(itemId: "shared-id")
            await waitUntil("A started") { await recA.count() == 1 }
            await waitUntil("B started") { await recB.count() == 1 }
            await gateA.release()
            await gateB.release()
            await waitUntil("A done") { boxA.store.item(id: "shared-id")?.cutoutStatus == "done" }
            await waitUntil("B done") { boxB.store.item(id: "shared-id")?.cutoutStatus == "done" }
            expect(data(boxA.media, "Media/cutouts/shared-id.png") == pngA, "store A got its own png")
            expect(data(boxB.media, "Media/cutouts/shared-id.png") == pngB, "store B got its own png")
            expect(boxA.media.root != boxB.media.root, "separate media roots")
        }
    }
}
