import Foundation
import CoreGraphics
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
/// - 前景实例：`VNGenerateForegroundInstanceMaskRequest`（iOS 17+），扫描标签图求框并合并相邻的一双鞋，
///   把相交（留 2% 间隙）的包围盒并成簇，**独立簇 ≥ 2** 才算多件平铺（不是数一个簇里的框数）。
struct VisionMultiFlatDetector: LocalMultiFlatDetector {
    func isMultiFlat(imageData: Data) async -> Bool {
        guard #available(iOS 17.0, *) else { return false }
        guard let cgImage = try? ForegroundBoxes.uprightImage(imageData) else { return false }
        return Self.detect(cgImage)
    }

    @available(iOS 17.0, *)
    private static func detect(_ cgImage: CGImage) -> Bool {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        do { try handler.perform([humans]) } catch { return false }
        if let results = humans.results, !results.isEmpty { return false }

        guard let boxes = try? ForegroundBoxes.detect(cgImage) else { return false }
        return MultiFlatGeometry.isMultiFlat(boxes)
    }
}

/// 前景实例框的簇分析（可单测的纯函数）。
///
/// 复审 ②：判定看的是**独立簇的个数**，不是「最大簇里装了几个框」——
/// 两件衣服叠在一起仍然只是一团，不能因为那团里有 2 个框就判成多件平铺。
/// 相交（含 2% 间隙）的框合并成同一簇；≥ 2 个互不相连的簇才算「多件平铺」。
enum MultiFlatGeometry {
    /// 两个框之间允许的贴合间隙（相对图宽/高的比例）。
    static let gap: CGFloat = 0.02

    /// 合并相交框后剩下的独立簇个数；空输入为 0，单框为 1。
    static func independentClusterCount(_ boxes: [CGRect]) -> Int {
        guard !boxes.isEmpty else { return 0 }
        var parent = Array(boxes.indices)

        func find(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }

        func union(_ lhs: Int, _ rhs: Int) {
            let left = find(lhs), right = find(rhs)
            if left != right { parent[right] = left }
        }

        for lhs in boxes.indices {
            for rhs in boxes.indices where rhs > lhs && touches(boxes[lhs], boxes[rhs]) {
                union(lhs, rhs)
            }
        }
        return Set(boxes.indices.map(find)).count
    }

    /// B9 判定：至少有 2 个相互分离的前景实例。
    static func isMultiFlat(_ boxes: [CGRect]) -> Bool {
        independentClusterCount(boxes) >= 2
    }

    /// 两个框相交或间隙 ≤ `gap` 时算同一簇。
    static func touches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        lhs.insetBy(dx: -gap, dy: -gap).intersects(rhs)
    }
}
