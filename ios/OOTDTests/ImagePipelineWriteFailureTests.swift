import XCTest
import UIKit
@testable import OOTD

/// P4 第 3 轮 ④：ImagePipeline 三档临时文件写入中途失败时，必须清理已写的前档（无孤儿 tmp）。
@MainActor
final class ImagePipelineWriteFailureTests: XCTestCase {
    private func makeMedia() throws -> MediaStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-p4-pipeline-" + UUID().uuidString.lowercased(), isDirectory: true)
        let media = MediaStore(root: root)
        try media.prepare()
        return media
    }

    private func tmpFiles(_ media: MediaStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: media.tmpRoot.path)) ?? []).sorted()
    }

    private func jpegData() -> Data {
        let size = CGSize(width: 240, height: 320)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            context.fill(CGRect(x: 20, y: 20, width: 100, height: 140))
        }
        return image.jpegData(compressionQuality: 0.8) ?? Data()
    }

    /// 注入第二档（preview）写失败：已写的第一档（original）临时文件必须被删掉。
    func testPrepareSecondTierFailureCleansFirstTierTemp() throws {
        let media = try makeMedia()
        var suffixes = [String]()
        var written = [URL]()
        XCTAssertThrowsError(try ImagePipeline.prepare(data: jpegData(), store: media, write: { data, suffix in
            suffixes.append(suffix)
            if suffix == "preview" { throw AppFailure.storage }
            let url = try media.writeTempJPEG(data, prefix: "stage-\(suffix)")
            written.append(url)
            return url
        })) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        XCTAssertEqual(suffixes, ["original", "preview"], "第二档失败后不应继续写第三档")
        XCTAssertEqual(written.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: written[0].path), "已写的第一档临时文件应被清理")
        XCTAssertTrue(tmpFiles(media).isEmpty, "第二档写失败不应留下孤儿临时文件")
    }

    /// 注入第三档（thumb）写失败：已写的 original + preview 两档临时文件必须被删掉。
    func testPrepareThirdTierFailureCleansEarlierTiersTemp() throws {
        let media = try makeMedia()
        var suffixes = [String]()
        var written = [URL]()
        XCTAssertThrowsError(try ImagePipeline.prepare(data: jpegData(), store: media, write: { data, suffix in
            suffixes.append(suffix)
            if suffix == "thumb" { throw AppFailure.storage }
            let url = try media.writeTempJPEG(data, prefix: "stage-\(suffix)")
            written.append(url)
            return url
        })) { error in
            XCTAssertEqual(error as? AppFailure, .storage)
        }
        XCTAssertEqual(suffixes, ["original", "preview", "thumb"])
        XCTAssertEqual(written.count, 2)
        for url in written {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "已写的前档临时文件应全部被清理")
        }
        XCTAssertTrue(tmpFiles(media).isEmpty, "第三档写失败不应留下孤儿临时文件")
    }

    /// 默认路径成功：三档都落 tmp 且可交给 finalize；随后清理临时文件确认无额外文件。
    func testPrepareSuccessWritesThreeTiersWithNoExtraTemps() throws {
        let media = try makeMedia()
        let prepared = try ImagePipeline.prepare(data: jpegData(), store: media)
        XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.originalURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.previewURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.thumbURL.path))
        XCTAssertEqual(tmpFiles(media).count, 3, "成功路径只应有三档临时文件")
        let paths = [prepared.originalURL, prepared.previewURL, prepared.thumbURL]
            .map { media.relativePath(for: $0) }
        media.removeFiles(paths)
        XCTAssertTrue(tmpFiles(media).isEmpty)
    }
}
