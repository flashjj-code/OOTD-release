import Foundation
import CryptoKit

/// 零权限备份：导出/导入 Store-only ZIP。
///
/// 包内只有 `manifest.json`、`data.json` 与 `Media/` 下的原始图、预览图、缩略图与抠图；
/// 绝不打包 SwiftData 主库、WAL、SHM 或任何密钥。
///
/// 导入顺序：全量解压到 Staging → 逐条核验（结构、限额、路径、CRC、体积、SHA-256、引用关系）
/// → 现役 Media 移到回滚目录 → Staging 的 Media 换入 → 单个数据库事务写入。
/// 任一步失败都把 Media 换回，数据库事务由 `LocalStore.replaceAll` 自身回滚，调用方只需提示 `导入失败`。
///
/// 主线程只读取值快照与原子安装。归档、解压和校验只接收值与文件路径。
struct BackupService {
    let store: LocalStore
    let media: MediaStore

    static let manifestName = "manifest.json"
    static let dataName = "data.json"
    /// Info.plist 读不到版本号时的兜底值。
    static let fallbackVersion = "2.2.0"

    /// `OOTD-备份-yyyyMMdd-HHmm.zip`，按手机本地时区取名。
    static func suggestedName(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "OOTD-备份-\(formatter.string(from: date)).zip"
    }

    static func currentAppVersion() -> String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.isEmpty {
            return version
        }
        return fallbackVersion
    }

    /// 备份里的设置只留白名单键；`season` / `tripSeason` 还必须是合法季。
    static func settingsForBackup(_ settings: [String: String]) -> [String: String] {
        var result = [String: String]()
        for key in LocalSettings.backupSettingKeys {
            guard let value = settings[key] else { continue }
            if key == LocalSettings.seasonKey || key == LocalSettings.tripSeasonKey {
                guard seasons.contains(value) else { continue }
            }
            result[key] = value
        }
        return result
    }

    // MARK: - 导出

    /// 生成备份包，落在 `Media/tmp/`，文件名见 `suggestedName`；调用方导出完成后自行删除。
    @MainActor func export() throws -> URL {
        try Self.write(store.exportSnapshot(), root: media.root, tmp: media.tmpRoot)
    }

    @MainActor func exportArchive() async throws -> URL {
        let snapshot = store.exportSnapshot()
        let root = media.root, tmp = media.tmpRoot
        let revision = store.commitRevision
        let url = try await Task.detached(priority: .userInitiated) {
            try Self.write(snapshot, root: root, tmp: tmp)
        }.value
        guard revision == store.commitRevision, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: url)
            throw AppFailure.storage
        }
        return url
    }

    private static func write(_ snapshot: BackupSnapshot, root: URL, tmp: URL) throws -> URL {
        var data = snapshot.data
        data.settings = Self.settingsForBackup(data.settings)

        let manager = FileManager.default
        let token = UUID().uuidString.lowercased()
        try manager.createDirectory(at: tmp, withIntermediateDirectories: true)
        let workspace = tmp.appendingPathComponent("export-" + token, isDirectory: true)
        let zipURL = tmp.appendingPathComponent(Self.suggestedName(), isDirectory: false)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: workspace) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let dataURL = workspace.appendingPathComponent(Self.dataName)
        let dataJSON = try encoder.encode(data)
        try dataJSON.write(to: dataURL, options: .atomic)

        var files: [(path: String, url: URL)] = [(path: Self.dataName, url: dataURL)]
        var listed = [BackupMediaFile(path: Self.dataName,
                                      size: dataJSON.count,
                                      sha256: Self.sha256Hex(dataJSON))]
        var seen = Set<String>()
        for relativePath in snapshot.mediaPaths.sorted() {
            guard seen.insert(relativePath).inserted else { continue }
            // 非媒体路径直接判错：宁可导出失败，也不让奇怪路径进包。
            try ZipArchive.validatePath(relativePath)
            let url = root.appendingPathComponent(relativePath)
            guard manager.fileExists(atPath: url.path) else { throw AppFailure.storage }
            let attributes = try manager.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? -1
            guard size >= 0 else { throw AppFailure.storage }
            let digest = try Self.sha256Hex(contentsOf: url)
            files.append((path: relativePath, url: url))
            listed.append(BackupMediaFile(path: relativePath, size: size, sha256: digest))
        }

        let manifest = BackupManifest(schemaVersion: BackupSchema.version,
                                      appVersion: Self.currentAppVersion(),
                                      exportedAt: isoString(Date()),
                                      itemCount: data.wardrobeItems.count,
                                      lookCount: data.looks.count,
                                      files: listed)
        let manifestURL = workspace.appendingPathComponent(Self.manifestName)
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)

        var archive: [(path: String, url: URL)] = [(path: Self.manifestName, url: manifestURL)]
        archive.append(contentsOf: files)
        do {
            try ZipArchive.write(archive, to: zipURL)
        } catch {
            try? manager.removeItem(at: zipURL)
            throw error
        }
        return zipURL
    }

    // MARK: - 导入

    /// 用备份包完整替换本机数据。选择器给出的 URL 的安全作用域由调用方处理。
    @MainActor func `import`(from zipURL: URL) throws {
        let stage = media.tmpRoot.appendingPathComponent("import-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        let data = try Self.unpack(zipURL, to: stage)
        if let rollback = try install(data: data, stagingRoot: stage) {
            try? FileManager.default.removeItem(at: rollback)
        }
    }

    @MainActor func restoreArchive(from zipURL: URL) async throws {
        let revision = store.commitRevision
        let stage = media.tmpRoot.appendingPathComponent("import-" + UUID().uuidString)
        do {
            #if DEBUG && targetEnvironment(simulator)
            let collectEvidence = AcceptanceFixture.backupEvidenceID != nil
            let (data, archiveSHA256) = try await Task.detached(priority: .userInitiated) {
                if collectEvidence { return try Self.unpackForEvidence(zipURL, to: stage) }
                return (try Self.unpack(zipURL, to: stage), nil)
            }.value
            #else
            let data = try await Task.detached(priority: .userInitiated) {
                try Self.unpack(zipURL, to: stage)
            }.value
            #endif
            try Task.checkCancellation()
            guard revision == store.commitRevision else { throw AppFailure.storage }
            // 从检查版本到数据库提交之间没有挂起点。
            if let rollback = try install(data: data, stagingRoot: stage) {
                Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: rollback) }
            }
            #if DEBUG && targetEnvironment(simulator)
            AcceptanceFixture.captureBackupRestore(data, from: zipURL, sha256: archiveSHA256, media: media)
            #endif
        } catch {
            await Task.detached { try? FileManager.default.removeItem(at: stage) }.value
            throw error
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private static func unpackForEvidence(_ selected: URL, to stage: URL) throws -> (BackupData, String?) {
        let manager = FileManager.default
        let snapshot = stage.appendingPathExtension("zip")
        defer { try? manager.removeItem(at: snapshot) }

        // 此时文件选择器的访问权限仍有效。摘要和解包使用同一份私有字节副本。
        let digest: String
        do {
            try manager.copyItem(at: selected, to: snapshot)
            let properties = try snapshot.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink == false else {
                throw ZipError.corrupt
            }
            digest = try Self.sha256Hex(contentsOf: snapshot)
        } catch {
            // 采集不可用时保留原导入路径，核对脚本会拒绝缺少摘要的证据。
            return (try Self.unpack(selected, to: stage), nil)
        }
        return (try Self.unpack(snapshot, to: stage), digest)
    }
    #endif

    private static func unpack(_ zipURL: URL, to stagingRoot: URL) throws -> BackupData {
        let manager = FileManager.default
        if zipURL.isFileURL {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: zipURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw ZipError.corrupt
            }
        }

        try manager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        // 1. 全量解压：结构、限额、路径白名单与每条 CRC 都在这一步校验完。
        let extracted = try ZipArchive.extract(zipURL, to: stagingRoot)
        let extractedSet = Set(extracted)
        guard extractedSet.contains(Self.manifestName), extractedSet.contains(Self.dataName) else {
            throw ZipError.corrupt
        }

        // 2. 清单：版本、覆盖范围、逐文件体积与 SHA-256。
        let manifestURL = Self.stagedURL(stagingRoot, Self.manifestName)
        let manifest: BackupManifest
        do {
            manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL))
        } catch {
            throw ZipError.corrupt
        }
        guard manifest.schemaVersion == BackupSchema.version else { throw ZipError.unsupported }
        var listedPaths = Set<String>()
        for file in manifest.files {
            try ZipArchive.validatePath(file.path)
            guard listedPaths.insert(file.path).inserted else { throw ZipError.corrupt }
        }
        // 包内文件与清单必须严格一一对应，多余的夹带文件一律拒绝。
        guard listedPaths.union([Self.manifestName]) == extractedSet else { throw ZipError.corrupt }
        for file in manifest.files {
            let url = Self.stagedURL(stagingRoot, file.path)
            guard manager.fileExists(atPath: url.path) else { throw ZipError.corrupt }
            let size = (try manager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? -1
            guard size == file.size else { throw ZipError.corrupt }
            guard try Self.sha256Hex(contentsOf: url) == file.sha256.lowercased() else {
                throw ZipError.checksumMismatch
            }
        }

        // 3. 数据 JSON：引用完整性（媒体文件真实存在、manual 指向合法单品）。
        let decoded: BackupData
        do {
            decoded = try JSONDecoder().decode(BackupData.self,
                                               from: Data(contentsOf: Self.stagedURL(stagingRoot, Self.dataName)))
        } catch {
            throw ZipError.corrupt
        }
        var data = decoded
        data.settings = Self.settingsForBackup(data.settings)
        guard manifest.itemCount == data.wardrobeItems.count, manifest.lookCount == data.looks.count else {
            throw ZipError.corrupt
        }
        try Self.validate(data: data, extracted: extractedSet)

        return data
    }

    @MainActor private func install(data: BackupData, stagingRoot: URL) throws -> URL? {
        let token = UUID().uuidString.lowercased()
        let manager = FileManager.default
        let live = media.mediaRoot
        let rollback = media.root.appendingPathComponent("Media_rollback_" + token, isDirectory: true)

        var hasRollback = false
        if manager.fileExists(atPath: live.path) {
            try manager.moveItem(at: live, to: rollback)
            hasRollback = true
        }
        // Staging 就在 Media/tmp 里，会随 Media 一起被移走；换入时按回滚目录下的新位置取。
        let workspace = hasRollback
            ? rollback.appendingPathComponent("tmp", isDirectory: true).appendingPathComponent(stagingRoot.lastPathComponent, isDirectory: true)
            : stagingRoot
        let stagedMedia = workspace.appendingPathComponent("Media", isDirectory: true)

        func restore() {
            if manager.fileExists(atPath: live.path) { try? manager.removeItem(at: live) }
            if hasRollback { try? manager.moveItem(at: rollback, to: live) }
        }

        do {
            if !manager.fileExists(atPath: stagedMedia.path) {
                try manager.createDirectory(at: stagedMedia, withIntermediateDirectories: true)
            }
            try manager.moveItem(at: stagedMedia, to: live)
            // 换入后补齐 MediaStore 约定的目录（含空 tmp）。
            try media.prepare()
        } catch {
            restore()
            throw error
        }

        do {
            try store.replaceAll(with: data)
        } catch {
            restore()
            throw error
        }

        return hasRollback ? rollback : nil
    }

    // MARK: - 校验与小工具

    private static func validate(data: BackupData, extracted: Set<String>) throws {
        var itemIds = Set<String>()
        for item in data.wardrobeItems {
            guard !item.id.isEmpty, itemIds.insert(item.id).inserted else { throw ZipError.corrupt }
            try requireStaged(item.originalImagePath, extracted)
            try requireStaged(item.previewImagePath, extracted)
            try requireStaged(item.thumbImagePath, extracted)
            try requireStaged(item.cutoutImagePath, extracted)
        }
        var lookIds = Set<String>()
        var slotIds = Set<String>()
        for look in data.looks {
            guard !look.id.isEmpty, lookIds.insert(look.id).inserted else { throw ZipError.corrupt }
            try requireStaged(look.coverImagePath, extracted)
            try requireStaged(look.previewImagePath, extracted)
            try requireStaged(look.thumbImagePath, extracted)
            for slot in look.slots {
                guard !slot.id.isEmpty, slotIds.insert(slot.id).inserted else { throw ZipError.corrupt }
                switch slot.overrideMode {
                case "manual":
                    guard let itemId = slot.overrideItemId, itemIds.contains(itemId) else {
                        throw ZipError.corrupt
                    }
                case "auto", "missing":
                    guard slot.overrideItemId == nil else { throw ZipError.corrupt }
                default:
                    throw ZipError.corrupt
                }
            }
        }
    }

    private static func requireStaged(_ path: String?, _ extracted: Set<String>) throws {
        guard let value = path?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
        guard extracted.contains(value) else { throw ZipError.corrupt }
    }

    private static func stagedURL(_ root: URL, _ path: String) -> URL {
        var base = root.standardizedFileURL.path
        if base.hasSuffix("/") { base.removeLast() }
        return URL(fileURLWithPath: base + "/" + path)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 流式算 SHA-256，避免大图整块进内存。
    private static func sha256Hex(contentsOf url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: ZipArchive.chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
