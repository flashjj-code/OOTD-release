import XCTest
import UIKit
@testable import OOTD

final class Version22Tests: XCTestCase {
    func testLocalSettingsDefaults() {
        let settings = LocalSettings()
        XCTAssertEqual(settings.season, "spring_autumn")
        XCTAssertEqual(settings.tripSeason, "spring_autumn")
        XCTAssertEqual(settings.visionMode, "cloud")
        XCTAssertEqual(settings.visionProvider, "zhipu")
        XCTAssertFalse(settings.visionEnabled)
        XCTAssertTrue(settings.localServerAddress.isEmpty)
    }

    func testBackupOnlyWhitelistedSettings() {
        let allowed = Set(LocalSettings.backupSettingKeys)
        XCTAssertEqual(allowed, ["season", "tripSeason", "visionProvider", "visionModel", "visionEnabled"])
        for banned in ["apiKey", "localServerAddress", "visionMode"] {
            XCTAssertFalse(allowed.contains(banned), banned)
        }
    }

    @MainActor
    func testMediaPathConvention() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("ootd-path-" + UUID().uuidString.lowercased())
        defer { try? FileManager.default.removeItem(at: root) }
        let media = MediaStore(root: root)
        try media.prepare()
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.storeFolder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.tmpRoot.path))
        let relative = "Media/thumbs/abcdef.jpg"
        XCTAssertEqual(media.relativePath(for: media.url(for: relative)), relative)
        XCTAssertTrue(media.url(for: relative).path.hasPrefix(root.path))
    }

    func testWardrobeBridgeKeepsColorAndLayers() throws {
        let color = try ColorEngine.color(name: "米白色")
        XCTAssertEqual(color.mappedPresetColor, "米白色")
        XCTAssertEqual(EngineLayers.normalize(["inner", "mid", "inner", "unknown"]), ["mid", "inner"])
        let item = WardrobeItem(id: "abc",
                                styleType: "衬衫",
                                colorName: color.colorName,
                                colorHex: color.colorHex,
                                mappedPresetColor: color.mappedPresetColor,
                                fit: "常规",
                                layers: EngineLayers.normalize(["inner"]),
                                originalImagePath: "Media/originals/abc.jpg",
                                previewImagePath: "Media/previews/abc.jpg",
                                thumbImagePath: "Media/thumbs/abc.jpg",
                                cutoutImagePath: nil,
                                cutoutStatus: "pending",
                                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(item.engine.id, "abc")
        XCTAssertEqual(item.engine.layers, ["inner"])
        XCTAssertEqual(item.engine.mappedPresetColor, "米白色")
        XCTAssertEqual(item.garment.id, "abc")
        XCTAssertEqual(item.garment.paths, ["Media/previews/abc.jpg"])
    }

    /// 多选操作底栏与常规双 Tab 底栏互斥：多选态下选到第 1 件就要切过去。
    @MainActor
    func testBatchEditingStartsAtFirstSelection() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("ootd-batch-" + UUID().uuidString.lowercased())
        defer { try? FileManager.default.removeItem(at: root) }
        let media = MediaStore(root: root)
        try media.prepare()
        let book = Catalog(store: try LocalStore.inMemory(media: media), media: media)
        XCTAssertFalse(book.isBatchEditing, "平时显示常规双 Tab 底栏")
        book.closetSelecting = true
        XCTAssertFalse(book.isBatchEditing, "刚进多选、0 件选中时仍显示常规双 Tab 底栏")
        book.closetSelection.insert("item01")
        XCTAssertTrue(book.isBatchEditing, "选中第 1 件就该让常规底栏让位、露出多选操作栏")
        book.closetSelection = ["item01", "item02"]
        XCTAssertTrue(book.isBatchEditing)
        book.closetSelecting = false
        XCTAssertFalse(book.isBatchEditing, "退出多选后恢复常规双 Tab 底栏")
    }

    /// 内置思源宋体必须真的打进 Bundle 并注册成功，否则 Magazine.serif 会静默回退系统衬线。
    func testBundledSerifFontIsRegistered() {
        XCTAssertNotNil(Bundle.main.url(forResource: "NotoSerifSC-Regular", withExtension: "otf"))
        XCTAssertNotNil(UIFont(name: "NotoSerifCJKsc-Regular", size: 12))
        XCTAssertEqual(UIFont(name: "NotoSerifCJKsc-Regular", size: 12)?.familyName, "Noto Serif CJK SC")
    }
}
