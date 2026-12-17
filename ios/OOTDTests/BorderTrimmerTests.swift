import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation
@testable import OOTD

/// B8 存图自动去纯色边框（`docs/ootd-v2.3-spec.md` B8）单测。
///
/// - 合成图为主：纯黑/纯白/混合边、状态栏/导航条/小元素、白底单品、细肩带、实景纹理等；
/// - 真图用仓库自带的 `ios/OOTDUITests/Fixtures/`（item_ / insp_ / group_ / border_01），
///   **不引用本机 testdata 绝对路径**，保证 CI 可跑；
/// - 覆盖规格 B8 验收 1–10、12–17（验收 11 的界面用例 U2 由 P7 做，这里只直接验证
///   `border_01.jpg` 的裁剪结果与 `ImagePipeline` 接入后的档位）。
///
/// 2026-12-17 定稿：**3b（带小元素的边框带）只用于上下两边**（状态栏 / 底部导航条）；
/// 左右竖边不启用 3b，只按 3a 纯列条件处理（见 `testSideBorderWithElementsIsNotTrimmedBy3b`）。
///
/// 已知限制（主人 2026-12-17 确认；验收 17 的已知预期，记录在 `testConservativeKnownExpectations`，
/// 不当缺陷，宁可少裁不误裁）：① 深色内容 + 纯色边框；② 深色模式状态栏非纯黑（如 #1C1C1E）；
/// ③ 常见 App 截屏状态栏紧接同色页面 → 三类都不裁。
@MainActor
final class BorderTrimmerTests: XCTestCase {

    // MARK: - 验收 1：纯黑 / 纯白边框

    func testTrimsPureBlackBorderOnAllSides() throws {
        // Given 1000×1200，四周各 60px 纯黑，内容 880×1080 在 (60, 60)
        var pixels = makeCanvas(width: 1000, height: 1200, color: black)
        fillContent(&pixels, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        let image = try makeImage(width: 1000, height: 1200, pixels: pixels)

        // When 去边
        let result = BorderTrimmer.trim(image)

        // Then 裁成 880×1080，且边界与内容对应（左上/右下是内容而不是黑边）
        assertTrimmed(image, to: CGRect(x: 60, y: 60, width: 880, height: 1080))
        let topLeft = try pixel(in: result.image, x: 0, y: 0)
        let bottomRight = try pixel(in: result.image, x: 879, y: 1079)
        assertColor(topLeft, equals: contentColor(x: 0, y: 0), "裁后左上角应是内容")
        assertColor(bottomRight, equals: contentColor(x: 879, y: 1079), "裁后右下角应是内容")
    }

    func testTrimsPureWhiteBorderOnAllSides() throws {
        // Given 1000×1200，四周各 60px 纯白，内容 880×1080 在 (60, 60)
        var pixels = makeCanvas(width: 1000, height: 1200, color: white)
        fillContent(&pixels, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        let image = try makeImage(width: 1000, height: 1200, pixels: pixels)

        // When / Then 同样裁成 880×1080
        assertTrimmed(image, to: CGRect(x: 60, y: 60, width: 880, height: 1080))
    }

    // MARK: - 验收 2：混合边（多轮迭代）

    func testTrimsMixedBlackAndWhiteBordersAcrossRounds() throws {
        // 场景 A：左右白边（贯穿全高）+ 上下黑边。顶行是「白|黑|白」三段混合行，
        // 第 3 条允许最多 3 段单色段；四条边都裁掉后剩 880×1080。
        var pixels = makeCanvas(width: 1000, height: 1200, color: black)
        fillRect(&pixels, width: 1000, x: 0, y: 0, w: 60, h: 1200, color: white)
        fillRect(&pixels, width: 1000, x: 940, y: 0, w: 60, h: 1200, color: white)
        fillContent(&pixels, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        assertTrimmed(try makeImage(width: 1000, height: 1200, pixels: pixels),
                      to: CGRect(x: 60, y: 60, width: 880, height: 1080),
                      "混合边 A：左右白全高 + 上下黑")

        // 场景 B：左右白边只在内容高度内（角部被黑色覆盖）→ 先裁上下黑边，再裁左右白边。
        pixels = makeCanvas(width: 1000, height: 1200, color: black)
        fillRect(&pixels, width: 1000, x: 0, y: 60, w: 60, h: 1080, color: white)
        fillRect(&pixels, width: 1000, x: 940, y: 60, w: 60, h: 1080, color: white)
        fillContent(&pixels, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        assertTrimmed(try makeImage(width: 1000, height: 1200, pixels: pixels),
                      to: CGRect(x: 60, y: 60, width: 880, height: 1080),
                      "混合边 B：黑角 + 左右白 + 上下黑")

        // 场景 C：白边在上下、黑边在左右 → 同样经多轮裁成 880×1080。
        pixels = makeCanvas(width: 1000, height: 1200, color: white)
        fillRect(&pixels, width: 1000, x: 0, y: 60, w: 60, h: 1080, color: black)
        fillRect(&pixels, width: 1000, x: 940, y: 60, w: 60, h: 1080, color: black)
        fillContent(&pixels, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        assertTrimmed(try makeImage(width: 1000, height: 1200, pixels: pixels),
                      to: CGRect(x: 60, y: 60, width: 880, height: 1080),
                      "混合边 C：上下白 + 左右黑")
    }

    // MARK: - 验收 3：阈值外的颜色不裁

    func testOffThresholdBorderColorsAreNotTrimmed() throws {
        // #101010（max = 16 > 10，不是近黑）
        var dark = makeCanvas(width: 1000, height: 1200, color: (r: 16, g: 16, b: 16))
        fillContent(&dark, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        assertUnchanged(try makeImage(width: 1000, height: 1200, pixels: dark), "#101010 不算近黑")

        // #F0F0F0（min = 240 < 245，不是近白）
        var light = makeCanvas(width: 1000, height: 1200, color: (r: 240, g: 240, b: 240))
        fillContent(&light, width: 1000, x: 60, y: 60, w: 880, h: 1080)
        assertUnchanged(try makeImage(width: 1000, height: 1200, pixels: light), "#F0F0F0 不算近白")
    }

    // MARK: - 验收 4 / 16：实景与纹理背景不裁

    func testWrinkledWhiteBedsheetAndDarkScenesAreNotTrimmed() throws {
        // 白色床单褶皱：每行近白占比随正弦起伏，远达不到 99%，也没有纯行。
        let width = 1000, height = 1200
        var sheet = makeCanvas(width: width, height: height, color: (r: 200, g: 200, b: 200))
        for y in 0..<height {
            for x in 0..<width {
                let r = 200 + Int(50 * sin(Double(x) / 37.0 + Double(y) / 23.0))
                let g = 200 + Int(50 * sin(Double(x) / 41.0 - Double(y) / 19.0))
                let b = 200 + Int(50 * cos(Double(x) / 29.0 + Double(y) / 31.0))
                setPixel(&sheet, width: width, x: x, y: y, color: (r: r, g: g, b: b))
            }
        }
        assertUnchanged(try makeImage(width: width, height: height, pixels: sheet), "白色褶皱床单")

        // 深色实景：近黑只有约 70%，行不满足 99%。
        var darkScene = makeCanvas(width: 1000, height: 1200, color: black)
        fillContent(&darkScene, width: 1000, x: 0, y: 0, w: 300, h: 1200, seed: 8)
        assertUnchanged(try makeImage(width: 1000, height: 1200, pixels: darkScene), "深色实景（含 30% 内容）")

        // 深色纹理：近黑 97%，仍不到 99%。
        var darkTexture = makeCanvas(width: 1000, height: 1200, color: black)
        for y in 0..<1200 {
            for x in 0..<1000 where (x * 37 + y * 91 + 11 * 53) % 50 == 0 {
                setPixel(&darkTexture, width: 1000, x: x, y: y, color: (r: 40, g: 40, b: 40))
            }
        }
        assertUnchanged(try makeImage(width: 1000, height: 1200, pixels: darkTexture), "深色纹理场景（97% 近黑）")
    }

    // MARK: - 验收 15：白底单品图不被 3b 误吞

    func testWhiteBackgroundProductImagesAreNotTrimmed() throws {
        // 5 张合成的白底单品图：背景近白（带约 2% 纸张纹理像素 242，使边缘行/列都不到 99.5% 近白），
        // 上衣上缘贴近顶部、顶部几行白色占比 82–90%（在验收写的 80–99% 区间）→ 不裁。
        for variant in 0..<5 {
            let width = 1000, height = 1200
            var pixels = makeCanvas(width: width, height: height, color: (r: 250, g: 250, b: 250))
            for y in 0..<height {
                for x in 0..<width where (x * 37 + y * 91 + variant * 53) % 50 == 0 {
                    setPixel(&pixels, width: width, x: x, y: y, color: (r: 242, g: 242, b: 242))
                }
            }
            let garment = (r: 50 + variant * 20, g: 70 + variant * 10, b: 90 + variant * 5)
            let topWidth = Int(1000 * (0.08 + 0.02 * Double(variant)))
            fillRect(&pixels, width: width, x: 500 - topWidth / 2, y: 0, w: topWidth, h: 60, color: garment)
            fillRect(&pixels, width: width, x: 350, y: 60, w: 300, h: 240, color: garment)
            fillRect(&pixels, width: width, x: 250, y: 300, w: 500, h: 895, color: garment)
            assertUnchanged(try makeImage(width: width, height: height, pixels: pixels),
                            "白底单品图变体 \(variant)")
        }

        // 分界条件兜底：顶部若干纯白行 + 窄领口（80–99% 白）→ 候选带在领口变宽、白占比 60% 的行结束，
        // 第一行非边框行主色（白）占比 60% ≥ 50% → 不满足分界条件 → 不裁。
        let width = 1000, height = 1200
        var boundaryGuard = makeCanvas(width: width, height: height, color: (r: 252, g: 252, b: 252))
        fillRect(&boundaryGuard, width: width, x: 0, y: 0, w: width, h: 10, color: white)
        fillRect(&boundaryGuard, width: width, x: 460, y: 10, w: 80, h: 50, color: (r: 50, g: 70, b: 90))
        fillRect(&boundaryGuard, width: width, x: 420, y: 60, w: 160, h: 40, color: (r: 50, g: 70, b: 90))
        fillRect(&boundaryGuard, width: width, x: 300, y: 100, w: 400, h: 1100, color: (r: 50, g: 70, b: 90))
        assertUnchanged(try makeImage(width: width, height: height, pixels: boundaryGuard),
                        "白底单品：顶部纯白 + 领口渐变，分界条件兜底不裁")

        // 窄领口/衣架钩贴近顶部：窄块向下延伸并碰到候选带内侧边界 → 不算小元素，退回 3a 后分界条件也不满足 → 不裁。
        var narrowCollar = makeCanvas(width: width, height: height, color: (r: 250, g: 250, b: 250))
        for y in 0..<height {
            for x in 0..<width where y >= 10 && (x * 37 + y * 91 + 7 * 53) % 50 == 0 {
                setPixel(&narrowCollar, width: width, x: x, y: y, color: (r: 242, g: 242, b: 242))
            }
        }
        fillRect(&narrowCollar, width: width, x: 0, y: 0, w: width, h: 10, color: white)
        fillRect(&narrowCollar, width: width, x: 460, y: 10, w: 80, h: 50, color: (r: 50, g: 70, b: 90))
        fillRect(&narrowCollar, width: width, x: 420, y: 60, w: 160, h: 10, color: (r: 50, g: 70, b: 90))
        fillRect(&narrowCollar, width: width, x: 200, y: 70, w: 600, h: 1130, color: (r: 50, g: 70, b: 90))
        assertUnchanged(try makeImage(width: width, height: height, pixels: narrowCollar),
                        "白底单品：窄领口向下延伸碰到候选带内侧边界")
    }

    // MARK: - 验收 6：白色背心细肩带 / 近白 99.5% 保护

    func testWhiteTankTopThinStrapsTouchingTopAreNotTrimmed() throws {
        // 白色背心两条细肩带触到顶边：顶行有 8px 灰色肩带边缘（240,240,240），
        // 近白占比 99.2%——超过 99% 但没到 99.5%（白色细带保护）→ 顶行不算纯行，不裁进主体。
        let width = 1000, height = 1200
        var pixels = makeCanvas(width: width, height: height, color: (r: 250, g: 250, b: 250))
        fillRect(&pixels, width: width, x: 480, y: 0, w: 4, h: 2, color: (r: 240, g: 240, b: 240))
        fillRect(&pixels, width: width, x: 516, y: 0, w: 4, h: 2, color: (r: 240, g: 240, b: 240))
        fillRect(&pixels, width: width, x: 480, y: 2, w: 4, h: 118, color: white)
        fillRect(&pixels, width: width, x: 516, y: 2, w: 4, h: 118, color: white)
        fillRect(&pixels, width: width, x: 380, y: 120, w: 240, h: 980, color: (r: 235, g: 235, b: 238))
        assertUnchanged(try makeImage(width: width, height: height, pixels: pixels),
                        "白色背心细肩带触顶（顶行 99.2% 近白）")
    }

    func testWhiteBorderCoverageThresholdProtectsThinWhiteBands() throws {
        // 对照：同为白色边框（顶/底各 60px，内容 1000×1080），
        // 每行偏差像素 0.3%（99.7% 近白）→ 仍算纯行，裁掉；
        // 每行偏差像素 0.8%（99.2% 近白）→ 不满足 99.5% 保护，不裁。
        let width = 1000, height = 1200

        var tolerant = makeCanvas(width: width, height: height, color: white)
        fillContent(&tolerant, width: width, x: 0, y: 60, w: width, h: 1080)
        fillRect(&tolerant, width: width, x: 0, y: 0, w: 3, h: 60, color: (r: 240, g: 240, b: 240))
        fillRect(&tolerant, width: width, x: 0, y: 1140, w: 3, h: 60, color: (r: 240, g: 240, b: 240))
        assertTrimmed(try makeImage(width: width, height: height, pixels: tolerant),
                      to: CGRect(x: 0, y: 60, width: 1000, height: 1080),
                      "白边每行 99.7% 近白 → 裁")

        var intolerant = makeCanvas(width: width, height: height, color: white)
        fillContent(&intolerant, width: width, x: 0, y: 60, w: width, h: 1080)
        fillRect(&intolerant, width: width, x: 0, y: 0, w: 8, h: 60, color: (r: 240, g: 240, b: 240))
        fillRect(&intolerant, width: width, x: 0, y: 1140, w: 8, h: 60, color: (r: 240, g: 240, b: 240))
        assertUnchanged(try makeImage(width: width, height: height, pixels: intolerant),
                        "白边每行 99.2% 近白 → 不裁")
    }

    // MARK: - 验收 7：只裁有边框的那条边

    func testOnlyLeftBlackBorderIsTrimmed() throws {
        // Given 1000×1200，只有左边 40px 黑
        var pixels = makeCanvas(width: 1000, height: 1200, color: black)
        fillContent(&pixels, width: 1000, x: 40, y: 0, w: 960, h: 1200)
        let image = try makeImage(width: 1000, height: 1200, pixels: pixels)
        let result = BorderTrimmer.trim(image)

        // Then 只裁左：960×1200，cropRect 原点 (40, 0)
        assertTrimmed(image, to: CGRect(x: 40, y: 0, width: 960, height: 1200))
        assertColor(try pixel(in: result.image, x: 0, y: 0), equals: contentColor(x: 0, y: 0),
                    "只裁左后左上角应是内容")
    }

    // MARK: - 验收 8：25% 上限与 50% 面积兜底

    func testBordersOverQuarterLimitAreLeftUntouched() throws {
        // 四边各 40%（左/右各 400、上/下各 480，均超过 25% 上限）→ 整条边视为内容，原样输出。
        var pixels = makeCanvas(width: 1000, height: 1200, color: black)
        fillRect(&pixels, width: 1000, x: 0, y: 0, w: 400, h: 1200, color: white)
        fillRect(&pixels, width: 1000, x: 600, y: 0, w: 400, h: 1200, color: white)
        fillContent(&pixels, width: 1000, x: 400, y: 480, w: 200, h: 240)
        assertUnchanged(try makeImage(width: 1000, height: 1200, pixels: pixels), "四边各 40%")
    }

    func testQuarterWidthBorderIsAllowedWhileAreaStaysHalf() throws {
        // 边界值：左右各 250px 白边（恰为宽度的 25%），内容 500×1200（剩余面积恰 50%）→ 允许裁。
        var pixels = makeCanvas(width: 1000, height: 1200, color: white)
        fillContent(&pixels, width: 1000, x: 250, y: 0, w: 500, h: 1200)
        assertTrimmed(try makeImage(width: 1000, height: 1200, pixels: pixels),
                      to: CGRect(x: 250, y: 0, width: 500, height: 1200),
                      "25% 上限与 50% 面积同时取等号")
    }

    // MARK: - 验收 9：左右各 20% 白

    func testTwentyPercentWhiteSideBordersAreTrimmedToSixtyPercentArea() throws {
        // Given 1000×1200，仅左右各 20%（200px）白，内容 600×1200，分界清晰
        var pixels = makeCanvas(width: 1000, height: 1200, color: white)
        fillContent(&pixels, width: 1000, x: 200, y: 0, w: 600, h: 1200)
        let image = try makeImage(width: 1000, height: 1200, pixels: pixels)
        let result = BorderTrimmer.trim(image)

        // Then 左右各裁 200，剩 600×1200（60% 面积 ≥ 50%）
        assertTrimmed(image, to: CGRect(x: 200, y: 0, width: 600, height: 1200))
        assertColor(try pixel(in: result.image, x: 0, y: 0), equals: contentColor(x: 0, y: 0),
                    "裁后左上角应是内容")
        assertColor(try pixel(in: result.image, x: 599, y: 1199), equals: contentColor(x: 599, y: 1199),
                    "裁后右下角应是内容")
    }

    // MARK: - 验收 10：全黑 / 全白原样输出

    func testAllBlackAndAllWhiteImagesAreUnchanged() throws {
        assertUnchanged(try makeImage(width: 1000, height: 1200,
                                      pixels: makeCanvas(width: 1000, height: 1200, color: black)),
                        "全黑图")
        assertUnchanged(try makeImage(width: 1000, height: 1200,
                                      pixels: makeCanvas(width: 1000, height: 1200, color: white)),
                        "全白图")
    }

    // MARK: - 验收 12：黑色状态栏 + 底部 Home 横条（3b）

    func testBlackStatusBarAndHomeIndicatorAreTrimmed() throws {
        // 基底：1170×2532 带纹理合成内容（顶部行近黑 0%、近白 0%，像素统计等价于
        // `similar/screenshots/截图_02.png` 1256×2720 等比缩到宽 1170；单测不引用本机 testdata，
        // 按定稿用代码合成内容，语义相同）。
        // 上方 132px 纯黑状态栏带（时间文字 / 信号 / 电量 / 灵动岛，元素约 13.5% 带面积），
        // 下方 34px 纯黑带 + 134×5 白色 Home 横条 → 顶/底带整条裁掉，裁回 1170×2532。
        let image = try makeScreenshot(mainColor: black, elementColor: (r: 245, g: 245, b: 245))
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2532),
                      "黑色状态栏 + Home 横条")
    }

    // MARK: - 验收 13：白色状态栏 + 深色元素

    func testWhiteStatusBarWithDarkElementsIsTrimmed() throws {
        // 同上但状态栏带为纯白、元素为深色小块（含黑色灵动岛药丸——它的黑算元素像素）→ 裁回 1170×2532。
        let image = try makeScreenshot(mainColor: white, elementColor: (r: 40, g: 40, b: 40))
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2532),
                      "白色状态栏 + 深色元素")
    }

    // MARK: - 验收 14：少量文字可裁；超限元素退回纯行且不吞内容

    func testStatusBarWithSmallExtraWordsIsTrimmed() throws {
        // 顶带内再加一行 3 个小词（总元素占比约 14.0%，仍 ≤ 25%）→ 顶带照常裁掉。
        let image = try makeScreenshot(mainColor: black,
                                       elementColor: (r: 245, g: 245, b: 245),
                                       extraWords: true)
        assertTrimmed(image, to: CGRect(x: 0, y: 132, width: 1170, height: 2532),
                      "状态栏 + 3 个小词")
    }

    func testOversizedStatusBarElementsFallBackToPureRowsWithoutEatingContent() throws {
        // (a) 元素占比过大（一块 300×40 的白块把带内某几行主色压到 80% 以下）→
        //     3b 不成立、退回纯行；纯行紧接的那行边框色占比 ≥ 50% → 顶带不裁。
        //     底部的 Home 横条带仍是独立的小元素带，照常裁掉 34px（不吞内容区）。
        let bigBlock = try makeScreenshot(mainColor: black,
                                          elementColor: (r: 245, g: 245, b: 245),
                                          bigBlock: true)
        assertTrimmed(bigBlock, to: CGRect(x: 0, y: 0, width: 1170, height: 2664),
                      "元素超限：顶带不裁，仅裁底带 34px")

        // (b) 有一块外接宽度超过该边长度 25%（用 61 行、每行 10px 的斜向 8 连通块，
        //     外接宽 370px > 25% × 1170 = 292.5px）→ 不满足「小元素」→ 顶带不裁；同样不吞内容。
        let wideBlock = try makeScreenshot(mainColor: black,
                                           elementColor: (r: 245, g: 245, b: 245),
                                           wideDiagonal: true)
        assertTrimmed(wideBlock, to: CGRect(x: 0, y: 0, width: 1170, height: 2664),
                      "单块外接宽超 25%：顶带不裁，仅裁底带 34px")
    }

    // MARK: - 2026-12-17 定稿：3b 只用于上下两边

    func testSideBorderWithElementsIsNotTrimmedBy3b() throws {
        // 左边 60px 纯黑竖条（全高），带内有一个 20×30 的灰色小块（非近黑/近白，算元素像素）。
        // 3b 仅用于上下两边，左右竖边只按 3a 纯列判定：
        // 列 0..9 纯黑 → pureEnd = 10；第 10 列因小块被破坏，边框色占比 97.5% ≥ 50% → 分界条件不满足 → 不裁。
        // （若误对左边启用 3b：主色黑 ≥ 80%、小块 20×30 远小于边长的 25% 且离内侧边界 30px ≥ 2px，
        //   会被整体裁掉 60px——本用例锁住「左右竖边不启用 3b」。）
        var pixels = makeCanvas(width: 1000, height: 1200, color: black)
        fillContent(&pixels, width: 1000, x: 0, y: 0, w: 1000, h: 1200)
        fillRect(&pixels, width: 1000, x: 0, y: 0, w: 60, h: 1200, color: black)
        fillRect(&pixels, width: 1000, x: 10, y: 100, w: 20, h: 30, color: (r: 128, g: 128, b: 128))
        assertUnchanged(try makeImage(width: 1000, height: 1200, pixels: pixels),
                        "左右竖边不启用 3b：带小元素的黑色竖边不裁")

        // 对照：纯色左竖边（无元素）仍由 3a 纯列裁掉 60px。
        var pure = makeCanvas(width: 1000, height: 1200, color: black)
        fillContent(&pure, width: 1000, x: 0, y: 0, w: 1000, h: 1200)
        fillRect(&pure, width: 1000, x: 0, y: 0, w: 60, h: 1200, color: black)
        assertTrimmed(try makeImage(width: 1000, height: 1200, pixels: pure),
                      to: CGRect(x: 60, y: 0, width: 940, height: 1200),
                      "纯色左竖边由 3a 裁掉")
    }

    // MARK: - 验收 17：保守口径（已知预期，不当缺陷）

    func testConservativeKnownExpectations() throws {
        // 已知限制 ③：常见 App 截屏状态栏紧接同色页面 —— 白色状态栏紧接着白色网页内容：
        // 带后第一行白色占比约 64%（≥ 50%）→ 分界条件不满足 → 不裁。
        // 主人 12-17 确认：常见 App 截屏状态栏紧接同色页面不裁，宁可少裁不误裁。
        var whitePage = makeCanvas(width: 1170, height: 2664, color: white)
        fillContent(&whitePage, width: 1170, x: 0, y: 132, w: 1170, h: 2532, seed: 9)
        fillScreenshotElements(&whitePage, width: 1170, top: 0, elementColor: (r: 40, g: 40, b: 40))
        // 白页顶部 200 行：右侧 750px 仍是近白（白色页面），左侧 420px 是内容 → 白色占比约 64%。
        fillRect(&whitePage, width: 1170, x: 0, y: 132, w: 1170, h: 200, color: white)
        fillContent(&whitePage, width: 1170, x: 0, y: 132, w: 420, h: 200, seed: 10)
        assertUnchanged(try makeImage(width: 1170, height: 2664, pixels: whitePage),
                        "白色状态栏 + 白色页面（带后首行白色约 64%）")

        // 已知限制 ②：深色模式状态栏常不是纯黑（#1C1C1E，max = 28 > 10）：
        // 贴边行不满足纯行条件 → 整条带不进入 3b → 不裁。
        var darkBar = makeCanvas(width: 1170, height: 2664, color: (r: 28, g: 28, b: 30))
        fillContent(&darkBar, width: 1170, x: 0, y: 132, w: 1170, h: 2532, seed: 12)
        fillScreenshotElements(&darkBar, width: 1170, top: 0, elementColor: (r: 245, g: 245, b: 245))
        assertUnchanged(try makeImage(width: 1170, height: 2664, pixels: darkBar),
                        "深色模式状态栏 #1C1C1E 不是近黑，不裁")

        // 已知限制 ①：深色内容 + 纯黑边框（夜景照 / 深色界面截屏）：内容区首行仍有 60% 近黑（≥ 50%）→
        // 分界条件不满足 → 不裁（哪怕四条边都是纯黑）。
        let width = 1000, height = 1200
        var darkContent = makeCanvas(width: width, height: height, color: black)
        for y in 60..<1140 {
            for x in 60..<940 {
                let color: RGB = (x + y * 3) % 5 < 3 ? black : (r: 70, g: 60, b: 50)
                setPixel(&darkContent, width: width, x: x, y: y, color: color)
            }
        }
        assertUnchanged(try makeImage(width: width, height: height, pixels: darkContent),
                        "深色内容 + 纯黑边框不裁")
    }

    // MARK: - 验收 5 / 16：仓库真图（CI 可跑）

    func testRepositoryFixturesAreNotTrimmed() throws {
        // 仓库自带 14 张真图（白底棚拍 / 实景灵感 / 平铺合照）：本身都没有纯色边框，全部不裁。
        // （本机 testdata 的 wardrobe 40 张、similar/screenshots 5 张、inspiration/group 同算法实测均不裁；
        //   单测不引用本机 testdata 绝对路径，CI 用仓库内真图覆盖真实图像。）
        let names = [
            "item_01.jpg", "item_02.jpg", "item_03.jpg", "item_04.jpg", "item_05.jpg", "item_06.jpg",
            "insp_01.jpg", "insp_02.jpg", "insp_03.jpg", "insp_04.jpg", "insp_05.jpg",
            "group_01.jpg", "group_02.jpg", "group_03.jpg",
        ]
        for name in names {
            let image = try loadFixture(name)
            assertUnchanged(image, "真图 \(name) 不应被裁")
        }
    }

    func testRepositoryFixturesWrappedInSyntheticBordersTrimBackToOriginalSize() throws {
        // 任取 5 张白底单品真图（item_01..05），四周各加 60px 纯黑 / 纯白边框 → 裁回原尺寸。
        let names = ["item_01.jpg", "item_02.jpg", "item_03.jpg", "item_04.jpg", "item_05.jpg"]
        for name in names {
            let content = try loadFixture(name)
            let expected = CGRect(x: 60, y: 60, width: content.width, height: content.height)
            let variants: [(String, RGB)] = [("黑", black), ("白", white)]
            for (label, color) in variants {
                let bordered = try wrap(content, border: 60, color: color)
                assertTrimmed(bordered, to: expected, "\(name) + 60px \(label)边 → 裁回原尺寸")
            }
        }
    }

    // MARK: - 验收 11 的素材：border_01.jpg 的直接裁剪期望

    func testBorderFixtureTrimsToExpectedSize() throws {
        // UI 夹具 border_01.jpg：1170×2532，上下黑 60 + 左右黑 24，内容 1122×2412 在 (24, 60)；
        // 直接裁剪期望 1122×2412（原图像素坐标）。U2 界面用例由 P7 走 ImagePipeline 验证。
        // 注：经 ImagePipeline 入库时按 B8 第 1 条先解码到长边 2400（1170×2532 → 约 1109×2400），
        // 再在解码像素上裁剪，实际约 1065×2288；三档长边仍为 1800/1200/320（preview 约 559×1200）。
        let image = try loadFixture("border_01.jpg")
        XCTAssertEqual(image.width, 1170)
        XCTAssertEqual(image.height, 2532)
        let result = BorderTrimmer.trim(image)
        assertTrimmed(image, to: CGRect(x: 24, y: 60, width: 1122, height: 2412))
        // 裁后四角不是纯黑（内容本身）。
        for (x, y) in [(0, 0), (1121, 0), (0, 2411), (1121, 2411)] {
            let color = try pixel(in: result.image, x: x, y: y)
            XCTAssertGreaterThan(max(color.r, max(color.g, color.b)), 20,
                                 "裁后角 (\(x),\(y)) 不应是纯黑边框")
        }
    }

    // MARK: - ImagePipeline 接入（验收 11 的核心：入库时去边、三档同一边界）

    func testImagePipelineTrimsBeforeGeneratingTiers() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BorderTrimmerTests-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = MediaStore(root: root)
        try media.prepare()

        let variants: [(String, RGB)] = [("黑", black), ("白", white)]
        for (label, borderColor) in variants {
            // 1120×1320：内容 1000×1200 在 (60, 60)，四周 60px 纯色边框（PNG 无损，避免 JPEG 振铃干扰断言）。
            var pixels = makeCanvas(width: 1120, height: 1320, color: borderColor)
            fillContent(&pixels, width: 1120, x: 60, y: 60, w: 1000, h: 1200)
            let bordered = try makeImage(width: 1120, height: 1320, pixels: pixels)
            let png = try pngData(of: bordered)
            let prepared = try ImagePipeline.prepare(data: png, store: media)

            // 去边在生成三档之前：三档都基于裁后的 1000×1200，不再带 60px 边框。
            // 档位不变：original ≤1800、preview ≤1200、thumb 长边 320，小图不放大。
            let original = try pixelSize(of: prepared.originalURL)
            XCTAssertEqual(Int(original.width), 1000, "\(label)边：original 档应同一边界")
            XCTAssertEqual(Int(original.height), 1200, "\(label)边")
            let preview = try pixelSize(of: prepared.previewURL)
            XCTAssertEqual(Int(preview.width), 1000, "\(label)边：preview 档应同一边界")
            XCTAssertEqual(Int(preview.height), 1200, "\(label)边")
            let thumb = try pixelSize(of: prepared.thumbURL)
            XCTAssertEqual(Int(thumb.height), 320, "\(label)边：thumb 长边保持 320")
            XCTAssertEqual(Int(thumb.width), 267, "\(label)边：1000×1200 等比缩小")
            XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 320)

            // 预览四角应是内容而不是边框：解码 preview 抽查左上 / 右下像素。
            let previewImage = try loadImage(url: prepared.previewURL)
            let topLeft = try pixel(in: previewImage, x: 0, y: 0)
            let bottomRight = try pixel(in: previewImage, x: previewImage.width - 1, y: previewImage.height - 1)
            XCTAssertTrue(abs(topLeft.r - 80) <= 12, "\(label)边：预览左上角应接近内容色 (80,70,60)")
            XCTAssertGreaterThan(bottomRight.r, 100, "\(label)边：预览右下角应是内容而非边框")
        }
    }

    // MARK: - 合成截图

    /// 状态栏元素布局（相对顶带左上角 `(x, y, w, h)`，按 1170 宽写死）：时间 3 个字块、信号 4 格、
    /// 电量、灵动岛药丸、右侧图标与两个小图标；单行元素最多 228px（19.5% < 20%），
    /// 总元素面积约 13.5% 带面积（≈15%，≤ 25%）。所有元素均离带内侧边界 ≥ 6px（≥ 2px 要求）。
    private static let statusBarElementRects: [(x: Int, y: Int, w: Int, h: Int)] = [
        (525, 14, 120, 41),   // 灵动岛药丸（黑带里画成 #1C1C1E「另一种黑」，白带里画成纯黑）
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

    private func fillScreenshotElements(_ pixels: inout [UInt8],
                                        width: Int,
                                        top: Int,
                                        elementColor: RGB) {
        for (index, rect) in Self.statusBarElementRects.enumerated() {
            // 灵动岛：黑带上画「另一种黑」#1C1C1E（max = 30 > 10 → 算元素像素）；白带上画纯黑。
            let color: RGB
            if index == 0 {
                color = elementColor.r > 128 ? (r: 0, g: 0, b: 0) : (r: 28, g: 28, b: 30)
            } else {
                color = elementColor
            }
            fillRect(&pixels, width: width, x: rect.x, y: top + rect.y, w: rect.w, h: rect.h, color: color)
        }
    }

    /// 1170×(2532+132+34) 合成截图：黑色/白色 132px 状态栏带 + 2532px 带纹理内容 + 34px 黑底带与
    /// 134×5 Home 横条（按 1170 宽写死）。内容像素统计等价于 `similar/screenshots/截图_02.png`
    /// 等比缩到宽 1170（顶部行近黑 0%、近白 0%），但用代码合成以满足单测 CI 可跑、不引用本机 testdata。
    private func makeScreenshot(mainColor: RGB,
                                elementColor: RGB,
                                extraWords: Bool = false,
                                wideDiagonal: Bool = false,
                                bigBlock: Bool = false) throws -> CGImage {
        let width = 1170
        let contentHeight = 2532
        let topHeight = 132
        let bottomHeight = 34
        let height = contentHeight + topHeight + bottomHeight
        var pixels = makeCanvas(width: width, height: height, color: mainColor)
        fillContent(&pixels, width: width, x: 0, y: topHeight, w: width, h: contentHeight, seed: 1)
        fillScreenshotElements(&pixels, width: width, top: 0, elementColor: elementColor)

        if extraWords {
            // 一行 3 个小词（每词 30×9），放在元素较少的行上，总元素占比约 14.0%（≤ 25%）。
            for word in 0..<3 {
                fillRect(&pixels, width: width, x: 280 + word * 65, y: 106, w: 30, h: 9, color: elementColor)
            }
        }
        if wideDiagonal {
            // 8 连通的斜向块：61 行、每行 10px（相邻行水平错 6px 保持 8 连通），
            // 外接宽 370px > 该边长度 25%（292.5px），但每行只占 0.9% 宽度（主色仍 ≥ 80% 并入候选带）
            // → 触发「单块外接宽超 25%」拒绝；块离带内侧边界 11px（≥ 2px）。
            for step in 0..<61 {
                fillRect(&pixels, width: width, x: 200 + step * 6, y: 60 + step, w: 10, h: 1, color: elementColor)
            }
        }
        if bigBlock {
            // 一块 300×40 的元素：该带内行主色不足 80% → 候选带提前结束；
            // 紧随其后的行主色占比约 60%（≥ 50%）→ 分界条件不满足；退回纯行后同样不裁。
            fillRect(&pixels, width: width, x: 300, y: 60, w: 300, h: 40, color: elementColor)
        }

        // 底部 34px 黑带 + 134×5 白色 Home 横条（离带内侧边界 21px，宽 134 ≤ 25% × 1170 = 292.5）。
        let bottomStart = topHeight + contentHeight
        fillRect(&pixels, width: width, x: 0, y: bottomStart, w: width, h: bottomHeight, color: black)
        fillRect(&pixels, width: width, x: width / 2 - 67, y: height - 13, w: 134, h: 5, color: elementColor)
        return try makeImage(width: width, height: height, pixels: pixels)
    }

    // MARK: - 工具：像素画布

    private typealias RGB = (r: Int, g: Int, b: Int)

    private let black: RGB = (r: 0, g: 0, b: 0)
    private let white: RGB = (r: 255, g: 255, b: 255)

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

    /// 带纹理的「内容」像素：三通道都落在 60..179，既不是近黑也不是近白，且行内不纯色。
    private func contentColor(x: Int, y: Int, seed: Int = 0) -> RGB {
        (r: 80 + (x * 7 + y * 3 + seed * 13) % 100,
         g: 70 + (x * 5 + y * 11 + seed * 17) % 100,
         b: 60 + (x * 3 + y * 7 + seed * 19) % 100)
    }

    private func fillContent(_ pixels: inout [UInt8],
                             width: Int,
                             x: Int,
                             y: Int,
                             w: Int,
                             h: Int,
                             seed: Int = 0) {
        for yy in 0..<h {
            for xx in 0..<w {
                setPixel(&pixels, width: width, x: x + xx, y: y + yy,
                         color: contentColor(x: xx, y: yy, seed: seed))
            }
        }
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

    // MARK: - 工具：断言与读图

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

    private func assertColor(_ actual: RGB,
                             equals expected: RGB,
                             _ message: String = "",
                             file: StaticString = #filePath,
                             line: UInt = #line) {
        XCTAssertEqual(actual.r, expected.r, message, file: file, line: line)
        XCTAssertEqual(actual.g, expected.g, message, file: file, line: line)
        XCTAssertEqual(actual.b, expected.b, message, file: file, line: line)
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

    private func pixel(in image: CGImage, x: Int, y: Int) throws -> RGB {
        let (pixels, width, _) = try rgbaPixels(of: image)
        let offset = (y * width + x) * 4
        return (r: Int(pixels[offset]), g: Int(pixels[offset + 1]), b: Int(pixels[offset + 2]))
    }

    private func pixelSize(of url: URL) throws -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw AppFailure.invalid
        }
        return CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    private func loadImage(url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppFailure.invalid
        }
        return image
    }

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("OOTDUITests/Fixtures")
    }

    private func loadFixture(_ name: String) throws -> CGImage {
        let url = fixturesDirectory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AppFailure.invalid
        }
        return try loadImage(url: url)
    }

    private func pngData(of image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else { throw AppFailure.invalid }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), buffer.length > 0 else { throw AppFailure.invalid }
        return buffer as Data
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
}
