import Foundation
import UIKit
import Vision

/// 「无人物的多件平铺合照」本机判断（B9 第 5 点本机提示）。
///
/// 只做提示、不自动改去向，也不调用云端分类；协议可注入，界面验收用 fixture 替身，
/// 真实检测器的召回/误报只在「已启用」时由单独单测与真机冒烟验证。
protocol LocalMultiFlatDetector: Sendable {
    func isMultiFlat(imageData: Data) async -> Bool
}

enum LocalMultiFlatConfig {
    /// 启用门槛（规格 B9）：`OOTD-testdata/group/` 召回 ≥ 5/6 且 `inspiration/` 误报 0。
    ///
    /// 本版尚未在真机上实测到达标线，因此保持关闭：不出现提示条，只保留「拆多件」手动出口。
    /// 实测达标后把这里改成 true（并保留 `VisionMultiFlatDetector` 不变的实现）。
    static let enabled = false
}

/// 本机实现：Vision 人体检测无人物，且前景实例分割给出 ≥ 2 个相互分离的前景实例。
///
/// - 人体检测：`VNDetectHumanRectanglesRequest`（全身/半身都算），命中即判「不是多件平铺」。
/// - 前景实例：`VNGenerateForegroundInstanceMaskRequest`（iOS 17+），逐实例生成掩码求包围盒，
///   把互不重叠（留 2% 间隙）的包围盒聚成簇，最大簇 ≥ 2 才算多件平铺。
struct VisionMultiFlatDetector: LocalMultiFlatDetector {
    func isMultiFlat(imageData: Data) async -> Bool {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else { return false }
        guard #available(iOS 17.0, *) else { return false }
        return Self.detect(cgImage)
    }

    @available(iOS 17.0, *)
    private static func detect(_ cgImage: CGImage) -> Bool {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        do { try handler.perform([humans]) } catch { return false }
        if let results = humans.results, !results.isEmpty { return false }

        let maskRequest = VNGenerateForegroundInstanceMaskRequest()
        do { try handler.perform([maskRequest]) } catch { return false }
        guard let observation = maskRequest.results?.first,
              observation.allInstances.count >= 2 else { return false }

        var boxes = [CGRect]()
        for index in observation.allInstances {
            // 单个实例生成一次掩码，求它的归一化包围盒；生成失败就跳过该实例。
            guard let buffer = try? observation.generateScaledMaskForImage(forInstances: IndexSet(integer: index),
                                                                           from: handler),
                  let box = foregroundBox(buffer) else { continue }
            boxes.append(box)
            if boxes.count >= 12 { break }
        }
        return separatedCluster(boxes) >= 2
    }

    /// 单实例掩码（单通道，32 位浮点或 8 位）→ 归一化包围盒；整张掩码都空时给 nil。
    private static func foregroundBox(_ buffer: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, bytesPerRow > 0,
              let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerPixel = bytesPerRow / width
        guard bytesPerPixel == 1 || bytesPerPixel >= 4 else { return nil }
        let step = 4
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in stride(from: 0, to: height, by: step) {
            let row = base.advanced(by: y * bytesPerRow)
            for x in stride(from: 0, to: width, by: step) {
                let foreground: Bool
                if bytesPerPixel >= 4 {
                    foreground = row.assumingMemoryBound(to: Float32.self)[x] > 0.5
                } else {
                    foreground = row.assumingMemoryBound(to: UInt8.self)[x] > 127
                }
                if foreground {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: CGFloat(minX) / CGFloat(width),
                      y: CGFloat(minY) / CGFloat(height),
                      width: CGFloat(maxX - minX + 1) / CGFloat(width),
                      height: CGFloat(maxY - minY + 1) / CGFloat(height))
    }

    /// 最大「互不重叠」簇的实例数：两两相交（含 2% 间隙）的框算同一簇。
    private static func separatedCluster(_ boxes: [CGRect]) -> Int {
        guard !boxes.isEmpty else { return 0 }
        var clusters = [[CGRect]]()
        for box in boxes {
            var merged = [box]
            var remaining = [[CGRect]]()
            for cluster in clusters {
                if cluster.contains(where: { overlaps($0, box) }) {
                    merged.append(contentsOf: cluster)
                } else {
                    remaining.append(cluster)
                }
            }
            remaining.append(merged)
            clusters = remaining
        }
        return clusters.map(\.count).max() ?? 0
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let gap: CGFloat = 0.02
        return a.insetBy(dx: -gap, dy: -gap).intersects(b)
    }
}