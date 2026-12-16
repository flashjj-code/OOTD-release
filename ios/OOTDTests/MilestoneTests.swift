import XCTest
import UIKit
@testable import OOTD

final class MilestoneTests: XCTestCase {
    func testAllAssetsAndAliases() {
        XCTAssertEqual(Set(silhouettes).count, 34)
        for i in silhouettes.indices {
            XCTAssertNotNil(UIImage(named: "Garment" + String(i)))
        }
        for name in ["手表", "腕表", "发夹", "皮带手表"] {
            XCTAssertEqual(silhouette(name, "accessory"), "配饰")
        }
        for name in ["皮带", "腰带"] { XCTAssertEqual(silhouette(name, "accessory"), "腰带") }
        for name in ["墨镜", "太阳镜", "眼镜"] { XCTAssertEqual(silhouette(name, "accessory"), "眼镜") }
        for name in ["长袖T恤", "打底T恤"] { XCTAssertEqual(silhouette(name, "inner"), "长袖T恤") }
        XCTAssertEqual(silhouette("打底衫", "inner"), "打底衫")
        XCTAssertEqual(silhouette("长袖衬衫", "inner"), "T恤")
    }

    func testClampAllHandles() {
        for corner in 0...4 {
            for delta in [-3.0, -0.2, 0.0, 0.7, 4.0] {
                let box = CropBox.move([0.1, 0.3, 0.7, 0.4], corner: corner, dx: delta, dy: -delta)
                for index in 0...1 {
                    XCTAssertGreaterThanOrEqual(box[index], 0)
                    XCTAssertGreaterThanOrEqual(box[index + 2], 0.05)
                    XCTAssertLessThanOrEqual(box[index] + box[index + 2], 1)
                }
            }
        }
        XCTAssertEqual(CropBox.clamp([]), [0.1, 0.1, 0.8, 0.8])
    }

    @MainActor func testFlatlayRequiresAllImages() throws {
        let items = [
            Garment(id: "one", layers: ["inner"], style_type: "衬衫"),
            Garment(id: "two", layers: ["bottom"], style_type: "西裤"),
        ]
        XCTAssertNil(FlatlayExporter.render(items, [:]))
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let png = try XCTUnwrap(FlatlayExporter.render(items, ["one": tile, "two": tile]))
        let image = try XCTUnwrap(UIImage(data: png)?.cgImage)
        XCTAssertEqual(image.width, 1280)
        XCTAssertEqual(image.height, 1580)
    }
}
