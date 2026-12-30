import Foundation
import CoreGraphics
import ImageIO

/// 一次拍摄或选图产出的三档临时文件，id 同时用作最终文件名。
struct PreparedPhoto: Equatable, Sendable {
    var id: String
    var originalURL: URL
    var previewURL: URL
    var thumbURL: URL
}

/// 入库时真正写进数据库的三个相对路径。
struct MediaPaths: Equatable {
    var original: String
    var preview: String
    var thumb: String
}

/// 裁切后得到的三档临时文件。
struct CroppedPhoto: Equatable, Sendable {
    var originalURL: URL
    var previewURL: URL
    var thumbURL: URL
}

/// 本地沙盒目录与媒体文件的唯一入口。
///
/// 根目录固定为 `Application Support/OOTDLocal/`，其下
/// `Store/ootd.store` 放数据库，`Media/{originals,previews,thumbs,cutouts,tmp}` 放图片。
/// 数据库里只存相对路径，运行时再用 `url(for:)` 拼出真实 URL。
@MainActor
final class MediaStore {
    static let folderName = "OOTDLocal"

    /// 以 `OOTDLocal` 结尾的根目录。
    let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// 指向 `Application Support/OOTDLocal`。
    convenience init() throws {
        let manager = FileManager.default
        let base = try manager.url(for: .applicationSupportDirectory,
                                   in: .userDomainMask,
                                   appropriateFor: nil,
                                   create: true)
        self.init(root: base.appendingPathComponent(MediaStore.folderName, isDirectory: true))
    }

    var storeFolder: URL { root.appendingPathComponent("Store", isDirectory: true) }
    var storeURL: URL { storeFolder.appendingPathComponent("ootd.store") }
    var mediaRoot: URL { root.appendingPathComponent("Media", isDirectory: true) }
    var tmpRoot: URL { mediaRoot.appendingPathComponent("tmp", isDirectory: true) }

    private var originalsFolder: URL { mediaRoot.appendingPathComponent("originals", isDirectory: true) }
    private var previewsFolder: URL { mediaRoot.appendingPathComponent("previews", isDirectory: true) }
    private var thumbsFolder: URL { mediaRoot.appendingPathComponent("thumbs", isDirectory: true) }
    private var cutoutsFolder: URL { mediaRoot.appendingPathComponent("cutouts", isDirectory: true) }

    // MARK: - 目录

    /// 建全部子目录，可重复调用。
    func prepare() throws {
        let manager = FileManager.default
        for folder in [storeFolder, originalsFolder, previewsFolder, thumbsFolder, cutoutsFolder, tmpRoot] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    // MARK: - 路径

    func url(for relativePath: String) -> URL {
        let path = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return root.appendingPathComponent(path)
    }

    func relativePath(for url: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        if fullPath == rootPath { return "" }
        if fullPath.hasPrefix(rootPath + "/") {
            return String(fullPath.dropFirst(rootPath.count + 1))
        }
        return fullPath
    }

    func exists(_ relativePath: String) -> Bool {
        let path = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: url(for: path).path)
    }

    static func originalRelativePath(id: String) -> String { "Media/originals/" + id + ".jpg" }
    static func previewRelativePath(id: String) -> String { "Media/previews/" + id + ".jpg" }
    static func thumbRelativePath(id: String) -> String { "Media/thumbs/" + id + ".jpg" }
    static func cutoutRelativePath(id: String) -> String { "Media/cutouts/" + id + ".png" }

    // MARK: - 临时文件

    func writeTempJPEG(_ data: Data, prefix: String) throws -> URL {
        try writeTemp(data, prefix: prefix, pathExtension: "jpg")
    }

    func writeTempPNG(_ data: Data, prefix: String) throws -> URL {
        try writeTemp(data, prefix: prefix, pathExtension: "png")
    }

    private func writeTemp(_ data: Data, prefix: String, pathExtension: String) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        let safePrefix = prefix
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        let head = safePrefix.isEmpty ? "tmp" : safePrefix
        let name = head + "-" + UUID().uuidString.lowercased() + "." + pathExtension
        let target = tmpRoot.appendingPathComponent(name)
        try data.write(to: target, options: .atomic)
        return target
    }

    /// 把三档临时文件搬到最终目录，返回相对路径；目标已存在则覆盖。
    func finalize(prepared: PreparedPhoto) throws -> MediaPaths {
        let manager = FileManager.default
        for folder in [originalsFolder, previewsFolder, thumbsFolder] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let originals = MediaStore.originalRelativePath(id: prepared.id)
        let previews = MediaStore.previewRelativePath(id: prepared.id)
        let thumbs = MediaStore.thumbRelativePath(id: prepared.id)
        try move(prepared.originalURL, to: url(for: originals))
        try move(prepared.previewURL, to: url(for: previews))
        try move(prepared.thumbURL, to: url(for: thumbs))
        return MediaPaths(original: originals, preview: previews, thumb: thumbs)
    }

    /// 抠图 PNG 写入 `Media/cutouts/<id>.png`。
    func saveCutout(id: String, png: Data) throws -> String {
        let manager = FileManager.default
        try manager.createDirectory(at: cutoutsFolder, withIntermediateDirectories: true)
        let target = cutoutsFolder.appendingPathComponent(id + ".png")
        try png.write(to: target, options: .atomic)
        return MediaStore.cutoutRelativePath(id: id)
    }

    func removeFiles(_ relativePaths: [String]) {
        let manager = FileManager.default
        for path in Set(relativePaths) {
            let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            try? manager.removeItem(at: url(for: value))
        }
    }

    /// 删除 `Media/tmp` 下修改时间早于 `now - 24h` 的残留文件与空目录，全部错误静默忽略。
    func cleanTemporary(now: Date = Date()) {
        let manager = FileManager.default
        let cutoff = now.addingTimeInterval(-24 * 60 * 60)
        guard let enumerator = manager.enumerator(at: tmpRoot,
                                                  includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                                                  options: [],
                                                  errorHandler: nil) else { return }
        var folders = [URL]()
        while let url = enumerator.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            if values?.isDirectory == true {
                folders.append(url)
                continue
            }
            guard let stamp = values?.contentModificationDate else { continue }
            if stamp < cutoff { try? manager.removeItem(at: url) }
        }
        for folder in folders.reversed() {
            let contents = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            if contents.isEmpty { try? manager.removeItem(at: folder) }
        }
    }

    // MARK: - 内部

    private func move(_ source: URL, to target: URL) throws {
        let manager = FileManager.default
        if source.standardizedFileURL.path == target.standardizedFileURL.path { return }
        if manager.fileExists(atPath: target.path) { try? manager.removeItem(at: target) }
        try manager.moveItem(at: source, to: target)
    }
}

/// 缩略图压成 24×24 后逐格比较，只认同一张照片的重复入库，不判断「相似款」。
struct PhotoPrint {
    private static let side = 24
    private let ratio: Double
    private let pixels: [UInt8]

    init?(url: URL) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        self.init(image: image)
    }

    init?(image: CGImage) {
        guard image.height > 0 else { return nil }
        let side = Self.side
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        self.init(ratio: Double(image.width) / Double(image.height), pixels: bytes)
    }

    init(ratio: Double, pixels: [UInt8]) {
        self.ratio = ratio
        self.pixels = pixels
    }

    /// 本地图库实测：同图重压平均差 0.9、最大差 4；最接近的两件不同衣物是 1.7 和 25。
    func matches(_ other: PhotoPrint) -> Bool {
        guard pixels.count == other.pixels.count, !pixels.isEmpty, abs(ratio / other.ratio - 1) < 0.03 else { return false }
        var total = 0
        var count = 0
        for index in pixels.indices where index % 4 != 3 {
            let gap = abs(Int(pixels[index]) - Int(other.pixels[index]))
            guard gap <= 12 else { return false }
            total += gap
            count += 1
        }
        return count > 0 && Double(total) <= 1.3 * Double(count)
    }
}
