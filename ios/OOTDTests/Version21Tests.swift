import XCTest
import UIKit
@testable import OOTD

final class Version21Tests: XCTestCase {
    func testIntersectionAndUniquePosition() {
        let item = Garment(layers: ["inner", "bottom", "outer"])
        XCTAssertEqual(ClothingGroup.allCases.filter { $0.includes(item) }, [.outer, .top, .bottom])
        XCTAssertEqual(ClothingGroup.position(item), "outer")
        for group in ClothingGroup.allCases {
            for key in group.keys {
                let single = Garment(layers: [key])
                XCTAssertEqual(ClothingGroup.allCases.filter { $0.includes(single) }, [group])
                XCTAssertEqual(ClothingGroup.position(single), key)
            }
        }
    }

    func testCaptionsAndBadges() {
        XCTAssertEqual(Look.Counts(hit: 4, alt: 0, miss: 0).caption, "4 已有")
        XCTAssertEqual(Look.Counts(hit: 2, alt: 0, miss: 1).caption, "2 已有 · 1 缺失")
        XCTAssertEqual(Look.Counts(hit: 0, alt: 1, miss: 0).caption, "1 平替")
        XCTAssertEqual(Look.Counts(hit: 0, alt: 0, miss: 0).caption, "")
        XCTAssertEqual(RelatedLook(id: "a", thumb_image_path: "t", preview_image_path: "p", status: "manual").badge, "已有")
    }

    func testBlankAndColorChanges() {
        var item = Garment.blank
        XCTAssertEqual(item.layers, [])
        XCTAssertEqual(item.color_name, "")
        XCTAssertNil(item.color_hex)
        for section in ["", "功能层", "颜色", "版型"] { XCTAssertFalse(item.valid(section: section)) }
        item.style_type = "衬衫"
        item.fit = "修身"
        item.layers = ["inner"]
        item.color_name = "白色"
        XCTAssertTrue(item.valid)
        XCTAssertTrue(item.hasColor(in: ["白色": "#fbfaf7"]))
        item.color_name = "海蓝"
        XCTAssertFalse(item.hasColor(in: ["白色": "#fbfaf7"]))
        item.pickColor("#114477")
        XCTAssertEqual(item.color_hex, "#114477")
        XCTAssertEqual(item.color_name, "")
        XCTAssertFalse(item.valid)
        item.color_name = "  "
        XCTAssertFalse(item.valid(section: "颜色"))
        item.color_name = "海蓝"
        XCTAssertTrue(item.valid)
        XCTAssertTrue(item.hasColor(in: [:]))
        item.layers = nil
        item.layer = ""
        XCTAssertFalse(item.valid)
    }

    @MainActor func testGarmentCanvasAndMissingImageGuard() throws {
        let items = layers.map { Garment(id: $0, layers: [$0]) }
        let boxes = FlatlayCanvas.boxes(items)
        XCTAssertEqual(boxes["inner"], CGRect(x: 71, y: 0, width: 29, height: 46))
        XCTAssertEqual(boxes["bottom"], CGRect(x: 0, y: 50, width: 44, height: 50))
        XCTAssertEqual(boxes["shoes"], CGRect(x: 46, y: 76, width: 54, height: 24))
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        XCTAssertNil(FlatlayExporter.render(items, ["inner": tile]))
        let images = Dictionary(uniqueKeysWithValues: layers.map { ($0, tile) })
        let png = try XCTUnwrap(FlatlayExporter.render(items, images))
        let image = try XCTUnwrap(UIImage(data: png)?.cgImage)
        XCTAssertEqual(image.width, 1280)
        XCTAssertEqual(image.height, 1580)
    }
}
