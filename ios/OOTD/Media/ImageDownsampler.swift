import Foundation
import UIKit
import ImageIO
import CoreTransferable
import UniformTypeIdentifiers

/// 相册选择器的取图载体：把选中的文件复制到临时目录，放手后自己清理。
struct PickedPhoto: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.copyItem(at: file.file, to: copy)
            return Self(url: copy)
        }
    }
}

/// 轻量降采样：EXIF 方向归正后输出 JPEG。
///
/// 真正的实现都在 `ImagePipeline` 里，这里只留相册取图会用到的两个入口，
/// 不再带 multipart 打包与任何网络代码。
enum ImageDownsampler {

    /// 把文件降采样到长边不超过 `edge` 的 JPEG（方向已归正）。
    static func jpeg(_ url: URL, edge: Int = 1800, quality: CGFloat = 0.82) throws -> Data {
        try ImagePipeline.downsampledJPEG(url: url, edge: edge, quality: quality)
    }

    /// 把字节降采样到长边不超过 `edge` 的 JPEG，识图上送前用（默认 1024）。
    static func jpeg(_ data: Data, edge: Int = 1024, quality: CGFloat = 0.8) throws -> Data {
        try ImagePipeline.downsampledJPEG(data: data, edge: edge, quality: quality)
    }
}