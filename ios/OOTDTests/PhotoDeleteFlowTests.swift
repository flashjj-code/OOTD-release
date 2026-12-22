import XCTest
import UIKit
@testable import OOTD

/// P4 第 2 轮 ④/⑤：拍合照临时文件账本（重试复用 / 取消与成功无残留）与相机准入（无相机 vs 拒权）。
@MainActor
final class PhotoDeleteFlowTests: XCTestCase {
    private func makeMedia() throws -> MediaStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ootd-p4-flow-" + UUID().uuidString.lowercased(), isDirectory: true)
        let media = MediaStore(root: root)
        try media.prepare()
        return media
    }

    /// 当前 media.tmpRoot 下的文件名（prepared 三档 + 裁切临时文件都落在这里）。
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

    private func piece(bbox: [Double] = [0.1, 0.1, 0.5, 0.5]) -> RecognizedPiece {
        RecognizedPiece(layers: ["outer"],
                        styleType: "大衣",
                        fit: "常规",
                        colorName: "黑色",
                        colorHex: "#26262a",
                        bbox: bbox)
    }

    // MARK: - ④ 重试复用 / 取消与成功无残留

    func testRetryTwiceThenCancelLeavesNoOrphans() throws {
        let media = try makeMedia()
        var scratch = PhotoDeleteScratch()
        let noRetry = try scratch.prepareForRetry(media: media)
        XCTAssertNil(noRetry, "没有 prepared/原图时应返回 nil（回选图页）")

        let first = try scratch.prepare(data: jpegData(), media: media)
        let initial = tmpFiles(media)
        XCTAssertEqual(initial.count, 3, "prepare 落三档临时文件")
        XCTAssertEqual(scratch.prepared?.id, first.id)
        XCTAssertNotNil(scratch.rawData)

        // 重试两次：复用同一份 prepared，不重复 prepare、不累积临时文件。
        let retry1 = try scratch.prepareForRetry(media: media)
        let retry2 = try scratch.prepareForRetry(media: media)
        XCTAssertEqual(retry1?.id, first.id)
        XCTAssertEqual(retry2?.id, first.id)
        XCTAssertEqual(scratch.prepared?.id, first.id)
        XCTAssertEqual(tmpFiles(media), initial, "重试复用 prepared，不应新增/遗留旧临时图")

        // 取消：discard 清掉 prepared 三档（幂等）。
        scratch.discard(media: media)
        XCTAssertNil(scratch.prepared)
        XCTAssertNil(scratch.rawData)
        XCTAssertTrue(tmpFiles(media).isEmpty, "重试两次后取消不应有临时图残留")
        scratch.discard(media: media)
        XCTAssertTrue(tmpFiles(media).isEmpty)
    }

    func testSuccessCleansPreparedAndCropTempsLeavesNoOrphans() throws {
        let media = try makeMedia()
        var scratch = PhotoDeleteScratch()
        let photo = try scratch.prepare(data: jpegData(), media: media)
        XCTAssertEqual(tmpFiles(media).count, 3)

        let pieces = [piece(bbox: [0.1, 0.1, 0.5, 0.5]), piece(bbox: [0.4, 0.4, 0.4, 0.4])]
        let thumbs = scratch.croppedThumbnails(from: photo, pieces: pieces, media: media)
        XCTAssertEqual(thumbs.count, 2, "每个识别件都应生成裁切缩略图")
        XCTAssertNotNil(thumbs["piece-0"])
        XCTAssertNotNil(thumbs["piece-1"])
        XCTAssertEqual(tmpFiles(media).count, 3, "裁切临时文件读完即删，只剩 prepared 三档")

        // 成功提交后 finish → cleanup → discard：临时三档清空，无残留。
        scratch.discard(media: media)
        XCTAssertNil(scratch.prepared)
        XCTAssertTrue(tmpFiles(media).isEmpty, "成功后不应有临时图残留")
    }

    func testUnlocatedPieceHasNoThumbnailAndDoesNotShiftOtherRows() async throws {
        let media = try makeMedia()
        var scratch = PhotoDeleteScratch()
        defer { scratch.discard(media: media) }
        let photo = try scratch.prepare(data: jpegData(), media: media)
        let pieces = [piece(bbox: []), piece()]
        let rows = DeleteConfirmBuilder.photo(pieces: pieces, items: [])
        XCTAssertEqual(rows.map(\.id), ["piece-0", "piece-1"])
        let sync = scratch.croppedThumbnails(from: photo, pieces: pieces, media: media)
        let asyncThumbs = await scratch.croppedThumbnailsAsync(from: photo, pieces: pieces, media: media)
        for thumbs in [sync, asyncThumbs] {
            XCTAssertNil(thumbs["piece-0"])
            XCTAssertNotNil(thumbs["piece-1"])
        }
        XCTAssertEqual(tmpFiles(media).count, 3)
    }

    func testNewPrepareDiscardsPreviousPreparedFiles() throws {
        let media = try makeMedia()
        var scratch = PhotoDeleteScratch()
        let first = try scratch.prepare(data: jpegData(), media: media)
        let firstFiles = Set(tmpFiles(media))
        XCTAssertEqual(firstFiles.count, 3)

        // 重新 prepare（换图/重新选图）：先清理旧三档，不留下 6 个临时文件。
        let second = try scratch.prepare(data: jpegData(), media: media)
        XCTAssertNotEqual(first.id, second.id)
        let secondFiles = Set(tmpFiles(media))
        XCTAssertEqual(secondFiles.count, 3, "重新 prepare 应先清旧图，不累积临时文件")
        XCTAssertTrue(firstFiles.isDisjoint(with: secondFiles), "旧临时文件应全部被清掉")

        scratch.discard(media: media)
        XCTAssertTrue(tmpFiles(media).isEmpty)
    }

    func testCameraImagePrepareAndCancelCleansTemps() throws {
        let media = try makeMedia()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
        }
        var scratch = PhotoDeleteScratch()
        let photo = try scratch.prepare(image: image, media: media)
        XCTAssertEqual(tmpFiles(media).count, 3)
        XCTAssertNil(scratch.rawData, "拍照来源没有相册字节，重试靠 prepared 复用")
        let retry = try scratch.prepareForRetry(media: media)
        XCTAssertEqual(retry?.id, photo.id)
        XCTAssertEqual(tmpFiles(media).count, 3)
        scratch.discard(media: media)
        XCTAssertTrue(tmpFiles(media).isEmpty)
    }

    // MARK: - ⑤ 无相机 vs 拒权（含取消权限）

    func testNoCameraDoesNotRequestPermissionAndHasDistinctMessage() async {
        let decision = await PhotoDeleteCameraGate.evaluate(isCameraAvailable: false) {
            XCTFail("此设备没有相机时不应弹出权限请求")
            return true
        }
        XCTAssertEqual(decision, .noCamera)
        XCTAssertEqual(PhotoDeleteCameraGate.failureMessage(for: .noCamera), "此设备没有可用的相机")
    }

    func testCameraPermissionDeniedOrCancelledIsDistinctFromNoCamera() async {
        // 用户拒绝/取消权限弹窗 → denied（不是「无相机」）。
        let denied = await PhotoDeleteCameraGate.evaluate(isCameraAvailable: true) { return false }
        XCTAssertEqual(denied, .denied)
        let deniedMessage = PhotoDeleteCameraGate.failureMessage(for: .denied)
        XCTAssertEqual(deniedMessage, "未获得相机权限，请在系统设置里允许 OOTD 使用相机")
        XCTAssertTrue(deniedMessage?.contains("权限") == true)

        let noCameraMessage = PhotoDeleteCameraGate.failureMessage(for: .noCamera)
        XCTAssertNotEqual(deniedMessage, noCameraMessage, "无相机与拒权必须是不同提示")
        XCTAssertTrue(noCameraMessage?.contains("相机") == true)
        XCTAssertFalse(noCameraMessage?.contains("权限") == true)
    }

    func testCameraPermissionGrantedAllowsCamera() async {
        let allowed = await PhotoDeleteCameraGate.evaluate(isCameraAvailable: true) { return true }
        XCTAssertEqual(allowed, .allowed)
        XCTAssertNil(PhotoDeleteCameraGate.failureMessage(for: .allowed))
    }
}
