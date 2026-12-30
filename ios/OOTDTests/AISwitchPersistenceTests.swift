import AppIntents
import XCTest
@testable import OOTD

final class AISwitchPersistenceTests: XCTestCase {
    @MainActor func testFirstResolutionOpensPersistentStoreAndWrites() async throws {
        try await withAI { sandbox, file in
            let media = MediaStore(root: sandbox.media.root.appendingPathComponent("persistent"))
            do {
                let seed = try LocalStore.persistent(media: media)
                switches(seed, read: false, write: true)
            }
            let app = AppStore(media: media)
            AIServiceProvider.app = app
            XCTAssertFalse(app.isPersistentStore)
            var intent = OOTDSaveInspirationIntent()
            intent.image = file
            let result = try response(await intent.perform().value)
            let id = try XCTUnwrap(result["lookId"] as? String)
            XCTAssertTrue(app.isPersistentStore)
            let reopened = try XCTUnwrap(app.resolved())
            XCTAssertFalse(reopened.settings().aiReadEnabled)
            XCTAssertTrue(reopened.settings().aiWriteEnabled)
            XCTAssertNotNil(reopened.look(id: id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: media.storeURL.path))
            XCTAssertEqual(SettingsView.bundleVersion, "2.4.0")
            XCTAssertEqual(SettingsView.bundleVersion, BackupService.currentAppVersion())
        }
    }

    @MainActor func testRealFallbackSurvivesInjectionAndRejectsWrites() async throws {
        try await withAI { sandbox, file in
            let media = MediaStore(root: sandbox.media.root.appendingPathComponent("fallback"))
            try media.prepare()
            // 在 SQLite 文件的位置放置非空目录，只阻止磁盘库打开，媒体目录仍可写。
            try FileManager.default.createDirectory(at: media.storeURL, withIntermediateDirectories: true)
            let marker = media.storeURL.appendingPathComponent("marker")
            try Data([42]).write(to: marker)
            let app = AppStore(media: media)
            AIServiceProvider.app = app
            let fallback = try XCTUnwrap(app.resolved())
            XCTAssertTrue(app.usingFallbackMemory)
            XCTAssertFalse(app.isPersistentStore)
            switches(fallback)
            let before = try mediaFiles(fallback)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            _ = try response(await save.perform().value, error: "storage_failed")
            app.injected = sandbox
            XCTAssertTrue(app.resolved() === sandbox)
            XCTAssertTrue(app.isPersistentStore)
            XCTAssertFalse(app.usingFallbackMemory)
            app.injected = nil
            XCTAssertTrue(app.resolved() === fallback)
            XCTAssertTrue(app.usingFallbackMemory)
            XCTAssertFalse(app.isPersistentStore)
            _ = try response(await save.perform().value, error: "storage_failed")
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            _ = try response(await add.perform().value, error: "storage_failed")
            _ = try response(await OOTDListTrashIntent().perform().value, error: "storage_failed")
            XCTAssertEqual(try mediaFiles(fallback), before)
            XCTAssertEqual(try Data(contentsOf: marker), Data([42]))
            XCTAssertTrue(fallback.allLooks().isEmpty && fallback.wardrobeItems().isEmpty)
            XCTAssertEqual(try fallback.trashCount(), 0)
        }
    }

    @MainActor func testMediaFailureWithWorkingTemporarySQLiteStillRejectsWrites() async throws {
        try await withAI { sandbox, file in
            let root = sandbox.media.root.appendingPathComponent("temporary-SQLite")
            let blocked = sandbox.media.root.appendingPathComponent("not-a-directory")
            try Data([42]).write(to: blocked)
            var attempted = false
            let app = AppStore(temporaryRoot: root) {
                attempted = true
                try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
                return MediaStore(root: blocked)
            }
            AIServiceProvider.app = app
            let temporary = try XCTUnwrap(app.resolved())
            XCTAssertTrue(attempted)
            XCTAssertEqual(temporary.media.root.path, root.standardizedFileURL.path)
            XCTAssertFalse(app.usingFallbackMemory)
            XCTAssertFalse(app.isPersistentStore)
            switches(temporary)
            XCTAssertTrue(temporary.settings().aiWriteEnabled)
            let header = try Data(contentsOf: temporary.media.storeURL).prefix(16)
            XCTAssertEqual(Data(header), Data("SQLite format 3\0".utf8))
            let before = try mediaFiles(temporary)
            var save = OOTDSaveInspirationIntent()
            save.image = file
            _ = try response(await save.perform().value, error: "storage_failed")
            app.injected = sandbox
            XCTAssertTrue(app.resolved() === sandbox)
            XCTAssertTrue(app.isPersistentStore)
            app.injected = nil
            XCTAssertTrue(app.resolved() === temporary)
            XCTAssertFalse(app.isPersistentStore)
            XCTAssertFalse(app.usingFallbackMemory)
            var add = OOTDSaveWardrobeItemIntent()
            add.image = file
            _ = try response(await add.perform().value, error: "storage_failed")
            _ = try response(await save.perform().value, error: "storage_failed")
            XCTAssertTrue(try temporary.aiItems().isEmpty)
            XCTAssertTrue(try temporary.aiLooks().isEmpty)
            XCTAssertEqual(try temporary.trashCount(), 0)
            XCTAssertEqual(try mediaFiles(temporary), before)
            XCTAssertEqual(try Data(contentsOf: blocked), Data([42]))
        }
    }

    @MainActor func testImportPreservesLocalSwitches() async throws {
        try await withAI { store, _ in
            switches(store, read: false, write: true)
            let backup = BackupService(store: store, media: store.media)
            let url = try backup.export()
            switches(store, read: true, write: false)
            try backup.import(from: url)
            XCTAssertTrue(store.settings().aiReadEnabled)
            XCTAssertFalse(store.settings().aiWriteEnabled)
        }
    }

    @MainActor func testCatalogBackupExportReturnsBoolAndPublishesURL() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("catalog-backup-" + UUID().uuidString.lowercased())
        let media = MediaStore(root: root)
        let store = try LocalStore.inMemory(media: media)
        let catalog = Catalog(store: store, media: media)
        let exported = await catalog.exportBackup()
        XCTAssertTrue(exported)
        XCTAssertNotNil(catalog.exportURL)
        catalog.cancelExport()
        XCTAssertNil(catalog.exportURL)
        try? FileManager.default.removeItem(at: root)
    }

}
