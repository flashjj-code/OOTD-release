import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import OOTD

/// 媒体管线与抠图的端到端测试：全部用临时目录，不联网、不碰相册。
@MainActor
final class MediaAndCutoutTests: XCTestCase {

    // MARK: - 三档准备：方向归正

    func testPrepareNormalizesExifOrientation() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        // 240x120 的横向像素，带 EXIF orientation 6（需顺时针转 90 显示），归正后是 120x240。
        let data = try makeJPEGData(width: 240, height: 120, orientation: 6)
        let prepared = try ImagePipeline.prepare(data: data, store: media)

        XCTAssertEqual(prepared.id, prepared.id.lowercased(), "id 必须是全小写 uuid")
        let original = try pixelSize(of: prepared.originalURL)
        XCTAssertEqual(Int(original.width), 120)
        XCTAssertEqual(Int(original.height), 240)

        let preview = try pixelSize(of: prepared.previewURL)
        XCTAssertLessThanOrEqual(max(preview.width, preview.height), 1200)
        let thumb = try pixelSize(of: prepared.thumbURL)
        XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 320)

        let paths = try media.finalize(prepared: prepared)
        XCTAssertTrue(paths.original.hasPrefix("Media/originals/"))
        XCTAssertTrue(paths.preview.hasPrefix("Media/previews/"))
        XCTAssertTrue(paths.thumb.hasPrefix("Media/thumbs/"))
        XCTAssertTrue(media.exists(paths.original))
    }

    func testPrepareFromURLKeepsLongEdge() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let fileURL = root.appendingPathComponent("sample.jpg")
        try makeJPEGData(width: 600, height: 300, orientation: nil).write(to: fileURL)
        let prepared = try ImagePipeline.prepare(url: fileURL, store: media)

        let original = try pixelSize(of: prepared.originalURL)
        XCTAssertEqual(Int(original.width), 600)
        XCTAssertEqual(Int(original.height), 300)
    }

    // MARK: - 裁切：按归正后的像素

    func testCropUsesUprightPixelCoordinates() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        // 240x120，左半黑右半白，便于验证裁切落在正确的横向区间。
        let data = try makeJPEGData(width: 240, height: 120, orientation: nil, split: true)
        let prepared = try ImagePipeline.prepare(data: data, store: media)

        let left = try ImagePipeline.crop(originalURL: prepared.originalURL, bbox: [0, 0, 0.5, 1])
        let leftSize = try pixelSize(of: left.originalURL)
        XCTAssertEqual(Int(leftSize.width), 120)
        XCTAssertEqual(Int(leftSize.height), 120)
        XCTAssertLessThan(try averageBrightness(of: left.originalURL), 128)

        let right = try ImagePipeline.crop(originalURL: prepared.originalURL, bbox: [0.5, 0, 0.5, 1])
        let rightSize = try pixelSize(of: right.originalURL)
        XCTAssertEqual(Int(rightSize.width), 120)
        XCTAssertEqual(Int(rightSize.height), 120)
        XCTAssertGreaterThan(try averageBrightness(of: right.originalURL), 128)

        // 三档都在
        XCTAssertTrue(FileManager.default.fileExists(atPath: left.thumbURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: left.previewURL.path))
    }

    func testCropOnRotatedSourceUsesUprightSize() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        // 240x120 加 orientation 6 → 归正后 120x240；取右半应是 60x240。
        let data = try makeJPEGData(width: 240, height: 120, orientation: 6)
        let prepared = try ImagePipeline.prepare(data: data, store: media)
        let cropped = try ImagePipeline.crop(originalURL: prepared.originalURL, bbox: [0.5, 0, 0.5, 1])

        let size = try pixelSize(of: cropped.originalURL)
        XCTAssertEqual(Int(size.width), 60)
        XCTAssertEqual(Int(size.height), 240)
    }

    func testCropRejectsInvalidBox() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let data = try makeJPEGData(width: 128, height: 128, orientation: nil)
        let prepared = try ImagePipeline.prepare(data: data, store: media)

        XCTAssertThrowsError(try ImagePipeline.crop(originalURL: prepared.originalURL, bbox: [0.1, 0.1, 0.8])) { error in
            XCTAssertEqual(error as? AppFailure, .invalid)
        }
        XCTAssertThrowsError(try ImagePipeline.crop(originalURL: prepared.originalURL,
                                                    bbox: [0.1, Double.nan, 0.2, 0.2])) { error in
            XCTAssertEqual(error as? AppFailure, .invalid)
        }
    }

    // MARK: - 降采样

    func testDownsampledJPEGKeepsLongEdge() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let data = try makeJPEGData(width: 400, height: 200, orientation: nil)
        let small = try ImagePipeline.downsampledJPEG(data: data, edge: 100, quality: 0.8)
        let size = try pixelSize(of: small)
        XCTAssertEqual(Int(size.width), 100)
        XCTAssertLessThanOrEqual(Int(size.height), 60)

        let fileURL = root.appendingPathComponent("sample.jpg")
        try data.write(to: fileURL)
        let fromURL = try ImageDownsampler.jpeg(fileURL, edge: 200)
        let urlSize = try pixelSize(of: fromURL)
        XCTAssertEqual(Int(urlSize.width), 200)
        XCTAssertFalse(fromURL.isEmpty)
    }

    // MARK: - 临时目录 24 小时清理

    func testTemporaryCleanupDropsOldFiles() throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        try FileManager.default.createDirectory(at: media.tmpRoot, withIntermediateDirectories: true)
        let stale = media.tmpRoot.appendingPathComponent("stale.jpg")
        let fresh = media.tmpRoot.appendingPathComponent("fresh.jpg")
        let payload = try makeJPEGData(width: 32, height: 32, orientation: nil)
        try payload.write(to: stale)
        try payload.write(to: fresh)
        let old = Date().addingTimeInterval(-25 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: stale.path)

        media.cleanTemporary(now: Date())

        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    // MARK: - 抠图队列

    func testCutoutQueueWritesPNGWhenDone() async throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let data = try makeJPEGData(width: 96, height: 96, orientation: nil)
        let prepared = try ImagePipeline.prepare(data: data, store: media)
        let paths = try media.finalize(prepared: prepared)
        let store = try LocalStore.inMemory(media: media)
        let item = try store.insertItem(makeDraft(paths: paths))

        let png = try makePNGData(width: 32, height: 32)
        let engine = MockCutoutEngine(outcome: .done(pngData: png, dominantPresetColor: "白色"))
        let queue = CutoutQueue(store: store, media: media, engine: engine)
        var callbacks = 0
        queue.onChange = { callbacks += 1 }

        queue.enqueue(itemId: item.id)
        try await waitUntil { store.item(id: item.id)?.cutoutStatus == "done" }

        let saved = try XCTUnwrap(store.item(id: item.id))
        XCTAssertEqual(saved.cutoutStatus, "done")
        let cutoutPath = try XCTUnwrap(saved.cutoutImagePath)
        XCTAssertTrue(media.exists(cutoutPath))
        XCTAssertEqual(queue.activeCount, 0)
        XCTAssertGreaterThanOrEqual(callbacks, 1)
    }

    func testCutoutQueueMarksFallbackWithoutPNG() async throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let data = try makeJPEGData(width: 96, height: 96, orientation: nil)
        let prepared = try ImagePipeline.prepare(data: data, store: media)
        let paths = try media.finalize(prepared: prepared)
        let store = try LocalStore.inMemory(media: media)
        let item = try store.insertItem(makeDraft(paths: paths))

        let queue = CutoutQueue(store: store, media: media, engine: MockCutoutEngine(outcome: .fallback))
        queue.enqueue(itemId: item.id)
        try await waitUntil { store.item(id: item.id)?.cutoutStatus == "fallback" }

        let saved = try XCTUnwrap(store.item(id: item.id))
        XCTAssertEqual(saved.cutoutStatus, "fallback")
        XCTAssertNil(saved.cutoutImagePath)
        XCTAssertFalse(media.exists("Media/cutouts/" + item.id + ".png"))
        XCTAssertEqual(queue.activeCount, 0)
    }

    func testCutoutQueueDeduplicatesSameItem() async throws {
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let data = try makeJPEGData(width: 64, height: 64, orientation: nil)
        let prepared = try ImagePipeline.prepare(data: data, store: media)
        let paths = try media.finalize(prepared: prepared)
        let store = try LocalStore.inMemory(media: media)
        let item = try store.insertItem(makeDraft(paths: paths))

        let recorder = ConcurrencyRecorder()
        let engine = LimitedCutoutEngine(MockCutoutEngine(outcome: .fallback, recorder: recorder), maxConcurrent: 2)
        let queue = CutoutQueue(store: store, media: media, engine: engine)
        queue.enqueue(itemId: item.id)
        queue.enqueue(itemId: item.id)
        queue.enqueue(itemId: item.id)
        try await waitUntil { store.item(id: item.id)?.cutoutStatus == "fallback" }

        let calls = await recorder.calls
        let peak = await recorder.peak
        XCTAssertEqual(calls, 1, "同一单品只应跑一次")
        XCTAssertLessThanOrEqual(peak, 2)
        XCTAssertEqual(queue.activeCount, 0)
    }

    // MARK: - 并发上限

    func testConcurrentCutoutIsLimitedToTwo() async throws {
        let recorder = ConcurrencyRecorder()
        let engine = LimitedCutoutEngine(SlowCutoutEngine(recorder: recorder), maxConcurrent: 2)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("no-image.jpg")

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    _ = await engine.cutout(imageURL: url)
                }
            }
        }

        let peak = await recorder.peak
        XCTAssertLessThanOrEqual(peak, 2, "同时最多两个推理任务")
        XCTAssertGreaterThanOrEqual(peak, 1)
    }

    // MARK: - 真机引擎在模拟器恒兜底

    func testVisionEngineFallsBackOnSimulator() async throws {
        #if targetEnvironment(simulator)
        let (media, root) = try makeMediaStore()
        defer { cleanUp(root) }

        let data = try makeJPEGData(width: 64, height: 64, orientation: nil)
        let prepared = try ImagePipeline.prepare(data: data, store: media)
        let outcome = await VisionCutoutEngine().cutout(imageURL: prepared.previewURL)
        switch outcome {
        case .fallback:
            break
        case .done:
            XCTFail("模拟器上真机引擎必须直接给兜底结果")
        }
        #endif
    }

    // MARK: - 工具

    private func makeMediaStore() throws -> (media: MediaStore, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OOTDTests-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let media = MediaStore(root: root)
        try media.prepare()
        return (media, root)
    }

    private func cleanUp(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeDraft(paths: MediaPaths) -> ItemDraft {
        ItemDraft(id: UUID().uuidString.lowercased(),
                  styleType: "T恤",
                  fit: "常规",
                  layers: ["inner"],
                  colorName: "白色",
                  colorHex: "#fbfaf7",
                  originalImagePath: paths.original,
                  previewImagePath: paths.preview,
                  thumbImagePath: paths.thumb)
    }

    /// 造一张 JPEG；`orientation` 写进 EXIF，`split` 时左半黑右半白。
    private func makeJPEGData(width: Int, height: Int,
                              orientation: UInt32?,
                              split: Bool = false) throws -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if split {
                UIColor.black.setFill()
                context.fill(CGRect(x: 0, y: 0, width: CGFloat(width / 2), height: CGFloat(height)))
            }
        }
        guard let cgImage = image.cgImage else { throw AppFailure.invalid }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { throw AppFailure.invalid }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw AppFailure.invalid }
        return buffer as Data
    }

    private func makePNGData(width: Int, height: Int) throws -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width / 2), height: CGFloat(height)))
        }
        return try XCTUnwrap(image.pngData())
    }

    private func pixelSize(of url: URL) throws -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw AppFailure.invalid }
        return try pixelSize(source: source)
    }

    private func pixelSize(of data: Data) throws -> CGSize {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw AppFailure.invalid }
        return try pixelSize(source: source)
    }

    private func pixelSize(source: CGImageSource) throws -> CGSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw AppFailure.invalid
        }
        return CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    /// 平均亮度 0..255，用来判断裁切是否落在正确的一侧。
    private func averageBrightness(of url: URL) throws -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppFailure.invalid
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { throw AppFailure.invalid }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw AppFailure.invalid }
        var drawn = false
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data: base,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                return
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            drawn = true
        }
        guard drawn else { throw AppFailure.invalid }
        var total = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            total += Int(pixels[index]) + Int(pixels[index + 1]) + Int(pixels[index + 2])
        }
        return total / (3 * max(1, width * height))
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

// MARK: - 测试替身

private struct MockCutoutEngine: CutoutEngine {
    let outcome: CutoutOutcome
    var recorder: ConcurrencyRecorder?

    init(outcome: CutoutOutcome, recorder: ConcurrencyRecorder? = nil) {
        self.outcome = outcome
        self.recorder = recorder
    }

    func cutout(imageURL: URL) async -> CutoutOutcome {
        if let recorder {
            await recorder.begin()
            await recorder.end()
        }
        return outcome
    }
}

private struct SlowCutoutEngine: CutoutEngine {
    let recorder: ConcurrencyRecorder

    func cutout(imageURL: URL) async -> CutoutOutcome {
        await recorder.begin()
        try? await Task.sleep(nanoseconds: 30_000_000)
        await recorder.end()
        return .fallback
    }
}

/// 记录同时在跑的最大数量。
private actor ConcurrencyRecorder {
    private var current = 0
    private(set) var peak = 0
    private(set) var calls = 0

    func begin() {
        calls += 1
        current += 1
        if current > peak { peak = current }
    }

    func end() {
        current = max(0, current - 1)
    }
}
