import CoreGraphics
import Foundation

/// B8 存图自动去纯色黑/白边框（`docs/ootd-v2.3-spec.md` B8）。
///
/// 纯 CoreGraphics、无 UIKit 依赖、无全局状态，可直接单测。
///
/// 调用约定：
/// - 入参是**方向已归正**的 `CGImage`（`ImagePipeline` 解码时用 ImageIO 缩略图接口顺带归正，
///   并把长边限制在 2400）；本类型不再缩放、不补边，所有像素阈值与长度都按入参像素计。
/// - 需要裁剪时对入参做一次 `cropping(to:)`，返回的同一像素边界再交给后续三档
///   （original 1800 / preview 1200 / thumb 320）共用，不会二次缩放或补边。
///
/// 算法（规格 B8 第 1–8 条；2026-12-17 定稿：3b 只用于上下两边）：
/// 1. 直接在像素上扫描；黑边 `max(r,g,b) ≤ 10`、白边 `min(r,g,b) ≥ 245`。
/// 2. 3a 纯行/列：`{近黑, 近白}` 占比 ≥ 99%（近白为主的白色细带要求近白 ≥ 99.5%），
///    且忽略其它像素后黑/白连续段 ≤ 3（允许「白|黑|白」这类混合边角部）。
/// 3. 3b 带小元素的边框带（状态栏 / Home 横条等）——**只用于上下两边**；左右竖边不启用 3b，
///    只按 3a 纯列判定。贴边第一行必须是纯行；从边缘向内，只要主色（贴边纯行的颜色）占比 ≥ 80%
///    就并入候选带；带内非主色像素为元素像素。元素像素 8 连通成块：每块沿边外接长度
///    ≤ 该边长度 25%，且内侧缘离带内侧边界 ≥ 2px；元素总面积 ≤ 带面积 25%。
///    不满足退回只取 3a 的纯行/纯列部分。
/// 4. 分界条件：3a 看连续纯行之后第一行的 `{近黑, 近白}` 占比 < 50%；3b 看候选带之后
///    第一行的主色占比 < 50%。白底棚拍、同色页面、深色内容都靠这条不裁。
/// 5. 每条边宽度 ≥ 8px 且 ≤ 该方向尺寸的 25% 才动手，超过 25% 整条边视为内容。
/// 6. 最多 4 轮迭代（每轮四边各自判定、裁完重新检测），无新增裁剪即停。
/// 7. 裁后剩余面积 ≥ 原图 50% 且宽高 ≥ 16px，否则整张放弃（防全黑/全白图）。
/// 8. 不缩放、不补边：同一像素边界在原图上 `cropping(to:)`。
///
/// 目标句「已知限制」（主人 2026-12-17 确认；规格验收 17 的已知预期，不是缺陷，宁可少裁不误裁）：
/// ① 深色内容 + 纯色边框（夜景照、深色界面截屏）：内侧首行主色占比 ≥ 50%，分界条件不满足 → **不裁**；
/// ② 深色模式状态栏常不是纯黑（如 `#1C1C1E`，max = 28 > 10）：贴边行不满足纯行条件，
///    整条带不进入 3b → **不裁**；
/// ③ 常见 App 截屏状态栏紧接同色页面（白色状态栏 + 白色页面、深色状态栏 + 深色页面）：
///    候选带之后第一行主色占比 ≥ 50%，分界条件不满足 → **不裁**。
/// 总结：宁可少裁不误裁。白底单品图（背景仍有大片近白）、白色褶皱床单、深色实景背景都不会被裁。
enum BorderTrimmer {

    /// 去边结果。
    struct Result {
        /// 裁后的原图像素图；未裁剪（或按第 7 条整张放弃）时等于入参本身。
        let image: CGImage
        /// 保留区域（原图像素坐标，原点左上）。
        let cropRect: CGRect
        /// 是否真的发生了裁剪。
        let didTrim: Bool
    }

    // MARK: - 规格阈值

    /// 近黑：`max(r,g,b) ≤ 10`。
    private static let nearBlackMax = 10
    /// 近白：`min(r,g,b) ≥ 245`。
    private static let nearWhiteMin = 245
    /// 3a 纯行：`{近黑, 近白}` 占比 ≥ 99%。
    private static let pureCoveragePercent = 99
    /// 白色细带保护：近白为主的纯行要求近白占比 ≥ 99.5%。
    private static let whitePurePermille = 995
    /// 单色段上限（「白|黑|白」= 3 段）。
    private static let maxColorSegments = 3
    /// 3b 候选带：主色占比 ≥ 80%。
    private static let bandMainCoveragePercent = 80
    /// 分界条件：第一行非边框行的边框色 / 主色占比必须 < 50%。
    private static let boundaryCoveragePercent = 50
    /// 3b 单块沿边外接长度 ≤ 该边长度 25%。
    private static let smallElementMaxWidthPercent = 25
    /// 3b 元素像素总数 ≤ 带面积 25%。
    private static let smallElementMaxAreaPercent = 25
    /// 3b 元素块内侧缘离带内侧边界 ≥ 2px。
    private static let minInnerClearance = 2
    /// 每条边边框宽度 ≥ 8px 才动手。
    private static let minBorderWidth = 8
    /// 每条边边框宽度 ≤ 该方向尺寸的 25%，超过视为内容。
    private static let maxBorderPercent = 25
    /// 最多迭代 4 轮。
    private static let maxRounds = 4
    /// 裁后剩余面积 ≥ 原图 50%。
    private static let minRemainingAreaPercent = 50
    /// 裁后宽高 ≥ 16px。
    private static let minRemainingEdge = 16

    // MARK: - 内部类型

    private enum Edge {
        case top, bottom, left, right

        /// 3b（带小元素的边框带）只用于上下两边（状态栏 / 底部导航条）；
        /// 左右竖边不启用 3b，只按 3a 纯列条件处理（2026-12-17 定稿）。
        var allowsElementBand: Bool {
            switch self {
            case .top, .bottom: return true
            case .left, .right: return false
            }
        }
    }

    /// 像素分类：0 其它（内容/元素）、1 近黑、2 近白。
    private static let classOther: UInt8 = 0
    private static let classBlack: UInt8 = 1
    private static let classWhite: UInt8 = 2

    /// 当前保留区域（含端点，原图像素坐标，原点左上）。
    private struct Rect {
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int

        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
    }

    /// 一行/列的统计量。
    private struct LineStats {
        let black: Int
        let white: Int
        /// 忽略既非近黑也非近白的像素后，黑/白连续段数（「白|黑|白」= 3 段）。
        let segments: Int

        var borderPixels: Int { black + white }
    }

    // MARK: - 入口

    /// 对方向归正后的 `CGImage` 去纯色黑/白边框（上下边含带少量系统界面元素的边框带）。
    ///
    /// - Parameter image: 方向已归正的像素图；`ImagePipeline` 传入的是长边 ≤ 2400 的解码结果。
    /// - Returns: 裁剪结果；未裁剪时 `image` 与入参相同、`cropRect` 为整图、`didTrim == false`。
    static func trim(_ image: CGImage) -> Result {
        let width = image.width
        let height = image.height
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        let unchanged = Result(image: image, cropRect: fullRect, didTrim: false)
        guard width >= 2, height >= 2, let pixels = pixelClasses(of: image) else {
            return unchanged
        }

        var rect = Rect(minX: 0, minY: 0, maxX: width - 1, maxY: height - 1)
        let originalArea = width * height

        // 6. 最多 4 轮：每轮四边各自判定，裁完重新检测；无新增裁剪即停。
        for _ in 0..<maxRounds {
            let top = trimWidth(for: .top, in: rect, pixels: pixels, imageWidth: width)
            let bottom = trimWidth(for: .bottom, in: rect, pixels: pixels, imageWidth: width)
            let left = trimWidth(for: .left, in: rect, pixels: pixels, imageWidth: width)
            let right = trimWidth(for: .right, in: rect, pixels: pixels, imageWidth: width)
            if top == 0 && bottom == 0 && left == 0 && right == 0 { break }

            let next = Rect(minX: rect.minX + left,
                            minY: rect.minY + top,
                            maxX: rect.maxX - right,
                            maxY: rect.maxY - bottom)
            // 7. 剩余面积 ≥ 原图 50%、宽高 ≥ 16px，否则整张放弃（防全黑/全白图）。
            guard next.width >= minRemainingEdge,
                  next.height >= minRemainingEdge,
                  next.width * next.height * 100 >= originalArea * minRemainingAreaPercent else {
                return unchanged
            }
            rect = next
        }

        if rect.minX == 0 && rect.minY == 0 && rect.maxX == width - 1 && rect.maxY == height - 1 {
            return unchanged
        }
        // 8. 同一像素边界在原图上 cropping(to:)，不缩放、不补边。
        let cropRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        guard let cropped = image.cropping(to: cropRect) else { return unchanged }
        return Result(image: cropped, cropRect: cropRect, didTrim: true)
    }

    // MARK: - 单边判定

    /// 计算某条边要裁掉的像素宽度；返回 0 表示不裁。
    private static func trimWidth(for edge: Edge,
                                  in rect: Rect,
                                  pixels: [UInt8],
                                  imageWidth: Int) -> Int {
        let perpendicular = perpendicularLength(of: edge, in: rect)
        let along = alongLength(of: edge, in: rect)
        guard perpendicular > 0, along > 0 else { return 0 }

        // 3b 前提：贴边第一行必须是纯行（3a）。
        let first = lineStats(edge, r: 0, in: rect, pixels: pixels, imageWidth: imageWidth)
        guard isPureLine(first, length: along) else { return 0 }
        let mainClass: UInt8 = first.black >= first.white ? classBlack : classWhite

        // 3a：从边缘向内连续的纯行/列。
        var pureEnd = 0
        var r = 0
        while r < perpendicular {
            let stats = r == 0 ? first : lineStats(edge, r: r, in: rect, pixels: pixels, imageWidth: imageWidth)
            if !isPureLine(stats, length: along) { break }
            pureEnd = r + 1
            r += 1
        }

        // 3b 仅用于上下两边（状态栏 / 底部导航条）；左右竖边只按 3a 纯列判定。
        if edge.allowsElementBand {
            // 候选带——从边缘向内，主色占比 ≥ 80% 的连续行。
            var bandEnd = 0
            r = 0
            while r < perpendicular {
                let stats = r == 0 ? first : lineStats(edge, r: r, in: rect, pixels: pixels, imageWidth: imageWidth)
                let mainCount = mainClass == classBlack ? stats.black : stats.white
                if mainCount * 100 >= along * bandMainCoveragePercent {
                    bandEnd = r + 1
                    r += 1
                } else {
                    break
                }
            }

            // 3b 认定：小元素判据 + 分界条件（下一条线主色占比 < 50%）+ 宽度限制。
            if bandEnd >= minBorderWidth,
               bandEnd * 100 <= perpendicular * maxBorderPercent,
               bandEnd < perpendicular {
                let boundary = lineStats(edge, r: bandEnd, in: rect, pixels: pixels, imageWidth: imageWidth)
                let boundaryMain = mainClass == classBlack ? boundary.black : boundary.white
                if boundaryMain * 100 < along * boundaryCoveragePercent,
                   hasOnlySmallElements(edge: edge,
                                        bandEnd: bandEnd,
                                        mainClass: mainClass,
                                        along: along,
                                        in: rect,
                                        pixels: pixels,
                                        imageWidth: imageWidth) {
                    return bandEnd
                }
            }
        }

        // 不满足 3b（或左右竖边不启用 3b）则退回只取 3a 的纯行/纯列部分，再按第 4 条分界条件判定
        //（紧接纯行的第一行 `{近黑, 近白}` 占比必须 < 50%）。
        if pureEnd >= minBorderWidth,
           pureEnd * 100 <= perpendicular * maxBorderPercent,
           pureEnd < perpendicular {
            let boundary = lineStats(edge, r: pureEnd, in: rect, pixels: pixels, imageWidth: imageWidth)
            if boundary.borderPixels * 100 < along * boundaryCoveragePercent {
                return pureEnd
            }
        }
        return 0
    }

    // MARK: - 3a 纯行

    /// 3a 纯行判定：`{近黑, 近白}` 占比 ≥ 99%，至多 3 段单色段；
    /// 近白保护：近白多于近黑的行（白色细带/白底）要求近白占比 ≥ 99.5%。
    private static func isPureLine(_ stats: LineStats, length: Int) -> Bool {
        guard stats.borderPixels * 100 >= length * pureCoveragePercent else { return false }
        if stats.white > 0, stats.white > stats.black,
           stats.white * 1000 < length * whitePurePermille {
            return false
        }
        return stats.segments <= maxColorSegments
    }

    // MARK: - 3b 小元素判据（只用于上下两边的候选带）

    /// 3b 候选带的「小元素」判据：
    /// ① 元素像素（带内非主色）8 连通成块，每块沿边外接长度 ≤ 该边长度 25%，
    ///    且块的内侧缘离带内侧边界 ≥ 2px；
    /// ② 元素像素总数 ≤ 带面积 25%。
    ///
    /// 坐标说明：`r` 从贴边向外向内数（0 = 最外一行/列，`bandEnd - 1` = 带最内侧一行/列），
    /// `s` 沿边方向（0..<along）。带内侧边界在 `r == bandEnd` 处；
    /// 「块的内侧缘离带内侧边界 ≥ 2px」即 `bandEnd - 1 - maxR >= 2`。
    private static func hasOnlySmallElements(edge: Edge,
                                             bandEnd: Int,
                                             mainClass: UInt8,
                                             along: Int,
                                             in rect: Rect,
                                             pixels: [UInt8],
                                             imageWidth: Int) -> Bool {
        let rows = bandEnd
        let cols = along
        let area = rows * cols
        guard area > 0 else { return false }

        var isElement = [Bool](repeating: false, count: area)
        var elementCount = 0
        for r in 0..<rows {
            let rowBase = r * cols
            for s in 0..<cols {
                let value = pixels[pixelIndex(edge: edge, r: r, s: s, in: rect, imageWidth: imageWidth)]
                if value != mainClass {
                    isElement[rowBase + s] = true
                    elementCount += 1
                }
            }
        }

        // ② 元素像素总数 ≤ 带面积 25%。
        guard elementCount * 100 <= area * smallElementMaxAreaPercent else { return false }
        guard elementCount > 0 else { return true }

        // ① 8 连通块逐个检查。
        var visited = [Bool](repeating: false, count: area)
        var stack: [Int] = []
        for start in 0..<area where isElement[start] && !visited[start] {
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            visited[start] = true
            var maxR = start / cols
            var minS = start % cols
            var maxS = minS

            while let current = stack.popLast() {
                let cr = current / cols
                let cs = current % cols
                if cr > maxR { maxR = cr }
                if cs < minS { minS = cs }
                if cs > maxS { maxS = cs }
                let r0 = max(0, cr - 1)
                let r1 = min(rows - 1, cr + 1)
                let s0 = max(0, cs - 1)
                let s1 = min(cols - 1, cs + 1)
                for nr in r0...r1 {
                    let nextBase = nr * cols
                    for ns in s0...s1 {
                        let next = nextBase + ns
                        if isElement[next], !visited[next] {
                            visited[next] = true
                            stack.append(next)
                        }
                    }
                }
            }

            // 沿边外接长度 ≤ 该边长度 25%。
            let extentAlong = maxS - minS + 1
            guard extentAlong * 100 <= along * smallElementMaxWidthPercent else { return false }
            // 内侧缘离带内侧边界 ≥ 2px。
            guard rows - 1 - maxR >= minInnerClearance else { return false }
        }
        return true
    }

    // MARK: - 行/列几何与统计

    private static func perpendicularLength(of edge: Edge, in rect: Rect) -> Int {
        switch edge {
        case .top, .bottom: return rect.height
        case .left, .right: return rect.width
        }
    }

    private static func alongLength(of edge: Edge, in rect: Rect) -> Int {
        switch edge {
        case .top, .bottom: return rect.width
        case .left, .right: return rect.height
        }
    }

    /// 从该边向内第 `r` 行（列）、沿边第 `s` 个像素在整图行优先像素数组里的下标（原点左上）。
    private static func pixelIndex(edge: Edge,
                                   r: Int,
                                   s: Int,
                                   in rect: Rect,
                                   imageWidth: Int) -> Int {
        switch edge {
        case .top:
            return (rect.minY + r) * imageWidth + (rect.minX + s)
        case .bottom:
            return (rect.maxY - r) * imageWidth + (rect.minX + s)
        case .left:
            return (rect.minY + s) * imageWidth + (rect.minX + r)
        case .right:
            return (rect.minY + s) * imageWidth + (rect.maxX - r)
        }
    }

    private static func lineStats(_ edge: Edge,
                                  r: Int,
                                  in rect: Rect,
                                  pixels: [UInt8],
                                  imageWidth: Int) -> LineStats {
        let along = alongLength(of: edge, in: rect)
        var black = 0
        var white = 0
        var segments = 0
        var lastBorderClass = classOther
        for s in 0..<along {
            let value = pixels[pixelIndex(edge: edge, r: r, s: s, in: rect, imageWidth: imageWidth)]
            if value == classBlack {
                black += 1
                if lastBorderClass != classBlack {
                    segments += 1
                    lastBorderClass = classBlack
                }
            } else if value == classWhite {
                white += 1
                if lastBorderClass != classWhite {
                    segments += 1
                    lastBorderClass = classWhite
                }
            }
        }
        return LineStats(black: black, white: white, segments: segments)
    }

    // MARK: - 像素分类

    /// 把 `CGImage` 画进 sRGB 位图并逐像素分类成 `[UInt8]`（行优先，原点左上）。
    ///
    /// 透明像素先铺白再画，避免透明 PNG 的透明边被误当近黑。返回 `nil` 时调用方原样返回。
    private static func pixelClasses(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data: base,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                return false
            }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var classes = [UInt8](repeating: classOther, count: width * height)
        for y in 0..<height {
            let pixelRow = y * bytesPerRow
            let classRow = y * width
            for x in 0..<width {
                let offset = pixelRow + x * 4
                let red = Int(pixels[offset])
                let green = Int(pixels[offset + 1])
                let blue = Int(pixels[offset + 2])
                if max(red, max(green, blue)) <= nearBlackMax {
                    classes[classRow + x] = classBlack
                } else if min(red, min(green, blue)) >= nearWhiteMin {
                    classes[classRow + x] = classWhite
                }
            }
        }
        return classes
    }
}
