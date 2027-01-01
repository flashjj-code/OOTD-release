import Foundation
import UIKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// 照片处理管线：把相册/相机图片统一压成三档 JPEG，并按方向归正后的像素坐标做裁切。
///
/// - 解码统一走 `ImageIO` 的缩略图接口：`kCGImageSourceCreateThumbnailFromImageAlways`
///   + `kCGImageSourceCreateThumbnailWithTransform` + `kCGImageSourceThumbnailMaxPixelSize`，
///   顺带把 EXIF 方向归正，避免整张大图进内存。
/// - 三档产物写进 `Media/tmp`，由 `MediaStore.finalize(prepared:)` 搬进正式目录。
/// - 本类型不接管线程调度：要落盘的三档写入都与 `MediaStore` 一样标 `@MainActor`，
///   纯计算与解码方法保持非隔离，方便调用方放进后台任务。
enum ImagePipeline {

    /// 三档长边与质量，与契约第 2 节一致。
    private static let tiers: [(name: String, edge: Int, quality: CGFloat)] = [
        ("original", 1800, 0.85),
        ("preview", 1200, 0.82),
        ("thumb", 320, 0.78),
    ]

    /// 裁切结果允许的最小边长（像素）。
    private static let minimumCropEdge: Double = 16

    /// 解码时的长边上限，防止超大图整张进内存（三档最大 1800，留余量给裁切）。
    private static let decodeLimit = 2400

    /// 与裁切框一起流动的三档 JPEG 数据。
    private struct TierData: Sendable {
        var original: Data
        var preview: Data
        var thumb: Data
    }

    // MARK: - 入库前的三档

    /// 直接用 `UIImage`（截图、已解码的图）准备三档。
    @MainActor
    static func prepare(image: UIImage, store: MediaStore) throws -> PreparedPhoto {
        let data = try uprightJPEGData(image)
        return try prepare(data: data, store: store)
    }

    /// 图片字节（相册导出的 JPEG/HEIC/PNG）准备三档。
    /// 解码并方向归正后先自动去纯色黑/白边框（B8 `BorderTrimmer`），再生成三档；
    /// 原图与 preview/thumb 共用裁剪后的同一像素边界。
    @MainActor
    static func prepare(data: Data, store: MediaStore) throws -> PreparedPhoto {
        try prepare(data: data, store: store, write: nil)
    }

    /// 可注入三档写入器的内部入口（单测模拟第二/第三档写失败）：
    /// 任一档写入失败时必须删掉已写的前档临时文件（不返回断链路径、不留孤儿 tmp）。
    @MainActor
    static func prepare(data: Data,
                        store: MediaStore,
                        write: (@MainActor (Data, String) throws -> URL)?) throws -> PreparedPhoto {
        let id = UUID().uuidString.lowercased()
        let tier = try preparedTierJPEGs(from: data)
        return try writeTempTiers(tier, id: id, store: store, write: write)
    }

    /// 文件 URL 准备三档（相册选择器给的就是文件 URL）。
    @MainActor
    static func prepare(url: URL, store: MediaStore) throws -> PreparedPhoto {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw AppFailure.invalid
        }
        return try prepare(data: data, store: store)
    }

    // MARK: - 裁切

    /// 按契约签名裁切：`bbox` 为 `[x, y, w, h]`，取值 0..1，原点在左上。
    ///
    /// 契约里这个方法不带 `store`，三档临时文件写到系统临时目录；
    /// 把三个 URL 包进 `PreparedPhoto` 交给 `MediaStore.finalize(prepared:)` 即可入库，
    /// 需要落在 `Media/tmp` 时用带 `store` 的重载。
    static func crop(originalURL: URL, bbox: [Double]) throws -> CroppedPhoto {
        let tier = try croppedTierJPEGs(originalURL: originalURL, bbox: bbox)
        let prefix = "FITDCrop-" + UUID().uuidString.lowercased()
        var written = [URL]()
        do {
            let original = try write(tier.original, name: prefix + "-original")
            written.append(original)
            let preview = try write(tier.preview, name: prefix + "-preview")
            written.append(preview)
            let thumb = try write(tier.thumb, name: prefix + "-thumb")
            written.append(thumb)
            return CroppedPhoto(originalURL: original, previewURL: preview, thumbURL: thumb)
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    /// 与契约版语义相同，但三档直接写进 `store.tmpRoot`，返回的 URL 可直接交给
    /// `MediaStore.finalize(prepared:)`（用新的 id 包一层 `PreparedPhoto` 即可）。
    /// 任一档写失败同样清理已写的前档临时文件（④）。
    @MainActor
    static func crop(originalURL: URL, bbox: [Double], store: MediaStore) throws -> CroppedPhoto {
        let tier = try croppedTierJPEGs(originalURL: originalURL, bbox: bbox)
        let prefix = UUID().uuidString.lowercased()
        let staged = try writeTempTiers(tier, id: prefix, store: store, write: nil)
        return CroppedPhoto(originalURL: staged.originalURL, previewURL: staged.previewURL, thumbURL: staged.thumbURL)
    }

    // MARK: - 后台执行入口（主线程只做文件落地，解码/裁切/编码不占主线程）

    /// 与 `prepare(data:store:)` 结果一致，但把解码、去边、三档编码挪到后台任务；
    /// 主线程只写三档临时文件（避免 CI S5C 这类入库/拆多件流程卡主线程）。
    @MainActor
    static func prepareAsync(data: Data, store: MediaStore) async throws -> PreparedPhoto {
        let tier = try await Task.detached(priority: .userInitiated) {
            try preparedTierJPEGs(from: data)
        }.value
        let id = UUID().uuidString.lowercased()
        return try writeTempTiers(tier, id: id, store: store, write: nil)
    }

    /// `prepare(image:store:)` 的后台版本：方向归正后把去边/三档编码放到后台完成
    /// （`UIImage` 不跨线程传递，方向归正留在主线程；相机路径专用，量小）。
    @MainActor
    static func prepareAsync(image: UIImage, store: MediaStore) async throws -> PreparedPhoto {
        let data = try uprightJPEGData(image)
        return try await prepareAsync(data: data, store: store)
    }

    /// `prepare(url:store:)` 的后台版本：读文件 + 解码 + 三档编码都在后台完成。
    @MainActor
    static func prepareAsync(url: URL, store: MediaStore) async throws -> PreparedPhoto {
        let data = try await Task.detached(priority: .userInitiated) { () -> Data in
            do { return try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw AppFailure.invalid }
        }.value
        return try await prepareAsync(data: data, store: store)
    }

    /// `crop(originalURL:bbox:store:)` 的后台版本：解码/裁切/三档编码挪到后台，主线程只写临时文件。
    @MainActor
    static func cropAsync(originalURL: URL, bbox: [Double], store: MediaStore) async throws -> CroppedPhoto {
        let tier = try await Task.detached(priority: .userInitiated) {
            try croppedTierJPEGs(originalURL: originalURL, bbox: bbox)
        }.value
        let prefix = UUID().uuidString.lowercased()
        let staged = try writeTempTiers(tier, id: prefix, store: store, write: nil)
        return CroppedPhoto(originalURL: staged.originalURL, previewURL: staged.previewURL, thumbURL: staged.thumbURL)
    }

    /// 后台批量预裁切（P3 多件保存 / 拍合照缩略图共用，避免主线程卡顿与每件重复解码）：
    /// 原图只解码一次，再按 `bboxes` 逐个裁出三档临时 JPEG（写到系统临时目录，由 `MediaStore.finalize` 搬走）。
    /// 返回值与 `bboxes` 一一对应；单个框非法 / 过小 / 裁切失败记 `.failure(.invalid)`（与 `crop` 同口径），不抛错。
    static func cropBatch(originalURL: URL, bboxes: [[Double]]) async -> [Result<CroppedPhoto, AppFailure>] {
        await Task.detached(priority: .userInitiated) { () -> [Result<CroppedPhoto, AppFailure>] in
            guard !bboxes.isEmpty else { return [] }
            let data: Data
            do {
                data = try Data(contentsOf: originalURL, options: .mappedIfSafe)
            } catch {
                return Array(repeating: .failure(.invalid), count: bboxes.count)
            }
            let image: CGImage
            do {
                image = try decodedImage(data: data, longEdge: decodeLimit)
            } catch {
                return Array(repeating: .failure(.invalid), count: bboxes.count)
            }
            var results = [Result<CroppedPhoto, AppFailure>]()
            for bbox in bboxes {
                results.append(autoreleasepool { () -> Result<CroppedPhoto, AppFailure> in
                    do {
                        let unit = try clampUnitBox(bbox)
                        let rect = try cropRect(unit: unit, pixelWidth: image.width, pixelHeight: image.height)
                        guard let piece = image.cropping(to: rect),
                              let pieceData = encodeJPEG(piece, quality: 0.95) else {
                            return .failure(.invalid)
                        }
                        let tier = try tierJPEGs(from: pieceData)
                        let prefix = "FITDCrop-" + UUID().uuidString.lowercased()
                        var written = [URL]()
                        do {
                            let original = try write(tier.original, name: prefix + "-original")
                            written.append(original)
                            let preview = try write(tier.preview, name: prefix + "-preview")
                            written.append(preview)
                            let thumb = try write(tier.thumb, name: prefix + "-thumb")
                            written.append(thumb)
                            return .success(CroppedPhoto(originalURL: original,
                                                         previewURL: preview,
                                                         thumbURL: thumb))
                        } catch {
                            for url in written { try? FileManager.default.removeItem(at: url) }
                            return .failure(.invalid)
                        }
                    } catch {
                        return .failure(.invalid)
                    }
                })
            }
            return results
        }.value
    }

    /// `downsampledJPEG(url:edge:quality:)` 的后台版本（识图前降采样不占主线程）。
    static func downsampledJPEGAsync(url: URL, edge: Int, quality: CGFloat) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try downsampledJPEG(url: url, edge: edge, quality: quality)
        }.value
    }

    /// `downsampledJPEG(data:edge:quality:)` 的后台版本。
    static func downsampledJPEGAsync(data: Data, edge: Int = 1024, quality: CGFloat = 0.8) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try downsampledJPEG(data: data, edge: edge, quality: quality)
        }.value
    }

    // MARK: - 三档临时文件写入（失败清理前档）

    /// 依次写 original → preview → thumb 三档临时文件；**任一档失败就删掉已写的前档临时文件**再抛出，
    /// 绝不留下孤儿 tmp 或返回断链路径（④）。
    /// `write` 可注入（`(Data, 档名)`，档名 = original/preview/thumb）；nil 时写 `store.tmpRoot`。
    @MainActor
    private static func writeTempTiers(_ tier: TierData,
                                       id: String,
                                       store: MediaStore,
                                       write: (@MainActor (Data, String) throws -> URL)?) throws -> PreparedPhoto {
        let writer: @MainActor (Data, String) throws -> URL = write ?? { data, suffix in
            try store.writeTempJPEG(data, prefix: id + "-" + suffix)
        }
        var written = [URL]()
        do {
            let original = try writer(tier.original, "original")
            written.append(original)
            let preview = try writer(tier.preview, "preview")
            written.append(preview)
            let thumb = try writer(tier.thumb, "thumb")
            written.append(thumb)
            return PreparedPhoto(id: id, originalURL: original, previewURL: preview, thumbURL: thumb)
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    // MARK: - 单张降采样（识图前用）

    /// 把文件降采样到长边不超过 `edge` 的 JPEG，方向已归正。
    static func downsampledJPEG(url: URL, edge: Int, quality: CGFloat) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw AppFailure.invalid
        }
        return try thumbnailJPEG(source: source, edge: edge, quality: quality)
    }

    /// 把手里的字节降采样到长边不超过 `edge` 的 JPEG，方向已归正。
    static func downsampledJPEG(data: Data, edge: Int = 1024, quality: CGFloat = 0.8) throws -> Data {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw AppFailure.invalid
        }
        return try thumbnailJPEG(source: source, edge: edge, quality: quality)
    }

    // MARK: - 内部：UIImage 归正

    /// 把 `UIImage` 的方向与尺寸先归一：画进不透明上下文，长边不超过 original 档。
    private static func uprightJPEGData(_ image: UIImage) throws -> Data {
        let size = image.size
        guard size.width >= 1, size.height >= 1 else { throw AppFailure.invalid }
        let longSide = max(size.width, size.height)
        let limit = CGFloat(tiers[0].edge)
        let factor = longSide > limit ? limit / longSide : 1
        let target = CGSize(width: max(1, (size.width * factor).rounded()),
                            height: max(1, (size.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let rendered: UIImage = autoreleasepool {
            UIGraphicsImageRenderer(size: target, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
        }
        guard let cgImage = rendered.cgImage, let data = encodeJPEG(cgImage, quality: 0.95) else {
            throw AppFailure.invalid
        }
        return data
    }

    // MARK: - 内部：解码与三档

    /// 只读文件头的宽高比（宽 ÷ 高），不解码。用于 `prepare` 产出的文件，方向已归正。
    static func aspectRatio(url: URL) -> CGFloat? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = info[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 else { return nil }
        return width / height
    }

    /// 从字节解出带方向归正的 CGImage，长边按 `decodeLimit` 收口。
    private static func decodedImage(data: Data, longEdge: Int) throws -> CGImage {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: true]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw AppFailure.invalid
        }
        return try thumbnail(source: source, edge: longEdge)
    }

    /// 缩略图接口解一张，方向已按 EXIF 归正。
    private static func thumbnail(source: CGImageSource, edge: Int) throws -> CGImage {
        let limit = max(16, edge)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AppFailure.invalid
        }
        return image
    }

    /// 缩略一张并编码成 JPEG。
    private static func thumbnailJPEG(source: CGImageSource, edge: Int, quality: CGFloat) throws -> Data {
        try autoreleasepool { () throws -> Data in
            let image = try thumbnail(source: source, edge: edge)
            guard let jpeg = encodeJPEG(image, quality: quality) else { throw AppFailure.invalid }
            return jpeg
        }
    }

    /// 入库前的三档：一份字节解码、方向归正（长边限 2400）→ 去纯色黑/白边框（B8）→
    /// 按裁剪后的同一像素边界产出三档 JPEG 数据（不落盘，隔离性与线程无关）。
    private static func preparedTierJPEGs(from data: Data) throws -> TierData {
        try autoreleasepool { () throws -> TierData in
            let upright = try decodedImage(data: data, longEdge: decodeLimit)
            // B8：在生成三档之前调用 BorderTrimmer.trim；不缩放、不补边。
            let trimmed = BorderTrimmer.trim(upright)
            // 质量经理 B8 建议 S1：没裁的图保持原路径（ImageIO 缩略图，保留源图色彩空间/画质——Display P3 不被压成 sRGB）；
            // 只有真的裁了边的图才走同一边界重出三档。
            guard trimmed.didTrim else { return try tierJPEGs(from: data) }
            return try tierJPEGs(from: trimmed.image)
        }
    }

    /// 从已解码、方向已归正的像素图按既有档位（长边 1800 / 1200 / 320）等比缩放并编码三档；
    /// 小于档位长边的图不放大。质量与档位定义见 `tiers`。
    private static func tierJPEGs(from image: CGImage) throws -> TierData {
        try autoreleasepool { () throws -> TierData in
            var collected: [String: Data] = [:]
            for tier in tiers {
                let scaled = try scaledImage(image, longEdge: tier.edge)
                guard let jpeg = encodeJPEG(scaled, quality: tier.quality) else { throw AppFailure.invalid }
                collected[tier.name] = jpeg
            }
            guard let original = collected["original"],
                  let preview = collected["preview"],
                  let thumb = collected["thumb"] else {
                throw AppFailure.invalid
            }
            return TierData(original: original, preview: preview, thumb: thumb)
        }
    }

    /// 按长边等比缩小（不放大），与既有的三档像素档位一致。
    private static func scaledImage(_ image: CGImage, longEdge: Int) throws -> CGImage {
        let width = image.width
        let height = image.height
        let longSide = max(width, height)
        guard longSide > longEdge, longEdge > 0 else { return image }
        let factor = CGFloat(longEdge) / CGFloat(longSide)
        let targetWidth = max(1, Int((CGFloat(width) * factor).rounded()))
        let targetHeight = max(1, Int((CGFloat(height) * factor).rounded()))
        // 质量经理 B8 建议 S1：缩放重绘时沿用源图色彩空间（RGB 类；如 Display P3），缺失/非 RGB 才回退 sRGB。
        let colorSpace: CGColorSpace
        if let existing = image.colorSpace, existing.model == .rgb {
            colorSpace = existing
        } else if let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
            colorSpace = srgb
        } else {
            throw AppFailure.invalid
        }
        guard let context = CGContext(data: nil,
                                      width: targetWidth,
                                      height: targetHeight,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AppFailure.invalid
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let scaled = context.makeImage() else { throw AppFailure.invalid }
        return scaled
    }

    /// 同一份字节产出三档 JPEG 数据（裁切路径沿用，不重复去边；不落盘，隔离性与线程无关）。
    private static func tierJPEGs(from data: Data) throws -> TierData {
        try autoreleasepool { () throws -> TierData in
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: true]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                throw AppFailure.invalid
            }
            var collected: [String: Data] = [:]
            for tier in tiers {
                let image = try thumbnail(source: source, edge: tier.edge)
                guard let jpeg = encodeJPEG(image, quality: tier.quality) else { throw AppFailure.invalid }
                collected[tier.name] = jpeg
            }
            guard let original = collected["original"],
                  let preview = collected["preview"],
                  let thumb = collected["thumb"] else {
                throw AppFailure.invalid
            }
            return TierData(original: original, preview: preview, thumb: thumb)
        }
    }

    /// 裁切后重新产出三档数据：先裁出整块像素再逐档缩放。
    private static func croppedTierJPEGs(originalURL: URL, bbox: [Double]) throws -> TierData {
        let unit = try clampUnitBox(bbox)
        let data: Data
        do {
            data = try Data(contentsOf: originalURL, options: .mappedIfSafe)
        } catch {
            throw AppFailure.invalid
        }
        return try autoreleasepool { () throws -> TierData in
            let image = try decodedImage(data: data, longEdge: decodeLimit)
            let rect = try cropRect(unit: unit, pixelWidth: image.width, pixelHeight: image.height)
            guard let piece = image.cropping(to: rect),
                  let pieceData = encodeJPEG(piece, quality: 0.95) else {
                throw AppFailure.invalid
            }
            return try tierJPEGs(from: pieceData)
        }
    }

    // MARK: - 内部：裁切框

    /// 与编辑器 `CropBox.clamp` 同一语义：起点压回 0...0.95，边长至少 0.05 且不出画布。
    private static func clampUnitBox(_ bbox: [Double]) throws -> [Double] {
        guard bbox.count == 4, bbox.allSatisfy({ $0.isFinite }) else { throw AppFailure.invalid }
        let x = min(0.95, max(0, bbox[0]))
        let y = min(0.95, max(0, bbox[1]))
        let width = min(1 - x, max(0.05, bbox[2]))
        let height = min(1 - y, max(0.05, bbox[3]))
        return [x, y, width, height]
    }

    /// 把归一化裁切框换算成像素矩形：全部取整、夹在边界内，且边长不小于 16 像素。
    private static func cropRect(unit: [Double], pixelWidth: Int, pixelHeight: Int) throws -> CGRect {
        guard pixelWidth > 0, pixelHeight > 0 else { throw AppFailure.invalid }
        let width = Double(pixelWidth)
        let height = Double(pixelHeight)
        let left = min(max(0, (unit[0] * width).rounded()), width - 1)
        let top = min(max(0, (unit[1] * height).rounded()), height - 1)
        let maxWidth = width - left
        let maxHeight = height - top
        let cropWidth = min(max(1, (unit[2] * width).rounded()), maxWidth)
        let cropHeight = min(max(1, (unit[3] * height).rounded()), maxHeight)
        guard cropWidth >= minimumCropEdge, cropHeight >= minimumCropEdge else {
            throw AppFailure.invalid
        }
        return CGRect(x: left, y: top, width: cropWidth, height: cropHeight)
    }

    // MARK: - 内部：编码与落盘

    /// 用 `ImageIO` 编 JPEG，质量可控。
    /// 补算比对用指纹，保留原预览图和缩略图。
    static func blackBorderPhotoPrint(preview: URL) -> PhotoPrint? {
        guard let source = CGImageSourceCreateWithURL(preview as CFURL, nil),
              let image = try? thumbnail(source: source, edge: 1200) else { return nil }
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        func isBlack(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return max(bytes[offset], max(bytes[offset + 1], bytes[offset + 2])) <= 32
        }
        func blackRow(_ y: Int) -> Bool {
            var noise = 0
            for x in 0..<width where !isBlack(x, y) {
                noise += 1
                if noise > width / 100 { return false }
            }
            return true
        }
        func blackColumn(_ x: Int) -> Bool {
            var noise = 0
            for y in 0..<height where !isBlack(x, y) {
                noise += 1
                if noise > height / 100 { return false }
            }
            return true
        }
        var left = 0, right = width, top = 0, bottom = height
        while top < bottom && blackRow(top) { top += 1 }
        while top < bottom && blackRow(bottom - 1) { bottom -= 1 }
        guard top < bottom else { return nil }
        while left < right && blackColumn(left) { left += 1 }
        while left < right && blackColumn(right - 1) { right -= 1 }
        guard left < right, left > 0 || top > 0 || right < width || bottom < height,
              let cropped = image.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)),
              let scaled = try? scaledImage(cropped, longEdge: 320),
              let compressed = encodeJPEG(scaled, quality: 0.78),
              let decoded = try? decodedImage(data: compressed, longEdge: 320) else { return nil }
        return PhotoPrint(image: decoded)
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination), buffer.length > 0 else { return nil }
        return buffer as Data
    }

    private static func write(_ data: Data, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".jpg")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw AppFailure.invalid
        }
        return url
    }
}
