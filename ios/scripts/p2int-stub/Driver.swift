import Foundation

struct FakeVision: VisionService {
    static let single = RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", layers: ["inner"])
    static let look = RecognizedLook(season: nil, slots: [
        RecognizedSlot(layer: "outer", styleType: "大衣", fit: "宽松", colorName: "黑色", colorHex: "#26262a"),
        RecognizedSlot(layer: "inner", styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7")
    ])
    static let multi: [RecognizedPiece] = [
        RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "宽松", colorName: "黑色", colorHex: "#26262a", bbox: [0.05, 0.05, 0.3, 0.4]),
        RecognizedPiece(layers: ["inner"], styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.3, 0.4]),
        RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "常规", colorName: "牛仔蓝", colorHex: "#5f82aa", bbox: [0.65, 0.05, 0.3, 0.4])
    ]
    var kind: ClassifyKind = .look
    var singleResult: RecognizedGarment? = FakeVision.single
    var lookResult: RecognizedLook? = FakeVision.look
    var multiResult: [RecognizedPiece]? = FakeVision.multi
    var classifyDelay: Duration = .zero
    var singleDelay: Duration = .zero
    var multiDelay: Duration = .zero
    var lookDelay: Duration = .zero
    func classify(imageData: Data) async -> ClassifyKind { try? await Task.sleep(for: classifyDelay); return kind }
    func recognizeSingle(imageData: Data) async -> RecognizedGarment? { try? await Task.sleep(for: singleDelay); return singleResult }
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? { try? await Task.sleep(for: multiDelay); return multiResult }
    func recognizeLook(imageData: Data) async -> RecognizedLook? { try? await Task.sleep(for: lookDelay); return lookResult }
}

var failures = [String]()
func expect(_ condition: Bool, _ message: String) {
    if condition { print("  PASS: \(message)") } else { print("  FAIL: \(message)"); failures.append(message) }
}

@MainActor
func makeStore(_ name: String) throws -> LocalStore {
    let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".p2int-stub-tmp/data", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let root = base.appendingPathComponent("ootd-p2int-stub-" + name + "-" + UUID().uuidString)
    let media = MediaStore(root: root)
    try media.prepare()
    let store = LocalStore(media: media)
    store.settings = LocalSettings(season: "winter", aiReadEnabled: true, aiWriteEnabled: true)
    return store
}

@MainActor
func mediaFiles(_ store: LocalStore) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: store.media.mediaRoot.path).sorted()
}

@MainActor
func resetProvider() {
    AIServiceProvider.callBudget = .seconds(12)
    AIServiceProvider.totalBudget = .seconds(25)
    AIServiceProvider.vision = { _ in nil }
    AIServiceProvider.enqueued = []
}

@MainActor
func setup(_ vision: FakeVision) -> (LocalStore, Data) {
    resetProvider()
    let store = try! makeStore("case")
    AIServiceProvider.vision = { _ in vision }
    let data = Data([0xff, 0xd8, 0xff, 0xe0, 0x01, 0x02, 0x03])
    return (store, data)
}

func code(_ error: Error) -> String {
    if let failure = error as? AIFailure { return failure.code }
    return "OTHER:\(error)"
}

@main
struct Driver {
    static func main() async {
        await runAll()
        if failures.isEmpty {
            print("ALL STUB CASES PASSED")
        } else {
            print("FAILURES(\(failures.count)): \(failures)")
            exit(1)
        }
    }

    @MainActor
    static func runAll() async {
        // 1. 缺省 classify=.multi → recognizeMulti 3 件 → 实存 3 件
        do {
            print("case1 default multi")
            let (store, data) = setup(FakeVision(kind: .multi))
            let service = AIService(store: store, settings: store.settings)
            let (payload, message) = try! await service.saveWardrobeItem(data, split: nil, fit: nil, layer: nil)
            expect(payload["count"] as? Int == 3, "default multi count=3")
            expect((payload["items"] as? [AIObject])?.count == 3, "default multi items=3")
            expect(store.items.count == 3, "default multi persisted 3")
            expect(message == "已存进衣橱 · 3 件", "dialog count")
            expect(store.items.allSatisfy { !$0.layers.isEmpty && $0.layers.allSatisfy { EngineLayers.all.contains($0) } }, "layers in 7 layers")
            let files = try! mediaFiles(store)
            expect(files.filter { $0.hasPrefix("originals/") }.count == 3, "3 originals finalized")
            expect(files.filter { $0.hasPrefix("previews/") }.count == 3, "3 previews finalized")
            expect(files.filter { $0.hasPrefix("thumbs/") }.count == 3, "3 thumbs finalized")
            expect(!files.contains { $0.contains("/tmp/") && $0 != "tmp" }, "scratch tmp cleaned")
            expect(AIServiceProvider.enqueued.count == 3, "cutout enqueued 3")
        } catch { expect(false, "case1 threw \(error)") }

        // 2. 显式 split=true 忽略 layer/fit，存 3 件
        do {
            print("case2 explicit split")
            let (store, data) = setup(FakeVision())
            let service = AIService(store: store, settings: store.settings)
            let (payload, _) = try! await service.saveWardrobeItem(data, split: true, fit: "覆盖", layer: "shoes")
            expect(payload["count"] as? Int == 3, "explicit split count=3")
            expect(store.items.count == 3, "explicit split persisted 3")
            expect(store.items.allSatisfy { $0.fit != "覆盖" }, "explicit split ignores fit")
            expect(store.items.allSatisfy { $0.layers != ["shoes"] }, "explicit split ignores layer")
        } catch { expect(false, "case2 threw \(error)") }

        // 3. split=false 单件 + layer/fit 覆盖
        do {
            print("case3 single override")
            let (store, data) = setup(FakeVision())
            let service = AIService(store: store, settings: store.settings)
            let (payload, _) = try! await service.saveWardrobeItem(data, split: false, fit: "覆盖", layer: "shoes")
            expect(payload["count"] as? Int == 1, "single count=1")
            expect(store.items.count == 1, "single persisted 1")
            let item = store.items[0]
            expect(item.layers == ["shoes"] && item.fit == "覆盖", "single override layers/fit")
            expect(item.cutoutStatus == "pending", "single cutout pending")
            expect(try! mediaFiles(store).filter { $0.hasPrefix("originals/") }.count == 1, "single 1 original")
        } catch { expect(false, "case3 threw \(error)") }

        // 4. classify=unknown → fallback single 1 件
        do {
            print("case4 classify unknown fallback")
            let (store, data) = setup(FakeVision(kind: .unknown))
            let service = AIService(store: store, settings: store.settings)
            let (payload, _) = try! await service.saveWardrobeItem(data, split: nil, fit: nil, layer: nil)
            expect(payload["count"] as? Int == 1, "unknown fallback count=1")
            expect((payload["items"] as? [AIObject])?.first?["styleType"] as? String == "衬衫", "unknown fallback used recognizeSingle")
        } catch { expect(false, "case4 threw \(error)") }

        // 5. classify 超时 → 剩余总预算内 fallback single 1 件
        do {
            print("case5 classify timeout fallback within remaining budget")
            let (store, data) = setup(FakeVision(kind: .multi, classifyDelay: .seconds(1)))
            AIServiceProvider.callBudget = .milliseconds(60)
            let service = AIService(store: store, settings: store.settings)
            let started = ContinuousClock.now
            let (payload, _) = try! await service.saveWardrobeItem(data, split: nil, fit: nil, layer: nil)
            let elapsed = ContinuousClock.now - started
            expect(payload["count"] as? Int == 1, "classify timeout fallback count=1")
            expect((payload["items"] as? [AIObject])?.first?["styleType"] as? String == "衬衫", "classify timeout fallback single")
            expect(elapsed < .seconds(1), "classify timeout fallback did not wait full delay (\(elapsed))")
            resetProvider()
        } catch { expect(false, "case5 threw \(error)") }

        // 6. classify 耗尽总预算 → fallback single 立即 timeout → vision_failed，无落盘
        do {
            print("case6 total budget consumed by classify")
            let (store, data) = setup(FakeVision(kind: .multi, classifyDelay: .seconds(1), singleDelay: .milliseconds(500)))
            AIServiceProvider.totalBudget = .milliseconds(60)
            let service = AIService(store: store, settings: store.settings)
            let filesBefore = try! mediaFiles(store)
            do {
                _ = try await service.saveWardrobeItem(data, split: nil, fit: nil, layer: nil)
                expect(false, "case6 should throw timeout")
            } catch {
                expect(code(error) == "vision_failed", "case6 code vision_failed")
                expect((error as? AIFailure)?.message == "识别超时", "case6 message 识别超时")
            }
            expect(store.items.isEmpty, "case6 no item persisted")
            expect(try! mediaFiles(store) == filesBefore, "case6 no temp/media residue")
            resetProvider()
        } catch { expect(false, "case6 threw \(error)") }

        // 7. 识别失败 / 总超时清理
        do {
            print("case7 recognition failure and total timeout cleanup")
            let (store, data) = setup(FakeVision())
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            AIServiceProvider.vision = { _ in FakeVision(multiResult: nil) }
            do { _ = try await service.saveWardrobeItem(data, split: true, fit: nil, layer: nil); expect(false, "multi nil should fail") }
            catch { expect(code(error) == "vision_failed", "multi nil vision_failed") }
            AIServiceProvider.vision = { _ in FakeVision(singleResult: nil) }
            do { _ = try await service.saveWardrobeItem(data, split: false, fit: nil, layer: nil); expect(false, "single nil should fail") }
            catch { expect(code(error) == "vision_failed", "single nil vision_failed") }
            AIServiceProvider.vision = { _ in FakeVision(kind: .multi, multiResult: []) }
            do { _ = try await service.saveWardrobeItem(data, split: nil, fit: nil, layer: nil); expect(false, "multi empty should fail") }
            catch { expect(code(error) == "vision_failed", "multi empty vision_failed") }
            AIServiceProvider.vision = { _ in FakeVision(multiDelay: .seconds(1)) }
            AIServiceProvider.totalBudget = .milliseconds(20)
            do { _ = try await service.saveWardrobeItem(data, split: true, fit: nil, layer: nil); expect(false, "total timeout should fail") }
            catch {
                expect(code(error) == "vision_failed", "total timeout vision_failed")
                expect((error as? AIFailure)?.message == "识别超时", "total timeout message")
            }
            expect(store.items.isEmpty, "failures persisted nothing")
            expect(try! mediaFiles(store) == before, "failures left no temp/media files")
            resetProvider()
        } catch { expect(false, "case7 threw \(error)") }

        // 8. 部分失败 skipped 原因
        do {
            print("case8 partial skipped reasons")
            let (store, data) = setup(FakeVision(multiResult: [
                RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "宽松", colorName: "黑色", colorHex: "#26262a", bbox: [0.05, 0.05, 0.3, 0.4]),
                RecognizedPiece(layers: ["inner"], styleType: "", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.3, 0.4]),
                RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "常规", colorName: "牛仔蓝", colorHex: "#5f82aa", bbox: [])
            ]))
            let service = AIService(store: store, settings: store.settings)
            let (payload, _) = try! await service.saveWardrobeItem(data, split: true, fit: nil, layer: nil)
            let skipped = (payload["skipped"] as? [[String: String]])?.compactMap { $0["reason"] }
            expect(payload["count"] as? Int == 1, "partial count=1")
            expect(skipped == ["invalid_garment", "crop_failed"], "partial skipped reasons: \(String(describing: skipped))")
            expect(store.items.count == 1, "partial persisted 1")
        } catch { expect(false, "case8 threw \(error)") }

        // 9. 全部 skipped → vision_failed，无落盘
        do {
            print("case9 all skipped")
            let (store, data) = setup(FakeVision(multiResult: [
                RecognizedPiece(layers: ["inner"], styleType: "", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.3, 0.4])
            ]))
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            do { _ = try await service.saveWardrobeItem(data, split: true, fit: nil, layer: nil); expect(false, "all skipped should fail") }
            catch { expect(code(error) == "vision_failed", "all skipped vision_failed") }
            expect(store.items.isEmpty, "all skipped persisted nothing")
            expect(try! mediaFiles(store) == before, "all skipped no residue")
        } catch { expect(false, "case9 threw \(error)") }

        // 10. deliver 失败（finalize 后 insertItem 抛错）→ 回收新增媒体文件
        do {
            print("case10 deliver failure cleans finalized media")
            let (store, data) = setup(FakeVision(singleResult: RecognizedGarment(styleType: "失败", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", layers: ["inner"])))
            store.failInsertStyleType = "失败"
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            do { _ = try await service.saveWardrobeItem(data, split: false, fit: nil, layer: nil); expect(false, "deliver failure should throw") }
            catch { expect(code(error) == "storage_failed", "deliver failure storage_failed (got \(code(error)))") }
            expect(store.items.isEmpty, "deliver failure no item")
            expect(try! mediaFiles(store) == before, "deliver failure removed finalized files")
        } catch { expect(false, "case10 threw \(error)") }

        // 11. 写开关关闭（body 内复检）→ write_disabled，无落盘
        do {
            print("case11 write disabled")
            let (store, data) = setup(FakeVision())
            store.settings.aiWriteEnabled = false
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            do { _ = try await service.saveInspiration(data, season: nil); expect(false, "write disabled should throw") }
            catch { expect(code(error) == "write_disabled", "write disabled code") }
            do { _ = try await service.saveWardrobeItem(data, split: false, fit: nil, layer: nil); expect(false, "write disabled add should throw") }
            catch { expect(code(error) == "write_disabled", "write disabled add code") }
            expect(try! mediaFiles(store) == before, "write disabled no residue")
        } catch { expect(false, "case11 threw \(error)") }

        // 12. 非法 layer → invalid_parameter，不碰媒体
        do {
            print("case12 invalid layer")
            let (store, data) = setup(FakeVision())
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            do { _ = try await service.saveWardrobeItem(data, split: false, fit: nil, layer: "hat"); expect(false, "invalid layer should fail") }
            catch { expect(code(error) == "invalid_parameter", "invalid layer code") }
            expect(try! mediaFiles(store) == before, "invalid layer no residue")
        } catch { expect(false, "case12 threw \(error)") }

        // 13. 无 vision → vision_failed，不碰媒体
        do {
            print("case13 no vision")
            let (store, data) = setup(FakeVision())
            AIServiceProvider.vision = { _ in nil }
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            do { _ = try await service.saveWardrobeItem(data, split: false, fit: nil, layer: nil); expect(false, "no vision should fail") }
            catch { expect(code(error) == "vision_failed", "no vision code") }
            expect(try! mediaFiles(store) == before, "no vision no residue")
            resetProvider()
        } catch { expect(false, "case13 threw \(error)") }

        // 14. saveInspiration 成功：look + slots 摘要 + 3 档落盘
        do {
            print("case14 save inspiration look")
            let (store, data) = setup(FakeVision(kind: .look))
            let service = AIService(store: store, settings: store.settings)
            let (payload, message) = try! await service.saveInspiration(data, season: nil)
            expect(payload["lookId"] as? String != nil, "lookId returned")
            let slots = payload["slots"] as? [[String: String]]
            expect(slots?.count == 2, "slots summary count=2")
            expect(slots?.first?["layer"] == "outer" && slots?.first?["styleType"] == "大衣" && slots?.first?["colorName"] == "黑色", "slot summary fields")
            expect(store.looks.count == 1 && store.looks[0].season == "winter", "look persisted with default season")
            expect(message == "已存为灵感 · 2 件单品", "look dialog")
            expect(try! mediaFiles(store).filter { $0.hasPrefix("originals/") }.count == 1, "look 1 original")
        } catch { expect(false, "case14 threw \(error)") }

        // 15. saveInspiration 识别失败/超时 → vision_failed，无落盘
        do {
            print("case15 save inspiration failure/timeout")
            let (store, data) = setup(FakeVision(lookResult: nil))
            let service = AIService(store: store, settings: store.settings)
            let before = try! mediaFiles(store)
            do { _ = try await service.saveInspiration(data, season: nil); expect(false, "nil look should fail") }
            catch { expect(code(error) == "vision_failed", "nil look vision_failed") }
            AIServiceProvider.vision = { _ in FakeVision(lookResult: RecognizedLook(season: nil, slots: [])) }
            do { _ = try await service.saveInspiration(data, season: nil); expect(false, "empty slots should fail") }
            catch { expect(code(error) == "vision_failed", "empty slots vision_failed") }
            AIServiceProvider.vision = { _ in FakeVision(lookDelay: .seconds(1)) }
            AIServiceProvider.callBudget = .milliseconds(30)
            do { _ = try await service.saveInspiration(data, season: nil); expect(false, "look timeout should fail") }
            catch {
                expect(code(error) == "vision_failed", "look timeout vision_failed")
                expect((error as? AIFailure)?.message == "识别超时", "look timeout message")
            }
            expect(store.looks.isEmpty, "look failures persisted nothing")
            expect(try! mediaFiles(store) == before, "look failures no residue")
            resetProvider()
        } catch { expect(false, "case15 threw \(error)") }

        // 16. P3 二审：多件 insert 存储错误 → 整批回滚 + storage_failed（不是 skipped/成功）
        do {
            print("case16 multi insert fault rolls back and maps storage_failed")
            let (store, data) = setup(FakeVision(multiResult: [
                RecognizedPiece(layers: ["outer"], styleType: "大衣", fit: "宽松", colorName: "黑色", colorHex: "#26262a", bbox: [0.05, 0.05, 0.3, 0.4]),
                RecognizedPiece(layers: ["inner"], styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", bbox: [0.35, 0.05, 0.3, 0.4]),
                RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "常规", colorName: "牛仔蓝", colorHex: "#5f82aa", bbox: [0.65, 0.05, 0.3, 0.4])
            ]))
            let before = try! mediaFiles(store)
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .insert, index: 1)
            let service = AIService(store: store, settings: store.settings)
            do {
                _ = try await service.saveWardrobeItem(data, split: true, fit: nil, layer: nil)
                expect(false, "case16 should throw")
            } catch {
                expect(code(error) == "storage_failed", "case16 code storage_failed (got \(code(error)))")
            }
            AICaptureTestHooks.fault = nil
            expect(store.items.isEmpty, "case16 rolled back all pieces")
            expect(try! mediaFiles(store) == before, "case16 media rolled back (no residue)")
            expect(AIServiceProvider.enqueued.isEmpty, "case16 no cutout enqueued")
        }

        // 17. P3 二审：多件 stage 存储错误（前两件已插入）→ 整批回滚
        do {
            print("case17 multi stage fault rolls back previously inserted pieces")
            let (store, data) = setup(FakeVision())
            let before = try! mediaFiles(store)
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .stage, index: 2)
            let service = AIService(store: store, settings: store.settings)
            do {
                _ = try await service.saveWardrobeItem(data, split: true, fit: nil, layer: nil)
                expect(false, "case17 should throw")
            } catch {
                expect(code(error) == "storage_failed", "case17 code storage_failed (got \(code(error)))")
            }
            AICaptureTestHooks.fault = nil
            expect(store.items.isEmpty, "case17 rolled back inserted rows")
            expect(try! mediaFiles(store) == before, "case17 media rolled back")
        }

        // 18. P3 二审：单件 insert 存储错误 → storage_failed + 回滚
        do {
            print("case18 single insert fault rolls back and maps storage_failed")
            let (store, data) = setup(FakeVision())
            let before = try! mediaFiles(store)
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .insert, index: 0)
            let service = AIService(store: store, settings: store.settings)
            do {
                _ = try await service.saveWardrobeItem(data, split: false, fit: nil, layer: nil)
                expect(false, "case18 should throw")
            } catch {
                expect(code(error) == "storage_failed", "case18 code storage_failed (got \(code(error)))")
            }
            AICaptureTestHooks.fault = nil
            expect(store.items.isEmpty, "case18 no item")
            expect(try! mediaFiles(store) == before, "case18 media rolled back")
        }

        // 19. P3 二审：存为灵感 insert 存储错误 → storage_failed + 回滚
        do {
            print("case19 look insert fault rolls back and maps storage_failed")
            let (store, data) = setup(FakeVision())
            let before = try! mediaFiles(store)
            AICaptureTestHooks.fault = CaptureService.FaultInjection(step: .insert, index: 0)
            let service = AIService(store: store, settings: store.settings)
            do {
                _ = try await service.saveInspiration(data, season: nil)
                expect(false, "case19 should throw")
            } catch {
                expect(code(error) == "storage_failed", "case19 code storage_failed (got \(code(error)))")
            }
            AICaptureTestHooks.fault = nil
            expect(store.looks.isEmpty, "case19 no look")
            expect(try! mediaFiles(store) == before, "case19 media rolled back")
        }
    }
}
