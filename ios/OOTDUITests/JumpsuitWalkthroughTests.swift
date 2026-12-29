import XCTest
import UIKit

@MainActor
final class JumpsuitWalkthroughTests: XCTestCase {
    private var app = XCUIApplication()

    private func start(_ scenario: String, fixture: String) {
        app.launchArguments = ["--ootd-ui-acceptance", scenario, "-AppleLanguages", "(zh-Hans)"]
        app.launchEnvironment["OOTD_WALK_SCENARIO"] = fixture
        app.launchEnvironment["OOTD_ACCEPTANCE_FIXTURES"] = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("SyntheticFixtures").path
        app.launch()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(_ target: XCUIElement, _ name: String, timeout: TimeInterval = 15) {
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "Missing \(name)")
        guard target.exists else { return }
        if !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable, "Not hittable: \(name)")
        guard target.isHittable else { return }
        target.tap()
    }

    private func openPhotoMenu() {
        let menu = element("add-photos-menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        guard menu.exists else { return }
        let frame = menu.frame
        let window = app.windows.firstMatch
        XCTAssertTrue(window.frame.contains(frame))
        window.coordinate(withNormalizedOffset: CGVector(dx: (frame.midX - window.frame.minX) / window.frame.width,
                                                         dy: (frame.midY - window.frame.minY) / window.frame.height)).tap()
        let item = app.menuItems["测试图片 1"]
        if item.waitForExistence(timeout: 5) { tap(item, "合成图片") }
        else { tap(app.buttons["测试图片 1"], "合成图片") }
    }

    // 缩略图按钮和卡片在异步图片解码前就存在。两色必须在同一张元素截图中达标。
    private func waitForFixtureColors(_ target: XCUIElement) -> Set<Int> {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while true {
            let screenshot = target.screenshot()
            let colors = fixtureColors(screenshot.image)
            if colors == [0, 1] { return colors }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                add(XCTAttachment(screenshot: screenshot))
                return colors
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    // Compare visible card pixels with the two known colors used by the generated fixture.
    // This verifies content signatures, not exact crop or high-resolution sharpness.
    private func fixtureColors(_ image: UIImage) -> Set<Int> {
        guard let cg = image.cgImage else { XCTFail("Screenshot has no pixels"); return [] }
        let width = cg.width, height = cg.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
            XCTFail("Cannot decode screenshot"); return []
        }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            XCTFail("Cannot read screenshot pixels"); return []
        }
        defer { withExtendedLifetime(context) {} }
        let references = [UIColor.systemBlue, UIColor.systemIndigo].map { color -> (Int, Int, Int) in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (Int(r * 255), Int(g * 255), Int(b * 255))
        }
        var counts = [0, 0]
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            for (index, reference) in references.enumerated() {
                if abs(Int(pixels[offset]) - reference.0) < 40 &&
                   abs(Int(pixels[offset + 1]) - reference.1) < 40 &&
                   abs(Int(pixels[offset + 2]) - reference.2) < 40 { counts[index] += 1 }
            }
        }
        return Set(counts.enumerated().compactMap { $0.element >= 30 ? $0.offset : nil })
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Jumpsuit-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func replaceStyle(_ expected: String) {
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "款式")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        guard field.exists else { return }
        tap(field, "款式")
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + expected)
        XCTAssertEqual(field.value as? String, expected)
    }

    func testLookJumpsuitRemoveVestAndReopen() {
        start("look", fixture: "look-jumpsuit")
        openPhotoMenu()
        let vest = element("draft-0-蓝色背心")
        let trousers = element("draft-0-蓝色长裤")
        XCTAssertTrue(vest.waitForExistence(timeout: 20))
        XCTAssertTrue(trousers.waitForExistence(timeout: 20))
        shot("look-before")
        tap(vest, "展开背心")
        tap(app.buttons["移除槽位"], "移除背心")
        if app.buttons["确认删除"].exists { tap(app.buttons["确认删除"], "确认移除") }
        XCTAssertFalse(vest.exists)
        tap(trousers, "展开长裤")
        replaceStyle("连体裤")
        shot("look-edited")
        tap(element("ingest-save"), "保存灵感")
        let cards = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(cards.count, 1)
        tap(cards.firstMatch, "重开灵感")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "连体裤")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "背心")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["已有 0 / 1"].exists)
        shot("look-reopened")
    }

    func testMultiSplitRemoveResizeAndReopen() {
        start("batch-upload", fixture: "split-jumpsuit")
        tap(app.buttons["衣橱"], "衣橱")
        openPhotoMenu()
        let original = element("import-photo-0")
        XCTAssertTrue(original.waitForExistence(timeout: 20))
        let originalColors = waitForFixtureColors(original)
        XCTAssertEqual(originalColors, Set([0, 1]), "原始图须包含合成夹具的两种颜色")
        shot("split-original")
        tap(element("import-split-0"), "手动拆分")
        tap(app.buttons["添加框"], "第一框")
        tap(app.buttons["添加框"], "第二框")
        shot("split-two-boxes")
        tap(element("import-confirm-boxes"), "确认拆分")
        let vest = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "背心")).firstMatch
        XCTAssertTrue(vest.waitForExistence(timeout: 30))
        tap(vest, "展开多余件")
        tap(app.buttons["移除这件"], "移除多余件")
        if app.buttons["确认移除"].exists { tap(app.buttons["确认移除"], "确认移除") }
        tap(element("import-split-0"), "重新拆分")
        let corner = element("crop-corner-2")
        XCTAssertTrue(corner.waitForExistence(timeout: 10))
        let before = corner.frame
        let point = corner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        point.press(forDuration: 0.2, thenDragTo: point.withOffset(CGVector(dx: 35, dy: 35)))
        XCTAssertNotEqual(corner.frame, before, "框角必须实际移动")
        shot("split-resized")
        // 新规则下只剩 1 个框确认会变回单件；再添一框保持拆分，未识别框在确认后移除。
        tap(app.buttons["添加框"], "再添一框保持拆分")
        tap(element("import-confirm-boxes"), "确认重新拆分")
        let trousers = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "长裤")).firstMatch
        XCTAssertTrue(trousers.waitForExistence(timeout: 30))
        let failedPiece = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "没认出来")).firstMatch
        XCTAssertTrue(failedPiece.waitForExistence(timeout: 20), "第二框应因只回填一件而处于待补全状态")
        tap(failedPiece, "展开未识别框")
        tap(app.buttons["移除这件"], "移除未识别框")
        if app.buttons["确认移除"].exists { tap(app.buttons["确认移除"], "确认移除未识别框") }
        XCTAssertFalse(failedPiece.exists)
        tap(trousers, "展开剩余件")
        replaceStyle("连体裤")
        shot("split-edited")
        tap(element("ingest-save"), "保存衣橱")
        let cards = app.buttons.matching(identifier: "closet-card")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(cards.count, 1)
        XCTAssertTrue(cards.firstMatch.label.contains("连体裤"))
        let reopenedColors = waitForFixtureColors(cards.firstMatch)
        XCTAssertEqual(originalColors.intersection(reopenedColors), Set([0, 1]))
        XCTAssertEqual(reopenedColors, Set([0, 1]), "保存卡片须保留合成图片两种颜色")
        shot("split-card-content")
        tap(cards.firstMatch, "重开单品")
        let style = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "款式")).firstMatch
        XCTAssertTrue(style.waitForExistence(timeout: 10))
        XCTAssertEqual(style.value as? String, "连体裤")
        let detailPhoto = element("item-detail-photo-loaded")
        XCTAssertTrue(detailPhoto.waitForExistence(timeout: 10), "重开后图片应可见")
        let detailColors = waitForFixtureColors(detailPhoto)
        XCTAssertEqual(originalColors.intersection(detailColors), Set([0, 1]))
        XCTAssertEqual(detailColors, Set([0, 1]),
                       "重开图片须保留输入合成素材的两种颜色")
        shot("split-reopened")
    }
}
