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
        XCTAssertEqual(Look.Counts(hit: 1, alt: 1, miss: 1).libraryCaption, "1 已有 · 1 相近 · 1 暂缺")
        XCTAssertEqual(Look.Counts(hit: 0, alt: 0, miss: 1).libraryCaption, "1 暂缺")
        XCTAssertEqual(Look.Counts(hit: 4, alt: 0, miss: 0).caption, "4 已有")
        XCTAssertEqual(Look.Counts(hit: 2, alt: 0, miss: 1).caption, "2 已有 · 1 暂缺")
        XCTAssertEqual(Look.Counts(hit: 0, alt: 1, miss: 0).caption, "1 相近")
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
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        XCTAssertNil(FlatlayExporter.render(items, ["inner": tile]))
        // 有图读不出时不能导出，预览照常排其余衣物。
        XCTAssertEqual(FlatlayExporter.layout(items, ["inner": tile])?.boxes.keys.sorted(), ["inner"])
        XCTAssertNil(FlatlayExporter.layout(items, [:]))
        let images = Dictionary(uniqueKeysWithValues: layers.map { ($0, tile) })
        let layout = try XCTUnwrap(FlatlayExporter.layout(items, images))
        XCTAssertEqual(Set(layout.boxes.keys), Set(layers))
        let png = try XCTUnwrap(FlatlayExporter.render(items, images))
        let image = try XCTUnwrap(UIImage(data: png)?.cgImage)
        XCTAssertEqual(image.width, 1280)
        XCTAssertEqual(CGFloat(image.height), CGFloat(layout.height), accuracy: 1)
    }

    func testFlatlayKindUsesStyleEndingBeforeLayer() {
        XCTAssertEqual(FlatlayKind.of(style: "棕色短靴", layer: "outer"), .shoes)
        XCTAssertEqual(FlatlayKind.of(style: "牛仔短裤", layer: "bottom"), .shorts)
        XCTAssertEqual(FlatlayKind.of(style: "连身裤", layer: "bottom"), .dress)
        XCTAssertEqual(FlatlayKind.of(style: "针织短袖", layer: "outer"), .tee)
        XCTAssertEqual(FlatlayKind.of(style: "polo衫", layer: "mid"), .tee)
        XCTAssertEqual(FlatlayKind.of(style: "长款羽绒服", layer: "outer"), .longCoat)
        // 款式名认不出才看分层。
        XCTAssertEqual(FlatlayKind.of(style: "", layer: "outer"), .jacket)
        XCTAssertEqual(FlatlayKind.of(style: "新款", layer: "bottom"), .trousers)
    }

    func testFlatlayLayoutKeepsShapesApartAndInside() throws {
        let shapes: [(FlatlayKind, Double, Double)] = [
            (.longCoat, 60, 120), (.jacket, 90, 80), (.shirt, 80, 100), (.sweater, 100, 90), (.tee, 90, 90),
            (.trousers, 45, 110), (.skirt, 70, 80), (.dress, 50, 120), (.shorts, 80, 70), (.shoes, 120, 60),
            (.shoes, 50, 110), (.bag, 90, 80), (.hat, 90, 50), (.small, 100, 30),
        ]
        for count in [1, 5, 12, 20] {
            let pieces = (0..<count).map { i -> FlatlayLayout.Piece in
                let shape = shapes[i * 5 % shapes.count]
                return .init(id: "\(i)", kind: shape.0, width: shape.1, height: shape.2)
            }
            let layout = try XCTUnwrap(FlatlayLayout(pieces))
            XCTAssertEqual(layout.boxes.count, count)
            let canvas = CGRect(x: 0, y: 0, width: CGFloat(FlatlayLayout.width), height: CGFloat(layout.height))
                .insetBy(dx: 71.5, dy: 71.5)
            for (i, piece) in pieces.enumerated() {
                let box = try XCTUnwrap(layout.boxes[piece.id])
                XCTAssertTrue(canvas.contains(box), "\(count) 件时第 \(i) 件出界")
                XCTAssertEqual(box.width / box.height, CGFloat(piece.width / piece.height), accuracy: 0.001)
                for other in pieces[(i + 1)...] {
                    let overlap = box.intersection(try XCTUnwrap(layout.boxes[other.id]))
                    XCTAssertTrue(overlap.isNull || min(overlap.width, overlap.height) < 0.01, "\(count) 件时有重叠")
                }
            }
        }
        XCTAssertNil(FlatlayLayout([]))
    }

    /// 反馈里的情形：短靴被识别成外层，仍排在鞋的位置，明显比外套小。
    @MainActor func testBootsMarkedOuterStayWithShoes() throws {
        func tile(_ width: CGFloat, _ height: CGFloat) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
                UIColor.brown.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        let items = [
            Garment(id: "boots", layers: ["outer"], style_type: "短靴"),
            Garment(id: "coat", layers: ["outer"], style_type: "大衣"),
            Garment(id: "pants", layers: ["bottom"], style_type: "长裤"),
        ]
        let layout = try XCTUnwrap(FlatlayExporter.layout(items, [
            "boots": tile(100, 90), "coat": tile(60, 100), "pants": tile(40, 100),
        ]))
        let boots = try XCTUnwrap(layout.boxes["boots"]), coat = try XCTUnwrap(layout.boxes["coat"])
        XCTAssertLessThan(boots.height, coat.height / 2)
        XCTAssertTrue(boots.minX > coat.maxX || boots.minY > coat.maxY)
    }

    func testFlatlayTrimsTransparentEdges() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 80), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 20, y: 10, width: 30, height: 40))
        }
        let trimmed = FlatlayExporter.trim(image)
        XCTAssertEqual(trimmed.size.width, 30, accuracy: 1)
        XCTAssertEqual(trimmed.size.height, 40, accuracy: 1)
        // 整张透明时保持原样，仍可导出。
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10), format: format).image { _ in }
        XCTAssertEqual(FlatlayExporter.trim(clear).size, CGSize(width: 10, height: 10))
    }
}
