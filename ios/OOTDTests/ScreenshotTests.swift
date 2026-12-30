import XCTest
import SwiftUI
import UIKit
import SwiftData
@testable import OOTD

/// 在模拟器内离屏渲染 OOTD 2.3 的 8 个页面，输出 390 x 844 @3x（1170 x 2532）真图。
/// 全程用 UIHostingController + UIGraphicsImageRenderer，不需要 Xcode 预览、不需要真机、不联网：
/// 数据来自 `isStoredInMemoryOnly` 的 `LocalStore`，图片来自本地 `MediaStore` 现场生成的 JPEG。
/// V2.3 新增 `07-settings-ai`（直接宿主 SettingsView，AI 助手区块随 P2 合入后出现在真图里）与
/// `08-trash`（种子 2 件回收站数据 + TrashView）；`04-wardrobe-trip-result` 增加倾向行与「自选搭配」。
final class ScreenshotTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)
    private static let names = [
        "01-looks",
        "02-look-detail",
        "03-wardrobe-all",
        "04-wardrobe-trip-result",
        "05-wardrobe-needs",
        "06-wardrobe-declutter",
        "07-settings-ai",
        "08-trash",
    ]

    @MainActor
    func testEightScreens() async throws {
        let folder = shotFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let book = try makeBook()
        let window = try host(book)
        await settle(window, 2.0)

        for name in Self.names {
            // 07/08 的宿主根视图与 Album 不同（直接宿主 SettingsView / TrashView），各自开一屏窗口截图。
            if name == "07-settings-ai" || name == "08-trash" {
                try prepareExtra(book, name)
                let extra = try host(extraRoot(book, name))
                await settle(extra, 1.8)
                scrollToTop(in: extra)
                await settle(extra, 0.8)
                verify(book, name)
                try capture(name, folder, extra)
                extra.isHidden = true
                extra.rootViewController = nil
                continue
            }
            try await configure(book, name)
            await settle(window, 1.8)
            // 每屏都从顶部开始：上一屏的滚动残留会把本屏最顶部的内容（例如 04 屏的「可搭灵感」横条）顶出画面。
            scrollToTop(in: window)
            await settle(window, 0.8)
            scrollToTop(in: window)
            verify(book, name)
            try capture(name, folder, window)
        }
        window.isHidden = true
        window.rootViewController = nil
    }

    // MARK: - 数据

    @MainActor
    private func makeBook() throws -> Catalog {
        let root = URL.temporaryDirectory.appendingPathComponent("ootd-shots-" + UUID().uuidString.lowercased())
        let media = MediaStore(root: root)
        try media.prepare()
        let store = try LocalStore.inMemory(media: media)
        let book = Catalog(store: store, media: media)
        try seed(book)
        return book
    }

    @MainActor
    private func seed(_ book: Catalog) throws {
        let media = book.media
        for spec in ShotData.items {
            let id = spec.id
            try write(art(index: spec.art, size: CGSize(width: 660, height: 880), background: true),
                      "Media/originals/\(id).jpg", media)
            try write(art(index: spec.art, size: CGSize(width: 360, height: 480), background: true),
                      "Media/previews/\(id).jpg", media)
            try write(art(index: spec.art, size: CGSize(width: 180, height: 240), background: true),
                      "Media/thumbs/\(id).jpg", media)
            let color = try ColorEngine.color(name: spec.colorName, hex: spec.colorHex)
            let draft = ItemDraft(id: id,
                                  styleType: spec.styleType,
                                  fit: spec.fit,
                                  layers: spec.layers,
                                  colorName: color.colorName,
                                  colorHex: color.colorHex,
                                  originalImagePath: "Media/originals/\(id).jpg",
                                  previewImagePath: "Media/previews/\(id).jpg",
                                  thumbImagePath: "Media/thumbs/\(id).jpg")
            try book.store.insertItem(draft)
        }
        for spec in ShotData.looks {
            let id = spec.id
            try write(lookArt(spec.arts, size: CGSize(width: 660, height: 880)), "Media/originals/\(id).jpg", media)
            try write(lookArt(spec.arts, size: CGSize(width: 360, height: 480)), "Media/previews/\(id).jpg", media)
            try write(lookArt(spec.arts, size: CGSize(width: 180, height: 240)), "Media/thumbs/\(id).jpg", media)
            let draft = LookDraft(id: id,
                                  season: spec.season,
                                  coverImagePath: "Media/originals/\(id).jpg",
                                  previewImagePath: "Media/previews/\(id).jpg",
                                  thumbImagePath: "Media/thumbs/\(id).jpg",
                                  slots: spec.slots.map { slot in
                                      SlotDraft(id: slot.id,
                                                layer: slot.layer,
                                                styleType: slot.styleType,
                                                fit: slot.fit,
                                                colorName: slot.colorName,
                                                colorHex: slot.colorHex)
                                  })
            try book.store.insertLook(draft)
        }
        // 断舍离需要 14 天以外的单品；截图用的数据统一把入库时间推到 20 天前。
        let context = book.store.context
        let entities = try context.fetch(FetchDescriptor<WardrobeItemEntity>())
        let old = Date().addingTimeInterval(-20 * 86_400)
        for entity in entities {
            entity.createdAt = old
            entity.updatedAt = old
        }
        try context.save()
        book.reload()
    }

    @MainActor
    private func configure(_ book: Catalog, _ name: String) async throws {
        book.route = []
        book.closetRoute = []
        book.closetSelecting = false
        book.closetSelection = []
        book.tripPlan = nil
        book.needs = nil
        switch name {
        case "01-looks":
            book.tab = 0
            book.season = "spring_autumn"
            book.refreshLooks()
        case "02-look-detail":
            book.tab = 0
            book.refreshLooks()
            book.route = [ShotData.looks[0].id]
        case "03-wardrobe-all":
            book.tab = 1
            book.closetSegment = "全部"
            book.refreshWardrobe()
            // 衣橱按 createdAt 降序展示，所以「屏幕上排在最前面的 2 件」= clothes.prefix(2)，
            // 注入的 ID 必须取真实渲染出来的那 2 件，否则勾选会落在屏幕外看不见的下排单品上。
            let firstTwo = book.clothes.prefix(2).compactMap(\.id)
            XCTAssertEqual(firstTwo.count, 2, "衣橱 mock 数据至少要有 2 件")
            XCTAssertTrue(firstTwo.allSatisfy { book.item($0) != nil }, "注入的单品 id 必须真实存在")
            book.closetSelecting = true
            book.closetSelection = Set(firstTwo)
            XCTAssertEqual(book.closetSelection.count, 2, "03 屏必须真的选中 2 件")
            XCTAssertTrue(book.isBatchEditing, "选中 2 件时必须进入多选操作态（隐藏双 Tab 底栏）")
        case "04-wardrobe-trip-result":
            book.tab = 1
            book.refreshWardrobe()
            // TripView 首次出现时从方案恢复选择。先完成异步打包，避免 revision 刷新按空选择重算。
            book.tripPlan = try await book.planTrip(season: "spring_autumn", nights: 3)
            book.closetSegment = "出游"
            // 匹配灵感为空时「可搭灵感」横条按空态隐藏，04 屏就只剩平铺画布。
            XCTAssertFalse(book.tripPlan?.looks.isEmpty ?? true, "04 屏 mock 必须带匹配灵感")
            XCTAssertFalse(book.tripPlan?.items.isEmpty ?? true, "04 屏 mock 必须带打包单品")
            XCTAssertEqual(book.tripPlan?.tendency, .minimal, "04 屏应带倾向行（极简）")
            XCTAssertFalse(book.tripThemeOptions.isEmpty, "04 屏主题色色系行需要衣橱里实际有衣服的色系")
        case "05-wardrobe-needs":
            book.tab = 1
            book.closetSegment = "暂缺"
            book.refreshWardrobe()
            book.scanNeeds()
        default:
            book.tab = 1
            book.closetSegment = "断舍离"
            book.refreshWardrobe()
        }
        book.revision += 1
    }

    /// 07/08 的额外数据准备：`08-trash` 把两件单品软删进回收站（剩 3 天与 20 天各一件）。
    @MainActor
    private func prepareExtra(_ book: Catalog, _ name: String) throws {
        guard name == "08-trash" else { return }
        let now = Date()
        try book.store.deleteItems(ids: ["item12"], source: TrashSource.app.rawValue,
                                   now: now.addingTimeInterval(-27 * 86_400))
        try book.store.deleteItems(ids: ["item13"], source: TrashSource.app.rawValue,
                                   now: now.addingTimeInterval(-10 * 86_400))
        book.reload()
    }

    /// 07/08 的宿主根视图：07 直接宿主设置页（AI 助手区块依赖 P2 合入的 SettingsView），08 宿主最近删除页。
    @MainActor
    @ViewBuilder
    private func extraRoot(_ book: Catalog, _ name: String) -> some View {
        if name == "07-settings-ai" {
            SettingsView()
                .environmentObject(book)
        } else {
            NavigationStack {
                TrashView()
                    .environmentObject(book)
            }
        }
    }

    @MainActor
    private func write(_ data: Data, _ relative: String, _ media: MediaStore) throws {
        let url = media.url(for: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    private func art(index: Int, size: CGSize, background: Bool) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = background
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            if background {
                UIColor(red: 0.949, green: 0.933, blue: 0.902, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            let art = UIImage(named: "Garment" + String(index)) ?? UIImage()
            let side = min(size.width, size.height) * 0.7
            art.draw(in: CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side))
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }

    @MainActor
    private func lookArt(_ indexes: [Int], size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.949, green: 0.933, blue: 0.902, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let count = max(1, indexes.count)
            let cell = size.width / CGFloat(count)
            for (slot, index) in indexes.enumerated() {
                let art = UIImage(named: "Garment" + String(index)) ?? UIImage()
                let side = min(cell, size.height) * 0.72
                art.draw(in: CGRect(x: cell * CGFloat(slot) + (cell - side) / 2,
                                    y: (size.height - side) / 2,
                                    width: side,
                                    height: side))
            }
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }

    // MARK: - 渲染

    /// 截图前最后一次核对：注入的多选态 / 出游结果不能被视图时序冲掉（防回归）。
    @MainActor
    private func verify(_ book: Catalog, _ name: String) {
        switch name {
        case "03-wardrobe-all":
            XCTAssertTrue(book.closetSelecting, "03 屏多选态在渲染前被重置")
            XCTAssertEqual(book.closetSelection.count, 2, "03 屏选中数在渲染前被重置")
            XCTAssertTrue(book.isBatchEditing, "03 屏多选操作底栏的显示条件在渲染前不成立")
        case "04-wardrobe-trip-result":
            XCTAssertFalse(book.tripPlan?.looks.isEmpty ?? true, "04 屏「可搭灵感」数据在渲染前被清空")
            XCTAssertEqual(book.tripSelection.ids, book.tripPlan?.looks.map(\.id) ?? [], "04 屏选择顺序应与展示方案一致")
            XCTAssertEqual(book.tripPlan?.tendency, .minimal, "04 屏倾向行被重置")
        case "07-settings-ai":
            // 默认开关值来自 LocalSettings（查看开 / 改动关）；AI 区块本身依赖 P2 合入 SettingsView。
            XCTAssertTrue(book.settings.aiReadEnabled, "AI 查看开关默认应为开")
            XCTAssertFalse(book.settings.aiWriteEnabled, "AI 改动开关默认应为关")
        case "08-trash":
            let items = (try? book.trashItems()) ?? []
            XCTAssertEqual(items.count, 2, "08 屏最近删除应有 2 件种子数据")
            XCTAssertEqual(items.map { $0.daysLeft() }.sorted(), [3, 20], "08 屏应为剩 3 天与 20 天各一件")
        default:
            break
        }
    }

    @MainActor
    private func capture(_ name: String, _ folder: URL, _ window: UIWindow) throws {
        let image = snapshot(window)
        let png = try XCTUnwrap(image.pngData(), name)
        try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        let width = Int((image.size.width * image.scale).rounded())
        let height = Int((image.size.height * image.scale).rounded())
        XCTAssertEqual(width, 1170, name + " 宽度")
        XCTAssertEqual(height, 2532, name + " 高度")
        XCTAssertGreaterThan(inkVariance(image), 8, name + " 渲染成空白图")
        // 07 设置页是纯文字/控件（无照片），PNG 体积天然小于图片屏：按 20KB 兜底，其余屏保持 40KB。
        let minimumBytes = name == "07-settings-ai" ? 20_000 : 40_000
        XCTAssertGreaterThan(png.count, minimumBytes, name + " 文件过小")
        print("sim-shot \(name) \(width)x\(height) \(png.count) bytes")
    }

    @MainActor
    private func host(_ book: Catalog) throws -> UIWindow {
        try host(Album(book: book, settings: .constant(false)))
    }

    @MainActor
    private func host<Content: View>(_ root: Content) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.screen)
        window.overrideUserInterfaceStyle = .light
        let themed = root
            .tint(Color.ink)
            .foregroundStyle(Color.ink)
            .preferredColorScheme(.light)
        window.rootViewController = UIHostingController(rootView: themed)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    /// 让 SwiftUI 的 .task、图片加载和布局在真实 runloop 上跑够时间再截图。
    @MainActor
    private func settle(_ window: UIWindow, _ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            window.layoutIfNeeded()
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    /// 截图前把页面里所有滚动视图归零，保证看到的是「页面最顶部」。
    /// 注意 offset 要取 `-adjustedContentInset`：导航栏下面的滚动视图如果直接归零，
    /// 顶部会被安全区/导航栏顶掉一截（02 屏的季节切换条就是这么被藏起来的）。
    @MainActor
    private func scrollToTop(in window: UIWindow) {
        guard let root = window.rootViewController?.view else { return }
        for case let scroll as UIScrollView in Self.descendants(of: root) {
            let top = CGPoint(x: -scroll.adjustedContentInset.left, y: -scroll.adjustedContentInset.top)
            scroll.setContentOffset(top, animated: false)
            scroll.layoutIfNeeded()
        }
    }

    private static func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    @MainActor
    private func snapshot(_ window: UIWindow) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: Self.screen, format: format)
        var image = renderer.image { _ in
            _ = window.drawHierarchy(in: CGRect(origin: .zero, size: Self.screen), afterScreenUpdates: true)
        }
        if inkVariance(image) < 8 {
            // 后台渲染兜底：CALayer 是 y 轴向上的坐标，先把画布翻正。
            let drawn = renderer.image { context in
                context.cgContext.translateBy(x: 0, y: Self.screen.height)
                context.cgContext.scaleBy(x: 1, y: -1)
                window.layer.render(in: context.cgContext)
            }
            if inkVariance(drawn) > inkVariance(image) { image = drawn }
        }
        return image
    }

    private func inkVariance(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let width = 12
        let height = 26
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var values = [Double]()
        values.reserveCapacity(width * height)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            values.append(0.299 * Double(pixels[index]) + 0.587 * Double(pixels[index + 1]) + 0.114 * Double(pixels[index + 2]))
        }
        let mean = values.reduce(0.0, +) / Double(values.count)
        return values.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
    }

    private func shotFolder() -> URL {
        if let value = ProcessInfo.processInfo.environment["SIM_SHOTS_DIR"], !value.isEmpty {
            return URL(fileURLWithPath: value)
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/sim-shots")
    }
}

// MARK: - 截图数据

enum ShotData {
    struct ItemSpec {
        let id: String
        let styleType: String
        let fit: String
        let layers: [String]
        let colorName: String
        let colorHex: String
        let art: Int
    }

    struct SlotSpec {
        let id: String
        let layer: String
        let styleType: String
        let fit: String
        let colorName: String
        let colorHex: String
    }

    struct LookSpec {
        let id: String
        let season: String
        let arts: [Int]
        let slots: [SlotSpec]
    }

    static let items: [ItemSpec] = [
        ItemSpec(id: "item01", styleType: "风衣", fit: "廓形", layers: ["outer"], colorName: "燕麦色", colorHex: "#D6C7B0", art: 13),
        ItemSpec(id: "item02", styleType: "西装外套", fit: "修身", layers: ["outer"], colorName: "炭黑", colorHex: "#1C1B19", art: 12),
        ItemSpec(id: "item03", styleType: "夹克", fit: "宽松", layers: ["outer"], colorName: "墨绿", colorHex: "#4C5B50", art: 14),
        ItemSpec(id: "item04", styleType: "衬衫", fit: "修身", layers: ["inner"], colorName: "白", colorHex: "#FBFAF7", art: 3),
        ItemSpec(id: "item05", styleType: "针织衫", fit: "常规", layers: ["mid"], colorName: "米杏", colorHex: "#EADBC8", art: 4),
        ItemSpec(id: "item06", styleType: "西裤", fit: "直筒", layers: ["bottom"], colorName: "炭黑", colorHex: "#1C1B19", art: 16),
        ItemSpec(id: "item07", styleType: "牛仔裤", fit: "直筒", layers: ["bottom"], colorName: "雾蓝", colorHex: "#9FB1C0", art: 17),
        ItemSpec(id: "item08", styleType: "托特包", fit: "大号", layers: ["bag"], colorName: "深棕", colorHex: "#5B463A", art: 25),
        ItemSpec(id: "item09", styleType: "乐福鞋", fit: "常规", layers: ["shoes"], colorName: "深棕", colorHex: "#5B463A", art: 20),
        ItemSpec(id: "item10", styleType: "运动鞋", fit: "常规", layers: ["shoes"], colorName: "白", colorHex: "#FBFAF7", art: 22),
        ItemSpec(id: "item11", styleType: "半身裙", fit: "A字", layers: ["bottom"], colorName: "驼色", colorHex: "#B08256", art: 19),
        ItemSpec(id: "item12", styleType: "短靴", fit: "常规", layers: ["shoes"], colorName: "深棕色", colorHex: "#5C4031", art: 23),
        ItemSpec(id: "item13", styleType: "围巾", fit: "常规", layers: ["accessory"], colorName: "浅灰", colorHex: "#BDBCB8", art: 31),
    ]

    static let looks: [LookSpec] = [
        LookSpec(id: "look01", season: "spring_autumn", arts: [13, 3, 16], slots: [
            SlotSpec(id: "slot01a", layer: "outer", styleType: "风衣", fit: "廓形", colorName: "燕麦色", colorHex: "#D6C7B0"),
            SlotSpec(id: "slot01b", layer: "inner", styleType: "衬衫", fit: "修身", colorName: "白", colorHex: "#FBFAF7"),
            SlotSpec(id: "slot01c", layer: "bottom", styleType: "西裤", fit: "直筒", colorName: "炭黑", colorHex: "#1C1B19"),
        ]),
        LookSpec(id: "look02", season: "spring_autumn", arts: [12, 3, 17], slots: [
            SlotSpec(id: "slot02a", layer: "outer", styleType: "西装外套", fit: "修身", colorName: "炭黑", colorHex: "#1C1B19"),
            SlotSpec(id: "slot02b", layer: "inner", styleType: "衬衫", fit: "修身", colorName: "白", colorHex: "#FBFAF7"),
            SlotSpec(id: "slot02c", layer: "bottom", styleType: "牛仔裤", fit: "直筒", colorName: "雾蓝", colorHex: "#9FB1C0"),
        ]),
        LookSpec(id: "look03", season: "spring_autumn", arts: [14, 4, 16], slots: [
            SlotSpec(id: "slot03a", layer: "outer", styleType: "夹克", fit: "宽松", colorName: "墨绿", colorHex: "#4C5B50"),
            SlotSpec(id: "slot03b", layer: "mid", styleType: "针织衫", fit: "常规", colorName: "米杏", colorHex: "#EADBC8"),
            SlotSpec(id: "slot03c", layer: "bottom", styleType: "西裤", fit: "直筒", colorName: "炭黑", colorHex: "#1C1B19"),
        ]),
        LookSpec(id: "look04", season: "spring_autumn", arts: [13, 4, 16], slots: [
            SlotSpec(id: "slot04a", layer: "outer", styleType: "风衣", fit: "廓形", colorName: "燕麦色", colorHex: "#D6C7B0"),
            SlotSpec(id: "slot04b", layer: "inner", styleType: "高领毛衣", fit: "修身", colorName: "米色", colorHex: "#D2BD9B"),
            SlotSpec(id: "slot04c", layer: "bottom", styleType: "西裤", fit: "直筒", colorName: "炭黑", colorHex: "#1C1B19"),
        ]),
        LookSpec(id: "look05", season: "spring_autumn", arts: [12, 3, 20], slots: [
            SlotSpec(id: "slot05a", layer: "outer", styleType: "西装外套", fit: "修身", colorName: "炭黑", colorHex: "#1C1B19"),
            SlotSpec(id: "slot05b", layer: "inner", styleType: "衬衫", fit: "修身", colorName: "白", colorHex: "#FBFAF7"),
            SlotSpec(id: "slot05c", layer: "shoes", styleType: "乐福鞋", fit: "常规", colorName: "深棕", colorHex: "#5B463A"),
        ]),
        LookSpec(id: "look06", season: "spring_autumn", arts: [14, 4, 22], slots: [
            SlotSpec(id: "slot06a", layer: "outer", styleType: "夹克", fit: "宽松", colorName: "墨绿", colorHex: "#4C5B50"),
            SlotSpec(id: "slot06b", layer: "inner", styleType: "高领毛衣", fit: "修身", colorName: "米色", colorHex: "#D2BD9B"),
            SlotSpec(id: "slot06c", layer: "shoes", styleType: "运动鞋", fit: "常规", colorName: "白", colorHex: "#FBFAF7"),
        ]),
        LookSpec(id: "look07", season: "spring_autumn", arts: [13, 4, 17], slots: [
            SlotSpec(id: "slot07a", layer: "outer", styleType: "风衣", fit: "廓形", colorName: "燕麦色", colorHex: "#D6C7B0"),
            SlotSpec(id: "slot07b", layer: "mid", styleType: "针织衫", fit: "常规", colorName: "米杏", colorHex: "#EADBC8"),
            SlotSpec(id: "slot07c", layer: "bottom", styleType: "牛仔裤", fit: "直筒", colorName: "雾蓝", colorHex: "#9FB1C0"),
        ]),
        LookSpec(id: "look08", season: "spring_autumn", arts: [12, 3, 16, 25], slots: [
            SlotSpec(id: "slot08a", layer: "outer", styleType: "西装外套", fit: "修身", colorName: "炭黑", colorHex: "#1C1B19"),
            SlotSpec(id: "slot08b", layer: "inner", styleType: "衬衫", fit: "修身", colorName: "白", colorHex: "#FBFAF7"),
            SlotSpec(id: "slot08c", layer: "bottom", styleType: "西裤", fit: "直筒", colorName: "炭黑", colorHex: "#1C1B19"),
            SlotSpec(id: "slot08d", layer: "bag", styleType: "托特包", fit: "大号", colorName: "深棕", colorHex: "#5B463A"),
        ]),
    ]
}
