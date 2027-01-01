import XCTest
import CoreGraphics
import ImageIO
import Foundation
@testable import OOTD

/// B8 补充真图测试：规格 B8 验收 5、12–14（含右侧镜像）。
///
/// **私有素材不入库**：本文件只用本机 `OOTD-testdata` 里的真图（`similar/screenshots/`、`wardrobe/`），
/// 不复制任何图片或清单进仓库。素材根目录解析顺序：
/// 1. 环境变量 `FITD_PRIVATE_TESTDATA` 指向的目录；
/// 2. 未提供 → `throw XCTSkip("private testdata unavailable（仅本地/已授权环境）")`。
/// CI（无本机 testdata、未设环境变量）自动 skip，不红；本地/已授权环境实跑。
///
/// 与 `BorderTrimmerTests`（23 个纯合成用例）互补，不重复：
/// - 验收 5：`similar/screenshots/` 5 张真图逐张原样不裁（`didTrim == false`、宽高不变）；
///   同 5 张各加 60px 合成纯黑 / 纯白边框 → 裁回原尺寸；`wardrobe/` 按文件名排序前 5 张 → 不裁。
/// - 验收 12–14：`similar/screenshots/截图_02.png`（1256×2720）等比缩放到宽 1170
///   （高 = 2720 × 1170 / 1256 ≈ 2533.76 → 取整 2534，与断言一致）作内容基底，
///   叠加 132px 顶带 + 34px 底带 + 134×5 Home 横条与状态栏元素：
///   12 黑色状态栏 + 小元素；13 白色状态栏 + 深色元素；14 顶带内加 3 个小词；
///   14 可选：元素超限大块 → 退回 3a，只裁底带 34px、不吞内容；
///   附加：顶带元素布局左右镜像（黑/白）与整图水平翻转（仍只走上下边 3b）。
/// - 右侧镜像（2026-12-17 澄清口径）：**左侧竖边带小色块（应不裁）的水平镜像** →
///   右侧竖边带小色块同样不裁（左右含小色块均保留；左右竖边不启用 3b，只按 3a 纯列判定，
///   不把上下边 3b 旋转后套用到左右边）；**纯色左右边仍由 3a 裁掉**。
/// 元素布局按 1170 宽写死（单行元素最多 228px = 19.5% < 20%，总面积约 13.5% 带面积 ≤ 25%，
/// 单块最宽 120px ≤ 25% × 1170 = 292.5px，离带内侧边界 ≥ 6px ≥ 2px）。
final class BorderTrimmerPrivateFixtureTests: XCTestCase {

    private static let skipMessage = "private testdata unavailable（仅本地/已授权环境）"
    private static let baseWidth = 1170
    private static let baseHeight = 2534
    private static let topBandHeight = 132
    private static let bottomBandHeight = 34

    // MARK: - 验收 5：真图（screenshots / wardrobe）

    func testPrivateScreenshotsAreNotTrimmed() throws {
        // 5 张「仿截图」真图本身四边没有纯色边框 → 逐张原样保留（didTrim == false、宽高不变）。
        let dir = try screenshotDirectory()
        let names = try pngNames(in: dir)
        XCTAssertEqual(names.count, 5, "similar/screenshots 应有 5 张真图")
        let expectedSizes: [String: (width: Int, height: Int)] = [
            "截图_01.png": (1066, 2312),
            "截图_02.png": (1256, 2720),
            "截图_03.png": (1256, 2720),
            "截图_04.png": (1256, 2720),
            "截图_05.png": (1256, 2720),
        ]
        for name in names {
            let image = try loadPNG(dir.appendingPathComponent(name))
            guard let expected = expectedSizes[name] else {
                XCTFail("未登记的 screenshots 素材：\(name)")
                continue
            }
            XCTAssertEqual(image.width, expected.width, "\(name) 宽度")
            XCTAssertEqual(image.height, expected.height, "\(name) 高度")
            assertUnchanged(image, "\(name) 真图不应被裁")
        }
    }

    func testPrivateScreenshotsWithSyntheticBordersTrimBackToOriginalSize() throws {
        // 同 5 张真图，每张各加 60px 纯黑 / 纯白合成边框 → 裁回原尺寸（cropRect 精确为 (60,60,W,H)）。
        let dir = try screenshotDirectory()
        let names = try pngNames(in: dir)
        XCTAssertEqual(names.count, 5, "similar/screenshots 应有 5 张真图")
        let border = 60
        let variants: [(String, RGB)] = [("黑", black), ("白", white)]
        for name in names {
            let original = try loadPNG(dir.appendingPathComponent(name))
            let expected = CGRect(x: border, y: border,
                                  width: original.width, height: original.height)
            for (label, color) in variants {
                let bordered = try wrap(original, border: border, color: color)
                XCTAssertEqual(bordered.width, original.width + border * 2, "\(name) \(label)边 画布宽")
                XCTAssertEqual(bordered.height, original.height + border * 2, "\(name) \(label)边 画布高")
                assertTrimmed(bordered, to: expected,
                              "\(name) + 60px \(label)边 → 裁回 \(original.width)×\(original.height)")
            }
        }
    }

    func testPrivateWardrobeFirstFiveAreNotTrimmed() throws {
        // wardrobe 按文件名（Unicode 标量序，确定性）排序前 5 张白底单品真图 → 逐张不裁。
        let root = try testdataRoot()
        let dir = root.appendingPathComponent("wardrobe", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw XCTSkip(Self.skipMessage)
        }
        let names = try pngNames(in: dir)
        XCTAssertGreaterThanOrEqual(names.count, 5, "wardrobe 至少应有 5 张真图")
        let firstFive = Array(names.prefix(5))
        for name in firstFive {
            let image = try loadPNG(dir.appendingPathComponent(name))
            XCTAssertEqual(image.width, 864, "\(name) 宽度")
            XCTAssertEqual(image.height, 1152, "\(name) 高度")
            assertUnchanged(image, "\(name) 白底单品图不应被裁")
        }
    }

    // MARK: - 验收 12：真图基底 + 黑色状态栏 + 底部 Home 横条

    func testRealScreenshotBlackStatusBarAndHomeBarTrim() throws {
        try checkBlackStatusBarAndHomeBarTrim(base: screenshot02Base())
    }

    func testSyntheticScreenshotBlackStatusBarAndHomeBarTrim() throws {
        try checkBlackStatusBarAndHomeBarTrim(base: syntheticBase())
    }

    private func checkBlackStatusBarAndHomeBarTrim(base: CGImage) throws {
        let image = try makeRealScreenshot(base: base,
                                           mainColor: black,
                                           elementColor: (r: 245, g: 245, b: 245),
                                           rects: Self.realBaseStatusBarRects)
        XCTAssertEqual(image.width, 1170)
        XCTAssertEqual(image.height, 2700, "132 顶带 + 2534 内容 + 34 底带")
        // 顶/底带整条裁掉，裁回 1170×2534。
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2534),
                      "真图基底 + 黑色状态栏（时间/信号/电量/灵动岛类元素）+ Home 横条")
    }

    // MARK: - 验收 13：真图基底 + 白色状态栏（深色元素）

    func testRealScreenshotWhiteStatusBarVariantTrim() throws {
        try checkWhiteStatusBarVariantTrim(base: screenshot02Base())
    }

    func testSyntheticScreenshotWhiteStatusBarVariantTrim() throws {
        try checkWhiteStatusBarVariantTrim(base: syntheticBase())
    }

    private func checkWhiteStatusBarVariantTrim(base: CGImage) throws {
        let image = try makeRealScreenshot(base: base,
                                           mainColor: white,
                                           elementColor: (r: 40, g: 40, b: 40),
                                           rects: Self.realBaseStatusBarRects)
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2534),
                      "真图基底 + 白色状态栏（深色元素/黑色灵动岛药丸）")
    }

    // MARK: - 验收 14：真图基底 + 少量小字 / 右侧镜像 / 整图翻转 / 超限退回

    func testRealScreenshotStatusBarWithSmallExtraWordsTrim() throws {
        try checkStatusBarWithSmallExtraWordsTrim(base: screenshot02Base())
    }

    func testSyntheticScreenshotStatusBarWithSmallExtraWordsTrim() throws {
        try checkStatusBarWithSmallExtraWordsTrim(base: syntheticBase())
    }

    private func checkStatusBarWithSmallExtraWordsTrim(base: CGImage) throws {
        let image = try makeRealScreenshot(base: base,
                                           mainColor: black,
                                           elementColor: (r: 245, g: 245, b: 245),
                                           rects: Self.realBaseStatusBarRects,
                                           extraWords: true)
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2534),
                      "真图基底 + 状态栏 + 一行 3 个小词（总元素约 14.0% ≤ 25%）")
    }

    func testRealScreenshotMirroredStatusBarElementsTrim() throws {
        try checkMirroredStatusBarElementsTrim(base: screenshot02Base())
    }

    func testSyntheticScreenshotMirroredStatusBarElementsTrim() throws {
        try checkMirroredStatusBarElementsTrim(base: syntheticBase())
    }

    private func checkMirroredStatusBarElementsTrim(base: CGImage) throws {
        // 附加覆盖（仍属上下边 3b）：顶带元素布局按 1170 宽左右镜像（x' = 1170 - x - w），
        // 黑带 / 白带各一例。
        let mirrored = Self.mirrored(Self.realBaseStatusBarRects, width: Self.baseWidth)
        let blackBar = try makeRealScreenshot(base: base,
                                              mainColor: black,
                                              elementColor: (r: 245, g: 245, b: 245),
                                              rects: mirrored)
        assertTrimmed(blackBar, to: CGRect(x: 0, y: 132, width: 1170, height: 2534),
                      "真图基底 + 右侧镜像元素布局（黑带）")
        let whiteBar = try makeRealScreenshot(base: base,
                                              mainColor: white,
                                              elementColor: (r: 40, g: 40, b: 40),
                                              rects: mirrored)
        assertTrimmed(whiteBar, to: CGRect(x: 0, y: 132, width: 1170, height: 2534),
                      "真图基底 + 右侧镜像元素布局（白带）")
    }

    func testRealScreenshotHorizontallyFlippedTrim() throws {
        try checkHorizontallyFlippedTrim(base: screenshot02Base())
    }

    func testSyntheticScreenshotHorizontallyFlippedTrim() throws {
        try checkHorizontallyFlippedTrim(base: syntheticBase())
    }

    private func checkHorizontallyFlippedTrim(base: CGImage) throws {
        // 附加覆盖（仍属上下边 3b）：整张合成截图水平翻转（内容 + 元素 + 横条一起镜像）→ 裁回 1170×2534。
        let image = try makeRealScreenshot(base: base,
                                           mainColor: black,
                                           elementColor: (r: 245, g: 245, b: 245),
                                           rects: Self.realBaseStatusBarRects,
                                           flipHorizontally: true)
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2534),
                      "真图基底整图水平翻转后仍裁回 1170×2534")
    }

    func testRealScreenshotOversizedElementFallsBackWithoutEatingContent() throws {
        try checkOversizedElementFallsBackWithoutEatingContent(base: screenshot02Base())
    }

    func testSyntheticScreenshotOversizedElementFallsBackWithoutEatingContent() throws {
        try checkOversizedElementFallsBackWithoutEatingContent(base: syntheticBase())
    }

    private func checkOversizedElementFallsBackWithoutEatingContent(base: CGImage) throws {
        // 顶带内一块 300×40 的白块：带内行主色被压到 80% 以下 → 候选带提前结束；紧接行主色约 60%（≥ 50%）
        // → 分界条件不满足；退回 3a 后边界行框色占比也 ≥ 50% → 顶带不裁。底带 34px 仍裁掉，不吞内容。
        let image = try makeRealScreenshot(base: base,
                                           mainColor: black,
                                           elementColor: (r: 245, g: 245, b: 245),
                                           rects: Self.realBaseStatusBarRects,
                                           bigBlock: true)
        XCTAssertEqual(image.width, 1170)
        XCTAssertEqual(image.height, 2700)
        assertTrimmed(image, to: CGRect(x: 0, y: 0, width: 1170, height: 2666),
                      "真图基底 + 元素超限大块：顶带不裁，仅裁底带 34px")
    }

    // MARK: - 右侧镜像（澄清口径）：左侧带小色块不裁 ↔ 右侧镜像同样不裁；纯色左右边可裁

    func testRealScreenshotSideSmallColorBlocksAndRightMirrorAreNotTrimmed() throws {
        try checkSideSmallColorBlocksAndRightMirrorAreNotTrimmed(base: screenshot02Base())
    }

    func testSyntheticScreenshotSideSmallColorBlocksAndRightMirrorAreNotTrimmed() throws {
        try checkSideSmallColorBlocksAndRightMirrorAreNotTrimmed(base: syntheticBase())
    }

    private func checkSideSmallColorBlocksAndRightMirrorAreNotTrimmed(base: CGImage) throws {
        // 「右侧镜像」= 左侧竖边带小色块（应不裁）的水平镜像：
        // 左 60px 纯黑/纯白竖边 + 灰色小色块（20×30，非近黑/近白）→ 不裁；
        // 其水平镜像（右 60px 竖边 + 同款小色块）→ 同样不裁。
        // 原因：左右竖边不启用 3b，只按 3a 纯列判定——纯列只到第 10 列，边界列边框色占比约 98.8%（≥ 50%）
        // → 分界条件不满足；不把上下边 3b 旋转后按应裁处理。
        let variants: [(String, RGB)] = [("黑", black), ("白", white)]
        for (label, color) in variants {
            let left = try sideBorderScreenshot(base: base, side: .left, color: color, block: true)
            assertUnchanged(left, "真图基底 + 左侧 60px \(label)边带小色块 → 不裁")
            let right = try sideBorderScreenshot(base: base, side: .right, color: color, block: true)
            assertUnchanged(right, "真图基底 + 右侧 60px \(label)边带小色块（左侧镜像）→ 不裁")
        }
    }

    func testRealScreenshotPureSideBordersAreTrimmed() throws {
        try checkPureSideBordersAreTrimmed(base: screenshot02Base())
    }

    func testSyntheticScreenshotPureSideBordersAreTrimmed() throws {
        try checkPureSideBordersAreTrimmed(base: syntheticBase())
    }

    private func checkPureSideBordersAreTrimmed(base: CGImage) throws {
        // 对照：纯色左右竖边（无小色块）仍由 3a 纯列裁掉 60px（纯色边可裁）。
        let variants: [(String, RGB)] = [("黑", black), ("白", white)]
        for (label, color) in variants {
            let left = try sideBorderScreenshot(base: base, side: .left, color: color, block: false)
            assertTrimmed(left, to: CGRect(x: 60, y: 0, width: 1110, height: 2534),
                          "真图基底 + 左侧 60px 纯\(label)边 → 裁左 60px")
            let right = try sideBorderScreenshot(base: base, side: .right, color: color, block: false)
            assertTrimmed(right, to: CGRect(x: 0, y: 0, width: 1110, height: 2534),
                          "真图基底 + 右侧 60px 纯\(label)边 → 裁右 60px")
        }
    }

    private func syntheticBase() throws -> CGImage {
        let width = Self.baseWidth
        let height = Self.baseHeight
        var pixels = makeCanvas(width: width, height: height, color: (174, 198, 212))
        fillRect(&pixels, width: width, x: 80, y: 200, w: 610, h: 1500, color: (61, 80, 113))
        return try makeImage(width: width, height: height, pixels: pixels)
    }

    // MARK: - 私有素材定位

    /// 仅在授权目录可用时读取原图。
    private func testdataRoot() throws -> URL {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["FITD_PRIVATE_TESTDATA"], !env.isEmpty {
            let url = URL(fileURLWithPath: env)
            if fm.fileExists(atPath: url.path) { return url }
        }
        throw XCTSkip(Self.skipMessage)
    }

    private func screenshotDirectory() throws -> URL {
        let root = try testdataRoot()
        let dir = root.appendingPathComponent("similar/screenshots", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw XCTSkip(Self.skipMessage)
        }
        return dir
    }

    /// `similar/screenshots/截图_02.png`（1256×2720）等比缩放到宽 1170（高 2534）作真图内容基底。
    private func screenshot02Base() throws -> CGImage {
        let dir = try screenshotDirectory()
        let url = dir.appendingPathComponent("截图_02.png")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip(Self.skipMessage)
        }
        let original = try loadPNG(url)
        XCTAssertEqual(original.width, 1256, "截图_02 原图宽度")
        XCTAssertEqual(original.height, 2720, "截图_02 原图高度")
        let height = Int((CGFloat(original.height) * CGFloat(Self.baseWidth) / CGFloat(original.width)).rounded())
        XCTAssertEqual(height, Self.baseHeight, "截图_02 等比缩放到宽 1170 的高应为 2534")
        let base = try scaled(original, width: Self.baseWidth, height: height)
        XCTAssertEqual(base.width, Self.baseWidth)
        XCTAssertEqual(base.height, Self.baseHeight)
        return base
    }

    private func pngNames(in directory: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.lowercased().hasSuffix(".png") }
        // 按 Unicode 标量序排序（与系统 locale 无关，确定性）。
        return names.sorted { lhs, rhs in
            lhs.unicodeScalars.lexicographicallyPrecedes(rhs.unicodeScalars) { $0.value < $1.value }
        }
    }

    private func loadPNG(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppFailure.invalid
        }
        return image
    }

    // MARK: - 真图基底状态栏合成

    private typealias RectSpec = (x: Int, y: Int, w: Int, h: Int)
    private typealias RGB = (r: Int, g: Int, b: Int)

    private let black: RGB = (r: 0, g: 0, b: 0)
    private let white: RGB = (r: 255, g: 255, b: 255)

    /// 状态栏元素布局（相对顶带左上角 `(x, y, w, h)`，按 1170 宽写死）：
    /// 灵动岛药丸 + 时间 3 个字块 + 电量 + 信号 4 格 + 右侧图标 + 2 个小图标。
    /// 单行元素最多 228px（19.5% < 20%），总元素面积 20784 / (132 × 1170) ≈ 13.5% ≤ 25%，
    /// 单块最宽 120px ≤ 25% × 1170 = 292.5px，离带内侧边界 ≥ 6px ≥ 2px。
    private static let realBaseStatusBarRects: [RectSpec] = [
        (525, 14, 120, 41),   // 灵动岛药丸（黑带里画成 #1C1C1E「另一种黑」；白带里画成纯黑药丸）
        (50, 20, 24, 100),    // 时间文字 1
        (82, 20, 24, 100),    // 时间文字 2
        (114, 20, 24, 100),   // 时间文字 3
        (340, 55, 40, 51),    // 电量
        (260, 56, 6, 50),     // 信号格 1
        (270, 56, 6, 50),     // 信号格 2
        (280, 56, 6, 50),     // 信号格 3
        (290, 56, 6, 50),     // 信号格 4
        (770, 25, 36, 76),    // 右侧图标
        (870, 60, 32, 61),    // 小图标 1
        (930, 80, 16, 46),    // 小图标 2
    ]

    /// 顶带元素布局左右镜像（`x' = width - x - w`）；仍位于顶带，仍走上下边 3b。
    private static func mirrored(_ rects: [RectSpec], width: Int) -> [RectSpec] {
        rects.map { rect in
            (x: width - rect.x - rect.w, y: rect.y, w: rect.w, h: rect.h)
        }
    }

    private enum Side {
        case left, right
    }

    /// 在真图基底（1170×2534）左侧/右侧叠加 60px 纯色竖边；`block == true` 时加一块 20×30 灰色小色块
    /// （左：x = 10..29；右为其水平镜像 x = 1140..1159；y = 100..129）。
    private func sideBorderScreenshot(base: CGImage,
                                      side: Side,
                                      color: RGB,
                                      block: Bool) throws -> CGImage {
        let baseData = try rgbaPixels(of: base)
        let width = baseData.width
        let height = baseData.height
        guard width == Self.baseWidth, height == Self.baseHeight else {
            throw AppFailure.invalid
        }
        var pixels = baseData.pixels
        let borderWidth = 60
        switch side {
        case .left:
            fillRect(&pixels, width: width, x: 0, y: 0, w: borderWidth, h: height, color: color)
            if block {
                fillRect(&pixels, width: width, x: 10, y: 100, w: 20, h: 30, color: (r: 128, g: 128, b: 128))
            }
        case .right:
            fillRect(&pixels, width: width, x: width - borderWidth, y: 0, w: borderWidth, h: height, color: color)
            if block {
                fillRect(&pixels, width: width, x: width - 30, y: 100, w: 20, h: 30, color: (r: 128, g: 128, b: 128))
            }
        }
        return try makeImage(width: width, height: height, pixels: pixels)
    }

    /// 在 `截图_02` 等比缩放基底（1170×2534）上叠加 132px 顶带 + 状态栏元素 + 34px 黑底带 + 134×5 Home 横条。
    /// 总尺寸 1170×2700。
    private func makeRealScreenshot(base: CGImage,
                                    mainColor: RGB,
                                    elementColor: RGB,
                                    rects: [RectSpec],
                                    extraWords: Bool = false,
                                    bigBlock: Bool = false,
                                    flipHorizontally: Bool = false) throws -> CGImage {
        let baseData = try rgbaPixels(of: base)
        let width = baseData.width
        let baseHeight = baseData.height
        guard width == Self.baseWidth, baseHeight == Self.baseHeight else {
            throw AppFailure.invalid
        }
        let topHeight = Self.topBandHeight
        let bottomHeight = Self.bottomBandHeight
        let height = topHeight + baseHeight + bottomHeight

        var pixels = makeCanvas(width: width, height: height, color: mainColor)
        // 贴入真图内容（按行拷贝，行 0 为图像顶部）。
        for y in 0..<baseHeight {
            let src = y * width * 4
            let dst = ((y + topHeight) * width) * 4
            pixels.replaceSubrange(dst..<(dst + width * 4),
                                   with: baseData.pixels[src..<(src + width * 4)])
        }
        // 状态栏元素：第 0 个为灵动岛——黑带上画 #1C1C1E 的「另一种黑」（max = 30 > 10 → 算元素像素），
        // 白带上画纯黑药丸（其黑算元素像素）；两者都计入元素面积（约 13.5% ≤ 25%）。
        for (index, rect) in rects.enumerated() {
            let color: RGB
            if index == 0 {
                color = mainColor.r > 128 ? (r: 0, g: 0, b: 0) : (r: 28, g: 28, b: 30)
            } else {
                color = elementColor
            }
            fillRect(&pixels, width: width, x: rect.x, y: rect.y, w: rect.w, h: rect.h, color: color)
        }
        if extraWords {
            // 一行 3 个小词（每词 30×9），总元素占比约 14.0%（≤ 25%）。
            for word in 0..<3 {
                fillRect(&pixels, width: width, x: 280 + word * 65, y: 106, w: 30, h: 9, color: elementColor)
            }
        }
        if bigBlock {
            // 一块 300×40 的白块：把带内行主色压到 80% 以下 → 候选带提前结束。
            fillRect(&pixels, width: width, x: 300, y: 60, w: 300, h: 40, color: elementColor)
        }
        // 底部 34px 黑带 + 134×5 白色 Home 横条（离带内侧边界 21px，宽 134 ≤ 25% × 1170 = 292.5）。
        fillRect(&pixels, width: width, x: 0, y: topHeight + baseHeight, w: width, h: bottomHeight,
                 color: (r: 0, g: 0, b: 0))
        fillRect(&pixels, width: width, x: width / 2 - 67, y: height - 13, w: 134, h: 5, color: elementColor)

        if flipHorizontally {
            pixels = flipPixelsHorizontally(pixels, width: width, height: height)
        }
        return try makeImage(width: width, height: height, pixels: pixels)
    }

    // MARK: - 像素画布工具

    private func makeCanvas(width: Int, height: Int, color: RGB) -> [UInt8] {
        var row = [UInt8](repeating: 255, count: width * 4)
        for x in 0..<width {
            row[x * 4] = UInt8(clamping: color.r)
            row[x * 4 + 1] = UInt8(clamping: color.g)
            row[x * 4 + 2] = UInt8(clamping: color.b)
        }
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 4)
        for _ in 0..<height {
            pixels.append(contentsOf: row)
        }
        return pixels
    }

    private func setPixel(_ pixels: inout [UInt8], width: Int, x: Int, y: Int, color: RGB) {
        let offset = (y * width + x) * 4
        pixels[offset] = UInt8(clamping: color.r)
        pixels[offset + 1] = UInt8(clamping: color.g)
        pixels[offset + 2] = UInt8(clamping: color.b)
        pixels[offset + 3] = 255
    }

    private func fillRect(_ pixels: inout [UInt8], width: Int, x: Int, y: Int, w: Int, h: Int, color: RGB) {
        let height = pixels.count / (width * 4)
        let x0 = max(0, x)
        let y0 = max(0, y)
        let x1 = min(width, x + w)
        let y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return }
        for yy in y0..<y1 {
            for xx in x0..<x1 {
                setPixel(&pixels, width: width, x: xx, y: yy, color: color)
            }
        }
    }

    private func flipPixelsHorizontally(_ pixels: [UInt8], width: Int, height: Int) -> [UInt8] {
        var flipped = pixels
        for y in 0..<height {
            for x in 0..<width {
                let src = (y * width + x) * 4
                let dst = (y * width + (width - 1 - x)) * 4
                flipped[dst] = pixels[src]
                flipped[dst + 1] = pixels[src + 1]
                flipped[dst + 2] = pixels[src + 2]
                flipped[dst + 3] = pixels[src + 3]
            }
        }
        return flipped
    }

    private func makeImage(width: Int, height: Int, pixels: [UInt8]) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bitsPerPixel: 32,
                                  bytesPerRow: width * 4,
                                  space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider,
                                  decode: nil,
                                  shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            throw AppFailure.invalid
        }
        return image
    }

    /// 把 `CGImage` 画进 sRGB 位图（行优先，首行是图像顶部）。
    private func rgbaPixels(of image: CGImage) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw AppFailure.invalid }
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data: base,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                return false
            }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw AppFailure.invalid }
        return (pixels, width, height)
    }

    /// 等比/指定尺寸缩放（CGContext 高质量重采样，与 `ImagePipeline.scaledImage` 同法）。
    private func scaled(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AppFailure.invalid
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw AppFailure.invalid }
        return result
    }

    /// 给真图四周加 `border` 宽的纯色边框（像素拷贝，不缩放、不重编码内容）。
    private func wrap(_ image: CGImage, border: Int, color: RGB) throws -> CGImage {
        let (source, width, height) = try rgbaPixels(of: image)
        let totalWidth = width + border * 2
        let totalHeight = height + border * 2
        var canvas = makeCanvas(width: totalWidth, height: totalHeight, color: color)
        for y in 0..<height {
            let src = y * width * 4
            let dst = ((y + border) * totalWidth + border) * 4
            canvas.replaceSubrange(dst..<(dst + width * 4), with: source[src..<(src + width * 4)])
        }
        return try makeImage(width: totalWidth, height: totalHeight, pixels: canvas)
    }

    // MARK: - 断言

    private func assertUnchanged(_ image: CGImage,
                                 _ message: String = "",
                                 file: StaticString = #filePath,
                                 line: UInt = #line) {
        let result = BorderTrimmer.trim(image)
        XCTAssertFalse(result.didTrim, message, file: file, line: line)
        XCTAssertEqual(result.image.width, image.width, message, file: file, line: line)
        XCTAssertEqual(result.image.height, image.height, message, file: file, line: line)
        XCTAssertEqual(result.cropRect,
                       CGRect(x: 0, y: 0, width: image.width, height: image.height),
                       message, file: file, line: line)
    }

    private func assertTrimmed(_ image: CGImage,
                               to rect: CGRect,
                               _ message: String = "",
                               file: StaticString = #filePath,
                               line: UInt = #line) {
        let result = BorderTrimmer.trim(image)
        XCTAssertTrue(result.didTrim, message, file: file, line: line)
        XCTAssertEqual(result.cropRect, rect, message, file: file, line: line)
        XCTAssertEqual(result.image.width, Int(rect.width), message, file: file, line: line)
        XCTAssertEqual(result.image.height, Int(rect.height), message, file: file, line: line)
    }
}
