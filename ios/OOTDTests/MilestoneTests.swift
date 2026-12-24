import XCTest
import UIKit
import SwiftUI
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

    @MainActor
    func testCropOverlayRendersInFittedImage() throws {
        let box = [0.1, 0.125, 0.3, 0.5]
        for (size, expected) in [
            (CGSize(width: 800, height: 400), CGRect(x: 40, y: 125, width: 120, height: 100)),
            (CGSize(width: 400, height: 800), CGRect(x: 120, y: 50, width: 60, height: 200))
        ] {
            let image = CropBox.fittedImage(size, in: CGSize(width: 400, height: 400))
            XCTAssertEqual(CropBox.rect(box, in: image), expected)
            let moved = CropBox.move(box, corner: 4, dx: Double(10 / image.width), dy: Double(20 / image.height))
            XCTAssertEqual(CropBox.rect(moved, in: image).minX, expected.minX + 10, accuracy: 0.001)
            XCTAssertEqual(CropBox.rect(moved, in: image).minY, expected.minY + 20, accuracy: 0.001)
            let overlay = CropOverlayView(piece: .constant(Garment(bbox: box)), dragging: .constant(false),
                                          imageRect: image).frame(width: 400, height: 400)
            let rendered = try XCTUnwrap(ImageRenderer(content: overlay).cgImage)
            func brightness(_ x: CGFloat, _ y: CGFloat) throws -> UInt8 {
                let pixel = try XCTUnwrap(rendered.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
                var a: UInt8 = 0
                try withUnsafeMutableBytes(of: &a) { bytes in
                    let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                          bitsPerComponent: 8, bytesPerRow: 1,
                                                          space: CGColorSpaceCreateDeviceGray(),
                                                          bitmapInfo: CGImageAlphaInfo.none.rawValue))
                    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                return a
            }
            XCTAssertGreaterThan(try brightness(expected.minX, expected.midY), 200)
            XCTAssertLessThan(try brightness(expected.maxX + 10, expected.midY), 10)
        }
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
        XCTAssertGreaterThan(image.height, 144)
    }
}
