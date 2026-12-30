import XCTest
import UIKit
@testable import OOTD

final class V24QualityTests: XCTestCase {
    func testLookEditDirtyTracksEditsAndReverts() {
        var draft = LookEditState(season: "summer", slots: [.blank])
        XCTAssertFalse(draft.isDirty)
        draft.season = "winter"
        XCTAssertTrue(draft.isDirty)
        draft.season = "summer"
        XCTAssertFalse(draft.isDirty)
        draft.slots[0].style_type = "夹克"
        XCTAssertTrue(draft.isDirty)
        draft.slots[0] = .blank
        XCTAssertFalse(draft.isDirty)
        draft.slots.append(.blank)
        XCTAssertTrue(draft.isDirty)
        draft.slots.removeLast()
        XCTAssertFalse(draft.isDirty)
    }

    func testOnlyOtherManualChoicesDisableCandidates() {
        func slot(_ id: String, _ choice: SlotOverride) -> EngineSlot {
            EngineSlot(id: id, lookId: "look", layer: "inner", styleType: "衬衫",
                       colorName: "黑色", colorHex: "#26262a", override: choice)
        }
        let slots = [slot("a", .manual("first")), slot("b", .manual("second")), slot("c", .auto)]
        let blocked = Candidate.manualIDs(in: slots, excluding: "a")
        XCTAssertEqual(blocked, ["second"])
        XCTAssertEqual(Candidate.manualIDs(in: slots, excluding: "c"), ["first", "second"])
        let automatic = Candidate(id: "third", occupied: true, manuallySpecified: blocked.contains("third"))
        XCTAssertTrue(automatic.occupied)
        XCTAssertFalse(automatic.isDisabled)
        XCTAssertTrue(Candidate(id: "second", occupied: true, manuallySpecified: true).isDisabled)
    }

    func testSavedLookSeasonsArePerBatchOrderedAndLocalized() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppLanguage.preferenceKey)
        defer { defaults.set(previous, forKey: AppLanguage.preferenceKey) }
        defaults.set("zh-Hans", forKey: AppLanguage.preferenceKey)
        var batch = SavedLookSeasons()
        batch.insert("winter")
        XCTAssertEqual(batch.message(current: "winter"), "已存为灵感")
        XCTAssertEqual(batch.message(current: "summer"), "已存为灵感 · 冬")
        batch.insert("spring_autumn")
        batch.insert("winter")
        XCTAssertEqual(batch.message(current: "winter"), "已存为灵感 · 春秋、冬")
        batch.insert("summer")
        XCTAssertEqual(batch.message(current: "summer"), "已存为灵感 · 夏、春秋、冬")
        defaults.set("en", forKey: AppLanguage.preferenceKey)
        XCTAssertEqual(batch.message(current: "summer"), "Saved as a look · Summer, Spring/Fall, Winter")
        var next = SavedLookSeasons()
        next.insert("summer")
        XCTAssertEqual(next.message(current: "summer"), "Saved to look library")
    }

    func testEveryPresetColorHasEnglishCopyAndResourceKeysMatch() throws {
        func table(_ language: String) throws -> [String: String] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: "AppText", withExtension: "strings",
                                                    subdirectory: nil, localization: language))
            return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        let chinese = try table("zh-Hans")
        let english = try table("en")
        XCTAssertEqual(Set(chinese.keys), Set(english.keys))
        XCTAssertEqual(chinese["backup.dataChanged"], "数据刚有变化，请重试")
        XCTAssertEqual(english["backup.dataChanged"], "Your data just changed. Try again")
        for entry in ColorEngine.palette.sorted(by: { $0.key < $1.key }) {
            let translation = try XCTUnwrap(english[entry.0], entry.0)
            XCTAssertNotEqual(translation, entry.0)
        }
    }

    func testCountCopyHandlesZeroOneAndMany() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppLanguage.preferenceKey)
        defer { defaults.set(previous, forKey: AppLanguage.preferenceKey) }
        defaults.set("en", forKey: AppLanguage.preferenceKey)
        XCTAssertEqual(AppLanguage.text("放进衣橱 %@ 件", "0"), "Save 0 items to wardrobe")
        XCTAssertEqual(AppLanguage.text("放进衣橱 %@ 件", "1"), "Save 1 item to wardrobe")
        XCTAssertEqual(AppLanguage.text("放进衣橱 %@ 件", "2"), "Save 2 items to wardrobe")
        XCTAssertEqual(AppLanguage.text("%@ 套", "0"), "0 looks")
        XCTAssertEqual(AppLanguage.text("%@ 套", "1"), "1 look")
        XCTAssertEqual(AppLanguage.text("%@ 套", "2"), "2 looks")
        XCTAssertEqual(AppLanguage.text("up.count", "0"), "0 items")
        XCTAssertEqual(AppLanguage.text("up.count", "1"), "1 item")
        XCTAssertEqual(AppLanguage.text("up.count", "2"), "2 items")
        XCTAssertEqual(AppLanguage.text("存为灵感"), "Save look")
        XCTAssertEqual(AppLanguage.text("dup.save.look", "1"), "Save 1 look")
        XCTAssertEqual(AppLanguage.text("dup.save.look", "2"), "Save 2 looks")
        XCTAssertEqual(AppLanguage.text("up.other", "1"), "Save the other one")
        XCTAssertEqual(AppLanguage.text("up.other", "2"), "Save the other 2")
        XCTAssertEqual(AppLanguage.lookReminder(failed: 1, loadFailed: 2, unfinished: 3),
                       "1 not recognized, 2 didn't load, 3 not finished")
        XCTAssertEqual(AppLanguage.lookReminder(failed: 0, loadFailed: 1, unfinished: 0), "1 didn't load")
        XCTAssertEqual(AppLanguage.text("先存其余 %@ 件", "1"), "Save the other 1 item")
        defaults.set("zh-Hans", forKey: AppLanguage.preferenceKey)
        XCTAssertEqual(AppLanguage.text("up.other", "1"), "先存其余 1 张")
        XCTAssertEqual(AppLanguage.lookReminder(failed: 1, loadFailed: 2, unfinished: 3),
                       "还有 1 张识别失败，2 张载入失败，3 张没填完")
    }

    @MainActor
    func testSamePhotoBatchAndPreviouslySavedExclusions() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try image(in: folder, name: "original", color: .red)
        let different = try image(in: folder, name: "different", color: .blue)
        let first = UUID(), second = UUID()
        func candidate(_ key: String, _ source: UUID, _ url: URL, exclude: Set<URL> = []) -> SamePhotoCheck.Candidate {
            .init(key: key, source: source, thumbnail: url, preview: url, excludedExisting: exclude)
        }
        let matches = await SamePhotoCheck.scan([
            candidate("first", first, original),
            candidate("same-shot", first, original),
            candidate("another-shot", second, original),
            candidate("different", second, different)
        ], crops: [:], against: [])
        XCTAssertFalse(matches.timedOut)
        XCTAssertNil(matches.matches["same-shot"])
        XCTAssertEqual(matches.matches["another-shot"]?.first?.priorKey, "first")
        XCTAssertNil(matches.matches["different"])
        let later = await SamePhotoCheck.scan([
            candidate("remaining-piece", first, original, exclude: [original]),
            candidate("new-session", second, original)
        ], crops: [:], against: [original])
        XCTAssertNil(later.matches["remaining-piece"])
        XCTAssertEqual(later.matches["new-session"]?.first?.reference, original)
    }

    @MainActor
    func testBlackBorderAddsMatchingFingerprint() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = try image(in: folder, name: "plain", color: .red)
        let edged = try image(in: folder, name: "edged", color: .red, border: 24)
        let reference = try XCTUnwrap(PhotoPrint(url: plain))
        let edgedPrint = try XCTUnwrap(PhotoPrint(url: edged))
        XCTAssertFalse(edgedPrint.matches(reference))
        let corrected = try XCTUnwrap(ImagePipeline.blackBorderPhotoPrint(preview: edged))
        XCTAssertTrue(corrected.matches(reference))
        XCTAssertNil(ImagePipeline.blackBorderPhotoPrint(preview: plain))
    }

    func testThreeSecondTimeoutDoesNotWaitForScan() async {
        let start = ContinuousClock.now
        let scan = await SamePhotoCheck.scan([], crops: [:], against: []) {
            try? await Task.sleep(for: .seconds(10))
        }
        XCTAssertTrue(scan.timedOut)
        XCTAssertFalse(scan.failed)
        XCTAssertTrue(scan.matches.isEmpty)
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(3))
        XCTAssertLessThan(start.duration(to: .now), .seconds(6))
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @MainActor
    private func image(in directory: URL, name: String, color: UIColor, border: CGFloat = 0) throws -> URL {
        let outside = 240 + border * 2
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: outside, height: outside), format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: outside, height: outside))
            color.setFill()
            ctx.fill(CGRect(x: border, y: border, width: 240, height: 240))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: border + 48, y: border + 60, width: 80, height: 80))
        }
        let url = directory.appendingPathComponent(name + ".png")
        try XCTUnwrap(image.pngData()).write(to: url)
        return url
    }
}
