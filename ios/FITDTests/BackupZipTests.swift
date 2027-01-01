import XCTest
import CryptoKit
@testable import OOTD

/// 模块 D 自测：Store-only 归档读写、安全防线、清单校验、导入原子性与回滚。
final class BackupZipTests: XCTestCase {
    private var roots = [URL]()

    override func tearDown() {
        let manager = FileManager.default
        for root in roots { try? manager.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    // MARK: - 临时目录与素材

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FITD-BackupTests-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }

    @MainActor
    private func makeMedia() throws -> MediaStore {
        let folder = try makeRoot().appendingPathComponent(MediaStore.folderName, isDirectory: true)
        let media = MediaStore(root: folder)
        try media.prepare()
        return media
    }

    private func staged(_ base: URL, _ path: String) -> URL {
        var basePath = base.standardizedFileURL.path
        if basePath.hasSuffix("/") { basePath.removeLast() }
        return URL(fileURLWithPath: basePath + "/" + path)
    }

    private func save(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    @MainActor
    private func saveMedia(_ media: MediaStore, _ path: String, _ text: String) throws {
        try save(text, to: media.url(for: path))
    }

    @MainActor
    private func addItem(_ store: LocalStore,
                         media: MediaStore,
                         id: String,
                         style: String,
                         colorName: String,
                         colorHex: String,
                         layers: [String]) throws {
        let draft = ItemDraft(id: id,
                              styleType: style,
                              fit: "常规",
                              layers: layers,
                              colorName: colorName,
                              colorHex: colorHex,
                              originalImagePath: "Media/originals/\(id).jpg",
                              previewImagePath: "Media/previews/\(id).jpg",
                              thumbImagePath: "Media/thumbs/\(id).jpg")
        try store.insertItem(draft)
        try saveMedia(media, "Media/originals/\(id).jpg", "original-\(id)")
        try saveMedia(media, "Media/previews/\(id).jpg", "preview-\(id)")
        try saveMedia(media, "Media/thumbs/\(id).jpg", "thumb-\(id)")
    }

    @MainActor
    private func addLook(_ store: LocalStore,
                         media: MediaStore,
                         id: String,
                         season: String,
                         slots: [(id: String, layer: String, colorName: String, colorHex: String)]) throws {
        let drafts = slots.map { slot in
            SlotDraft(id: slot.id,
                      layer: slot.layer,
                      styleType: "衬衫",
                      fit: "常规",
                      colorName: slot.colorName,
                      colorHex: slot.colorHex)
        }
        let draft = LookDraft(id: id,
                              season: season,
                              coverImagePath: "Media/previews/\(id).jpg",
                              previewImagePath: "Media/previews/\(id).jpg",
                              thumbImagePath: "Media/thumbs/\(id).jpg",
                              slots: drafts)
        try store.insertLook(draft)
        try saveMedia(media, "Media/previews/\(id).jpg", "look-preview-\(id)")
        try saveMedia(media, "Media/thumbs/\(id).jpg", "look-thumb-\(id)")
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 字节级改写工具：先正常写一个包，再按偏移改字段

    private func endIndexOf(_ bytes: [UInt8]) throws -> Int {
        guard bytes.count >= 22 else { throw ZipError.corrupt }
        var index = bytes.count - 22
        while index >= 0 {
            if uint32(bytes, index) == 0x0605_4b50 { return index }
            index -= 1
        }
        throw ZipError.corrupt
    }

    /// 把首条目的 method 字段改成非 0（等价 deflate 包），本地头与中央目录一起改。
    private func patchMethod(_ zipURL: URL, to method: UInt16) throws {
        var bytes = [UInt8](try Data(contentsOf: zipURL))
        let end = try endIndexOf(bytes)
        let directoryOffset = Int(uint32(bytes, end + 16))
        guard directoryOffset + 46 <= bytes.count else { throw ZipError.corrupt }
        let localOffset = Int(uint32(bytes, directoryOffset + 42))
        guard localOffset + 30 <= bytes.count else { throw ZipError.corrupt }
        let low = UInt8(method & 0xff)
        let high = UInt8((method >> 8) & 0xff)
        bytes[directoryOffset + 10] = low
        bytes[directoryOffset + 11] = high
        bytes[localOffset + 8] = low
        bytes[localOffset + 9] = high
        try Data(bytes).write(to: zipURL, options: .atomic)
    }

    /// 等长改写条目名，本地头与中央目录两处一起改，长度不变所以偏移无需重算。
    private func patchName(_ zipURL: URL, from: Data, to replacement: Data) throws {
        XCTAssertEqual(from.count, replacement.count)
        var bytes = [UInt8](try Data(contentsOf: zipURL))
        let source = [UInt8](from)
        let target = [UInt8](replacement)
        var index = 0
        var replaced = 0
        while index + source.count <= bytes.count {
            if Array(bytes[index..<(index + source.count)]) == source {
                for offset in 0..<target.count { bytes[index + offset] = target[offset] }
                replaced += 1
                index += source.count
            } else {
                index += 1
            }
        }
        XCTAssertEqual(replaced, 2)
        try Data(bytes).write(to: zipURL, options: .atomic)
    }

    /// 翻转首条目载荷的第一个字节，制造 CRC 不符。
    private func patchPayload(_ zipURL: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: zipURL))
        let end = try endIndexOf(bytes)
        let directoryOffset = Int(uint32(bytes, end + 16))
        let localOffset = Int(uint32(bytes, directoryOffset + 42))
        let nameLength = Int(uint16(bytes, localOffset + 26))
        let extraLength = Int(uint16(bytes, localOffset + 28))
        let payload = localOffset + 30 + nameLength + extraLength
        guard payload < bytes.count else { throw ZipError.corrupt }
        bytes[payload] = bytes[payload] ^ 0xff
        try Data(bytes).write(to: zipURL, options: .atomic)
    }

    private func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    // MARK: - 归档读写

    @MainActor
    func testAsyncImportFailureThenRestore() async throws {
        let media = try makeMedia()
        let store = try LocalStore.inMemory(media: media)
        let book = Catalog(store: store, media: media)
        let invalid = media.tmpRoot.appendingPathComponent("bad.zip")
        try save("invalid", to: invalid)
        let failed = await book.importBackup(url: invalid)
        XCTAssertFalse(failed)
        XCTAssertFalse(book.importingBackup)
        let valid = try makeBackupWithOneItem()
        let restored = await book.importBackup(url: valid)
        XCTAssertTrue(restored)
        XCTAssertFalse(book.importingBackup)
        XCTAssertEqual(book.clothes.count, 1)
    }

    func testStoreOnlyRoundTrip() throws {
        let root = try makeRoot()
        let source = root.appendingPathComponent("source", isDirectory: true)
        let manifest = staged(source, "manifest.json")
        let data = staged(source, "data.json")
        let thumb = staged(source, "Media/thumbs/aaaaaaaa.jpg")
        try save("{\"schemaVersion\":1}", to: manifest)
        try save("{\"wardrobeItems\":[],\"looks\":[],\"settings\":{}}", to: data)
        try save("thumb-bytes", to: thumb)

        let zipURL = root.appendingPathComponent("round-trip.zip")
        try ZipArchive.write([(path: "manifest.json", url: manifest),
                              (path: "data.json", url: data),
                              (path: "Media/thumbs/aaaaaaaa.jpg", url: thumb)], to: zipURL)

        let entries = try ZipArchive.entries(zipURL)
        XCTAssertEqual(entries.map { $0.path },
                       ["manifest.json", "data.json", "Media/thumbs/aaaaaaaa.jpg"])
        XCTAssertTrue(entries.allSatisfy { $0.compressionMethod == 0 })
        let payload = try Data(contentsOf: data)
        XCTAssertEqual(entries[1].size, payload.count)
        XCTAssertEqual(entries[1].crc32, ZipArchive.crc32(payload))

        let destination = root.appendingPathComponent("out", isDirectory: true)
        let written = try ZipArchive.extract(zipURL, to: destination)
        XCTAssertEqual(written, entries.map { $0.path })
        for path in written {
            let restored = try Data(contentsOf: staged(destination, path))
            XCTAssertEqual(restored, try Data(contentsOf: staged(source, path)))
        }
    }

    func testRejectsNonStoreEntry() throws {
        let root = try makeRoot()
        let payload = staged(root, "data.json")
        try save("{\"wardrobeItems\":[],\"looks\":[],\"settings\":{}}", to: payload)
        let zipURL = root.appendingPathComponent("deflate.zip")
        try ZipArchive.write([(path: "data.json", url: payload)], to: zipURL)
        try patchMethod(zipURL, to: 8)
        XCTAssertThrowsError(try ZipArchive.extract(zipURL, to: root.appendingPathComponent("out", isDirectory: true))) { error in
            XCTAssertEqual(error as? ZipError, .unsupported)
        }
    }

    func testRejectsZipSlipEntry() throws {
        let root = try makeRoot()
        let payload = staged(root, "manifest.json")
        try save("{}", to: payload)
        let zipURL = root.appendingPathComponent("slip.zip")
        try ZipArchive.write([(path: "manifest.json", url: payload)], to: zipURL)
        // 13 字节等长替换：走上层目录的路径必须整包拒绝
        try patchName(zipURL, from: Data("manifest.json".utf8), to: Data("../evilx.json".utf8))
        XCTAssertThrowsError(try ZipArchive.extract(zipURL, to: root.appendingPathComponent("out", isDirectory: true))) { error in
            XCTAssertEqual(error as? ZipError, .unsafePath)
        }
    }

    func testCorruptPayloadFailsChecksum() throws {
        let root = try makeRoot()
        let payload = staged(root, "data.json")
        try save("{\"wardrobeItems\":[],\"looks\":[],\"settings\":{}}", to: payload)
        let zipURL = root.appendingPathComponent("crc.zip")
        try ZipArchive.write([(path: "data.json", url: payload)], to: zipURL)
        try patchPayload(zipURL)
        XCTAssertThrowsError(try ZipArchive.extract(zipURL, to: root.appendingPathComponent("out", isDirectory: true))) { error in
            XCTAssertEqual(error as? ZipError, .checksumMismatch)
        }
    }

    func testLimitsRejectOversizedArchive() throws {
        let root = try makeRoot()
        let first = staged(root, "manifest.json")
        let second = staged(root, "data.json")
        let third = staged(root, "Media/thumbs/bbbbbbbb.jpg")
        try save("0123456789", to: first)
        try save("0123456789", to: second)
        try save("0123456789", to: third)
        let zipURL = root.appendingPathComponent("limits.zip")
        try ZipArchive.write([(path: "manifest.json", url: first),
                              (path: "data.json", url: second),
                              (path: "Media/thumbs/bbbbbbbb.jpg", url: third)], to: zipURL)

        XCTAssertThrowsError(try ZipArchive.extract(zipURL,
                                                    to: root.appendingPathComponent("out1", isDirectory: true),
                                                    limits: ZipLimits(maxEntries: 2,
                                                                      maxFileSize: 1_000_000,
                                                                      maxTotalSize: 1_000_000))) { error in
            XCTAssertEqual(error as? ZipError, .tooLarge)
        }
        XCTAssertThrowsError(try ZipArchive.extract(zipURL,
                                                    to: root.appendingPathComponent("out2", isDirectory: true),
                                                    limits: ZipLimits(maxEntries: 100,
                                                                      maxFileSize: 4,
                                                                      maxTotalSize: 1_000_000))) { error in
            XCTAssertEqual(error as? ZipError, .tooLarge)
        }
        XCTAssertThrowsError(try ZipArchive.extract(zipURL,
                                                    to: root.appendingPathComponent("out3", isDirectory: true),
                                                    limits: ZipLimits(maxEntries: 100,
                                                                      maxFileSize: 1_000,
                                                                      maxTotalSize: 20))) { error in
            XCTAssertEqual(error as? ZipError, .tooLarge)
        }
    }

    func testGarbageArchiveIsCorrupt() throws {
        let root = try makeRoot()
        let zipURL = root.appendingPathComponent("garbage.zip")
        try Data("这不是一个归档文件".utf8).write(to: zipURL, options: .atomic)
        XCTAssertThrowsError(try ZipArchive.entries(zipURL)) { error in
            XCTAssertEqual(error as? ZipError, .corrupt)
        }
        XCTAssertThrowsError(try ZipArchive.extract(zipURL, to: root.appendingPathComponent("out", isDirectory: true))) { error in
            XCTAssertEqual(error as? ZipError, .corrupt)
        }
    }

    func testWriteRejectsForbiddenPaths() throws {
        let root = try makeRoot()
        let payload = staged(root, "payload.bin")
        try save("x", to: payload)
        let forbidden = ["Store/ootd.store",
                         "Store/ootd.store-wal",
                         "Store/ootd.store-shm",
                         "Media/tmp/pending.jpg",
                         "Media/thumbs/../escape.jpg",
                         "/etc/passwd",
                         "Media/thumbs/a b.jpg"]
        for (index, path) in forbidden.enumerated() {
            let zipURL = root.appendingPathComponent("forbidden-\(index).zip")
            XCTAssertThrowsError(try ZipArchive.write([(path: path, url: payload)], to: zipURL)) { error in
                XCTAssertEqual(error as? ZipError, .unsafePath)
            }
        }
    }

    @MainActor
    func testSuggestedNameUsesLocalClock() throws {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 12
        parts.day = 15
        parts.hour = 22
        parts.minute = 30
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let date = try XCTUnwrap(calendar.date(from: parts))
        XCTAssertEqual(BackupService.suggestedName(date), "FITD-备份-20261215-2230.zip")
    }

    @MainActor
    func testImportAcceptsOldAndNewFileNames() throws {
        let mediaA = try makeMedia()
        let storeA = try LocalStore.inMemory(media: mediaA)
        let id = UUID().uuidString.lowercased()
        try addItem(storeA, media: mediaA, id: id, style: "衬衫",
                    colorName: "米白色", colorHex: "#ebe3d3", layers: ["inner"])
        let exported = try BackupService(store: storeA, media: mediaA).export()
        XCTAssertTrue(exported.lastPathComponent.hasPrefix("FITD-备份-"))

        let legacyNames = ["OOTD-Backup-20261215-2230.zip", "OOTD-备份-20261215-2230.zip"]
        let legacyFiles = try legacyNames.map { name in
            let file = try makeRoot().appendingPathComponent(name)
            try FileManager.default.copyItem(at: exported, to: file)
            return file
        }
        for url in [exported] + legacyFiles {
            let media = try makeMedia()
            let store = try LocalStore.inMemory(media: media)
            try BackupService(store: store, media: media).`import`(from: url)
            XCTAssertEqual(store.wardrobeItems().map(\.id), [id], url.lastPathComponent)
        }
    }

    // MARK: - 导出内容

    @MainActor
    func testExportKeepsDatabaseAndSecretsOut() throws {
        let media = try makeMedia()
        let store = try LocalStore.inMemory(media: media)
        var settings = LocalSettings()
        settings.season = "summer"
        settings.tripSeason = "winter"
        settings.visionEnabled = true
        settings.visionMode = "local"
        settings.visionProvider = "zhipu"
        settings.visionModel = "glm-4v-flash"
        settings.localServerAddress = "https://192.0.2.1:8443"
        store.saveSettings(settings)

        let itemId = UUID().uuidString.lowercased()
        try addItem(store, media: media, id: itemId, style: "衬衫",
                    colorName: "米白色", colorHex: "#ebe3d3", layers: ["inner"])
        let lookId = UUID().uuidString.lowercased()
        try addLook(store, media: media, id: lookId, season: "summer",
                    slots: [(id: UUID().uuidString.lowercased(), layer: "inner",
                             colorName: "米白色", colorHex: "#ebe3d3")])

        let zipURL = try BackupService(store: store, media: media).export()
        XCTAssertTrue(zipURL.path.hasSuffix(".zip"))
        XCTAssertTrue(zipURL.path.contains("/Media/tmp/"))

        let paths = try ZipArchive.entries(zipURL).map { $0.path }
        XCTAssertTrue(paths.contains("manifest.json"))
        XCTAssertTrue(paths.contains("data.json"))
        XCTAssertFalse(paths.contains { $0.contains(".store") || $0.contains("-wal") || $0.contains("-shm") })
        XCTAssertTrue(paths.allSatisfy { $0 == "manifest.json" || $0 == "data.json" || $0.hasPrefix("Media/") })

        let inspect = try makeRoot().appendingPathComponent("inspect", isDirectory: true)
        _ = try ZipArchive.extract(zipURL, to: inspect)
        let dataJSON = try Data(contentsOf: staged(inspect, "data.json"))
        let text = try XCTUnwrap(String(data: dataJSON, encoding: .utf8))
        // 带引号只在 JSON 键上匹配：普通子串会被 visionModel 这类键名误伤。
        XCTAssertFalse(text.contains("\"localServerAddress\""))
        XCTAssertFalse(text.contains("\"visionMode\""))
        XCTAssertFalse(text.contains("hidden.invalid"))
        XCTAssertFalse(text.contains("apiKey"))

        let data = try JSONDecoder().decode(BackupData.self, from: dataJSON)
        XCTAssertEqual(Set(data.settings.keys),
                       ["season", "tripSeason", "visionProvider", "visionModel", "visionEnabled"])
        XCTAssertEqual(data.settings["season"], "summer")
        XCTAssertEqual(data.wardrobeItems.count, 1)
        XCTAssertEqual(data.looks.count, 1)
        XCTAssertEqual(data.wardrobeItems.first?.mappedPresetColor, "米白色")

        let manifest = try JSONDecoder().decode(BackupManifest.self,
                                                from: Data(contentsOf: staged(inspect, "manifest.json")))
        XCTAssertEqual(manifest.schemaVersion, BackupSchema.version)
        XCTAssertEqual(manifest.appVersion, BackupService.currentAppVersion())
        XCTAssertEqual(manifest.itemCount, 1)
        XCTAssertEqual(manifest.lookCount, 1)
        XCTAssertTrue(manifest.files.contains { $0.path == "data.json" })
        XCTAssertTrue(manifest.files.contains { $0.path.hasPrefix("Media/thumbs/") })
        XCTAssertFalse(manifest.files.contains { $0.path.contains(".store") })
        for file in manifest.files {
            let bytes = try Data(contentsOf: staged(inspect, file.path))
            XCTAssertEqual(file.size, bytes.count, file.path)
            XCTAssertEqual(file.sha256, sha256Hex(bytes), file.path)
        }
    }

    // MARK: - 导入与回滚

    @MainActor
    func testImportRestoresItemsLooksAndOverrides() throws {
        let mediaA = try makeMedia()
        let storeA = try LocalStore.inMemory(media: mediaA)
        var settings = LocalSettings()
        settings.season = "winter"
        settings.visionProvider = "zhipu"
        storeA.saveSettings(settings)

        let topId = UUID().uuidString.lowercased()
        let bottomId = UUID().uuidString.lowercased()
        try addItem(storeA, media: mediaA, id: topId, style: "衬衫",
                    colorName: "米白色", colorHex: "#ebe3d3", layers: ["inner"])
        try addItem(storeA, media: mediaA, id: bottomId, style: "长裤",
                    colorName: "黑色", colorHex: "#26262a", layers: ["bottom"])

        let lookId = UUID().uuidString.lowercased()
        let autoSlot = UUID().uuidString.lowercased()
        let manualSlot = UUID().uuidString.lowercased()
        let missingSlot = UUID().uuidString.lowercased()
        try addLook(storeA, media: mediaA, id: lookId, season: "winter",
                    slots: [(id: autoSlot, layer: "inner", colorName: "米白色", colorHex: "#ebe3d3"),
                            (id: manualSlot, layer: "bottom", colorName: "黑色", colorHex: "#26262a"),
                            (id: missingSlot, layer: "shoes", colorName: "白色", colorHex: "#fbfaf7")])
        try storeA.setOverride(slotId: manualSlot, itemId: bottomId)
        try storeA.setMissing(slotId: missingSlot)

        let zipURL = try BackupService(store: storeA, media: mediaA).export()

        let mediaB = try makeMedia()
        let storeB = try LocalStore.inMemory(media: mediaB)
        let oldId = UUID().uuidString.lowercased()
        try addItem(storeB, media: mediaB, id: oldId, style: "外套",
                    colorName: "黑色", colorHex: "#26262a", layers: ["outer"])

        try BackupService(store: storeB, media: mediaB).`import`(from: zipURL)

        XCTAssertEqual(storeB.wardrobeItems().map { $0.id }.sorted(), [topId, bottomId].sorted())
        XCTAssertEqual(storeB.allLooks().count, 1)
        XCTAssertEqual(storeB.settings().season, "winter")

        let look = try XCTUnwrap(storeB.look(id: lookId))
        XCTAssertEqual(look.season, "winter")
        XCTAssertEqual(look.slots.count, 3)
        let byId = Dictionary(uniqueKeysWithValues: look.slots.map { ($0.id, $0) })
        XCTAssertEqual(byId[autoSlot]?.overrideModeRaw, "auto")
        XCTAssertNil(byId[autoSlot]?.overrideItemId)
        XCTAssertEqual(byId[manualSlot]?.overrideModeRaw, "manual")
        XCTAssertEqual(byId[manualSlot]?.overrideItemId, bottomId)
        XCTAssertEqual(byId[missingSlot]?.overrideModeRaw, "missing")
        XCTAssertNil(byId[missingSlot]?.overrideItemId)

        var referenced = [String]()
        for id in [topId, bottomId] {
            referenced.append("Media/originals/\(id).jpg")
            referenced.append("Media/previews/\(id).jpg")
            referenced.append("Media/thumbs/\(id).jpg")
        }
        referenced.append("Media/previews/\(lookId).jpg")
        referenced.append("Media/thumbs/\(lookId).jpg")
        for path in referenced {
            XCTAssertTrue(mediaB.exists(path), path)
            XCTAssertEqual(try Data(contentsOf: mediaB.url(for: path)),
                           try Data(contentsOf: mediaA.url(for: path)),
                           path)
        }
        XCTAssertFalse(mediaB.exists("Media/originals/\(oldId).jpg"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mediaB.tmpRoot.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: mediaB.root.path)
        XCTAssertFalse(leftovers.contains { $0.hasPrefix("Media_rollback_") })
    }

    /// 解出备份包后在内存里改一处，再连同更新的清单重新打包。
    @MainActor
    private func rebuild(_ zipURL: URL,
                         in root: URL,
                         dataJSON: Data? = nil,
                         mutateManifest: ((inout BackupManifest) -> Void)? = nil) throws -> URL {
        let workspace = root.appendingPathComponent("rebuild-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let files = try ZipArchive.extract(zipURL, to: workspace)
        let manifestURL = staged(workspace, "manifest.json")
        var manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL))
        if let dataJSON = dataJSON {
            try dataJSON.write(to: staged(workspace, "data.json"), options: .atomic)
            if let index = manifest.files.firstIndex(where: { $0.path == "data.json" }) {
                manifest.files[index].size = dataJSON.count
                manifest.files[index].sha256 = sha256Hex(dataJSON)
            }
        }
        if let mutate = mutateManifest { mutate(&manifest) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        let target = root.appendingPathComponent("rebuilt-" + UUID().uuidString.lowercased() + ".zip")
        try ZipArchive.write(files.map { (path: $0, url: staged(workspace, $0)) }, to: target)
        return target
    }

    @MainActor
    private func makeBackupWithOneItem() throws -> URL {
        let media = try makeMedia()
        let store = try LocalStore.inMemory(media: media)
        try addItem(store, media: media, id: UUID().uuidString.lowercased(), style: "衬衫",
                    colorName: "米白色", colorHex: "#ebe3d3", layers: ["inner"])
        return try BackupService(store: store, media: media).export()
    }

    @MainActor
    func testTamperedManifestKeepsExistingData() throws {
        let zipURL = try makeBackupWithOneItem()
        let root = try makeRoot()
        let tampered = try rebuild(zipURL, in: root) { manifest in
            guard let index = manifest.files.firstIndex(where: { $0.path == "data.json" }) else { return }
            let original = manifest.files[index].sha256
            let head = original.hasPrefix("0") ? "1" : "0"
            manifest.files[index].sha256 = head + String(original.dropFirst())
        }

        let media = try makeMedia()
        let store = try LocalStore.inMemory(media: media)
        let oldId = UUID().uuidString.lowercased()
        try addItem(store, media: media, id: oldId, style: "外套",
                    colorName: "黑色", colorHex: "#26262a", layers: ["outer"])
        let before = try Data(contentsOf: media.url(for: "Media/thumbs/\(oldId).jpg"))

        XCTAssertThrowsError(try BackupService(store: store, media: media).`import`(from: tampered)) { error in
            XCTAssertEqual(error as? ZipError, .checksumMismatch)
        }
        XCTAssertEqual(store.wardrobeItems().map { $0.id }, [oldId])
        XCTAssertEqual(try Data(contentsOf: media.url(for: "Media/thumbs/\(oldId).jpg")), before)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: media.root.path)
        XCTAssertFalse(leftovers.contains { $0.hasPrefix("Media_rollback_") })
        let staging = try FileManager.default.contentsOfDirectory(atPath: media.tmpRoot.path)
        XCTAssertFalse(staging.contains { $0.hasPrefix("import-") })
    }

    @MainActor
    func testImportRejectsUnknownSchemaVersion() throws {
        let zipURL = try makeBackupWithOneItem()
        let root = try makeRoot()
        let rebuilt = try rebuild(zipURL, in: root) { manifest in manifest.schemaVersion = 2 }
        let media = try makeMedia()
        let store = try LocalStore.inMemory(media: media)
        XCTAssertThrowsError(try BackupService(store: store, media: media).`import`(from: rebuilt)) { error in
            XCTAssertEqual(error as? ZipError, .unsupported)
        }
    }

    @MainActor
    func testImportRejectsDanglingManualOverride() throws {
        let mediaA = try makeMedia()
        let storeA = try LocalStore.inMemory(media: mediaA)
        let itemId = UUID().uuidString.lowercased()
        try addItem(storeA, media: mediaA, id: itemId, style: "衬衫",
                    colorName: "米白色", colorHex: "#ebe3d3", layers: ["inner"])
        let lookId = UUID().uuidString.lowercased()
        let slotId = UUID().uuidString.lowercased()
        try addLook(storeA, media: mediaA, id: lookId, season: "summer",
                    slots: [(id: slotId, layer: "inner", colorName: "米白色", colorHex: "#ebe3d3")])
        try storeA.setOverride(slotId: slotId, itemId: itemId)
        let zipURL = try BackupService(store: storeA, media: mediaA).export()

        let root = try makeRoot()
        let inspect = root.appendingPathComponent("inspect", isDirectory: true)
        _ = try ZipArchive.extract(zipURL, to: inspect)
        var data = try JSONDecoder().decode(BackupData.self,
                                           from: Data(contentsOf: staged(inspect, "data.json")))
        for index in data.looks.indices {
            for slotIndex in data.looks[index].slots.indices
            where data.looks[index].slots[slotIndex].overrideMode == "manual" {
                data.looks[index].slots[slotIndex].overrideItemId = "absent-item"
            }
        }
        let updated = try JSONEncoder().encode(data)
        let rebuilt = try rebuild(zipURL, in: root, dataJSON: updated)

        let mediaB = try makeMedia()
        let storeB = try LocalStore.inMemory(media: mediaB)
        XCTAssertThrowsError(try BackupService(store: storeB, media: mediaB).`import`(from: rebuilt)) { error in
            XCTAssertEqual(error as? ZipError, .corrupt)
        }
        XCTAssertEqual(storeB.wardrobeItems().count, 0)
    }

    @MainActor
    func testImportRejectsUnlistedExtraFile() throws {
        let zipURL = try makeBackupWithOneItem()
        let root = try makeRoot()
        let workspace = root.appendingPathComponent("extra", isDirectory: true)
        var files = try ZipArchive.extract(zipURL, to: workspace)
        try save("extra", to: staged(workspace, "Media/thumbs/unlisted.jpg"))
        files.append("Media/thumbs/unlisted.jpg")
        let packed = root.appendingPathComponent("extra.zip")
        try ZipArchive.write(files.map { (path: $0, url: staged(workspace, $0)) }, to: packed)

        let media = try makeMedia()
        let store = try LocalStore.inMemory(media: media)
        XCTAssertThrowsError(try BackupService(store: store, media: media).`import`(from: packed)) { error in
            XCTAssertEqual(error as? ZipError, .corrupt)
        }
    }

    @MainActor
    func testEmptyBackupRoundTripKeepsFolders() throws {
        let mediaA = try makeMedia()
        let storeA = try LocalStore.inMemory(media: mediaA)
        let zipURL = try BackupService(store: storeA, media: mediaA).export()
        let paths = try ZipArchive.entries(zipURL).map { $0.path }
        XCTAssertEqual(paths.sorted(), ["data.json", "manifest.json"])

        let mediaB = try makeMedia()
        let storeB = try LocalStore.inMemory(media: mediaB)
        try BackupService(store: storeB, media: mediaB).`import`(from: zipURL)
        XCTAssertEqual(storeB.wardrobeItems().count, 0)
        XCTAssertEqual(storeB.allLooks().count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mediaB.mediaRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mediaB.tmpRoot.path))
    }
}
