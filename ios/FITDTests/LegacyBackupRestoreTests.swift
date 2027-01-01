import Foundation
import XCTest
@testable import OOTD

final class LegacyBackupRestoreTests: XCTestCase {
    @MainActor
    func testHistoricalExportsThroughRestoreArchive() async throws {
        let bundle = Bundle(for: Self.self)
        let resourceRoot = try XCTUnwrap(bundle.resourceURL)
        let names = ["OOTD-Backup-20261231-0438", "OOTD-备份-20261231-0427", "OOTD-备份-20261227-1351"]
        let files = try names.map { name in
            try XCTUnwrap(bundle.url(forResource: name, withExtension: "zip") ??
                bundle.url(forResource: name, withExtension: "zip", subdirectory: "Fixtures/LegacyBackups") ??
                bundle.url(forResource: name, withExtension: "zip", subdirectory: "LegacyBackups"),
                "Missing test resource \(name).zip in \(resourceRoot.lastPathComponent)")
        }
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(files.filter { $0.lastPathComponent.hasPrefix("OOTD-Backup-") }.count, 1)
        XCTAssertEqual(files.filter { $0.lastPathComponent.hasPrefix("OOTD-备份-") }.count, 2)
        for archive in files {
            try await verifyRestore(archive)
        }
    }

    @MainActor
    private func verifyRestore(_ archive: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = root.appendingPathComponent("Expected", isDirectory: true)
        let media = MediaStore(root: root.appendingPathComponent("Restored", isDirectory: true))
        try FileManager.default.createDirectory(at: expected, withIntermediateDirectories: true)
        let paths = try ZipArchive.extract(archive, to: expected).filter { $0.hasPrefix("Media/") }
        let original = try JSONDecoder().decode(BackupData.self, from: Data(contentsOf: expected.appendingPathComponent("data.json")))
        let store = try LocalStore.inMemory(media: media)
        let service = BackupService(store: store, media: media)
        try await service.restoreArchive(from: archive)
        let restored = store.exportSnapshot()
        assertData(restored.data, matches: original)
        let expectedPaths = Set(paths)
        XCTAssertEqual(expectedPaths.count, paths.count)
        XCTAssertEqual(LegacyBackupMediaCheck.references(in: restored.data), expectedPaths)
        XCTAssertFalse(paths.isEmpty)
        for path in paths {
            XCTAssertEqual(try Data(contentsOf: media.url(for: path)),
                           try Data(contentsOf: expected.appendingPathComponent(path)), path)
        }
        try LegacyBackupMediaCheck.verify(root: media.root, against: expected, paths: expectedPaths)

        let manager = FileManager.default
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: media.tmpRoot.path).isEmpty)
        let exported = try await service.exportArchive()
        XCTAssertNotNil(exported.lastPathComponent.range(of: "^FITD-备份-[0-9]{8}-[0-9]{4}\\.zip$", options: .regularExpression))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: media.tmpRoot.path), [exported.lastPathComponent])
        let secondMedia = MediaStore(root: root.appendingPathComponent("RoundTrip", isDirectory: true))
        XCTAssertFalse(manager.fileExists(atPath: secondMedia.root.path))
        let secondStore = try LocalStore.inMemory(media: secondMedia)
        let empty = secondStore.exportSnapshot().data
        XCTAssertTrue(empty.wardrobeItems.isEmpty && empty.looks.isEmpty)
        try LegacyBackupMediaCheck.verify(root: secondMedia.root, against: expected, paths: [])
        try await BackupService(store: secondStore, media: secondMedia).restoreArchive(from: exported)
        let roundTripped = secondStore.exportSnapshot().data
        assertData(roundTripped, matches: original)
        XCTAssertEqual(roundTripped.settings, restored.data.settings)
        XCTAssertEqual(LegacyBackupMediaCheck.references(in: roundTripped), expectedPaths)
        try LegacyBackupMediaCheck.verify(root: secondMedia.root, against: expected, paths: expectedPaths)
        let sample = try XCTUnwrap(paths.sorted().first)
        let failures = try LegacyBackupMediaCheck.checkNegativeCases(root: secondMedia.root, original: expected, paths: expectedPaths)
        XCTAssertEqual(failures, [.paths(missing: [sample], extra: []), .bytes(sample)])
    }

    private func assertData(_ restored: BackupData, matches original: BackupData) {
        XCTAssertFalse(restored.wardrobeItems.isEmpty)
        XCTAssertEqual(restored.wardrobeItems.sorted { $0.id < $1.id },
                       original.wardrobeItems.sorted { $0.id < $1.id })
        XCTAssertEqual(restored.looks.sorted { $0.id < $1.id },
                       original.looks.sorted { $0.id < $1.id })
        for (key, value) in original.settings {
            XCTAssertEqual(restored.settings[key], value, key)
        }
    }
}
