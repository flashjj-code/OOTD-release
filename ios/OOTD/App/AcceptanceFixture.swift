import SwiftUI

#if DEBUG && targetEnvironment(simulator)
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum AcceptanceFixture {
    static var scenario: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--ootd-ui-acceptance"),
              arguments.indices.contains(flag + 1) else { return nil }
        return arguments[flag + 1]
    }

    static func catalog(_ scenario: String) -> Catalog {
        let media = MediaStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("OOTDAcceptance-" + UUID().uuidString, isDirectory: true))
        do {
            try media.prepare()
            let store = try LocalStore.inMemory(media: media)
            store.saveSeason("spring_autumn")
            let book = Catalog(store: store, media: media)
            book.ingest.serviceOverride = FixtureVision(scenario: scenario)
            return book
        } catch {
            preconditionFailure("UI acceptance fixture setup failed: \(error)")
        }
    }

    static func photos(_ count: Int) -> [Data] {
        (0..<count).map { index in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = CGSize(width: 1800, height: 1200 + 120 * Double(index))
            let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                // After EXIF rotation the two bands become top and bottom subjects.
                for (offset, color) in [(180.0, UIColor.systemBlue), (990.0, UIColor.systemOrange)] {
                    color.setFill()
                    ctx.fill(CGRect(x: offset, y: 120, width: 630, height: size.height - 240))
                    UIColor.black.setFill()
                    for stripe in 0..<10 {
                        ctx.fill(CGRect(x: offset + 15 + Double(stripe) * 60, y: 120,
                                        width: 20, height: size.height - 240))
                    }
                }
            }
            let buffer = NSMutableData()
            guard let cgImage = image.cgImage,
                  let destination = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
            else { preconditionFailure("Unable to encode UI acceptance photo") }
            CGImageDestinationAddImage(destination, cgImage, [kCGImagePropertyOrientation: 6] as CFDictionary)
            precondition(CGImageDestinationFinalize(destination))
            return buffer as Data
        }
    }
}

private actor FixtureVision: VisionService {
    let scenario: String
    private var classifications = 0
    private var splits = 0

    init(scenario: String) { self.scenario = scenario }

    func classify(imageData: Data) async -> ClassifyKind {
        guard !imageData.isEmpty else { return .unknown }
        classifications += 1
        switch scenario {
        case "look": return .look
        case "retry": return classifications == 1 ? .unknown : .look
        case "slow":
            try? await Task.sleep(for: .seconds(4))
            return .unknown
        case "failure", "manual": return .unknown
        default: return .item
        }
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        guard !imageData.isEmpty else { return nil }
        return RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色",
                                 colorHex: "#fbfaf7", layers: ["inner"])
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        splits += 1
        guard !imageData.isEmpty, scenario != "split-retry" || splits > 1 else { return nil }
        return [
            RecognizedPiece(layers: ["outer"], styleType: "夹克", fit: "宽松", colorName: "藏青色",
                            colorHex: "#2a3854", bbox: [0.12, 0.1, 0.70, 0.35]),
            RecognizedPiece(layers: ["bottom"], styleType: "牛仔裤", fit: "直筒", colorName: "牛仔蓝",
                            colorHex: "#5f82aa", bbox: [0.12, 0.55, 0.70, 0.35]),
        ]
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        guard !imageData.isEmpty else { return nil }
        return RecognizedLook(season: "spring_autumn", slots: [
            RecognizedSlot(layer: "outer", styleType: "夹克", fit: "宽松",
                           colorName: "藏青色", colorHex: "#2a3854"),
            RecognizedSlot(layer: "inner", styleType: "衬衫", fit: "常规",
                           colorName: "白色", colorHex: "#fbfaf7"),
        ])
    }

    func testConnection() async -> VisionTestResult { .unsupported }
}
#endif

extension View {
    @ViewBuilder @MainActor
    func acceptancePixels(_ image: UIImage?, zoomScale: CGFloat? = nil) -> some View {
        #if DEBUG && targetEnvironment(simulator)
        if AcceptanceFixture.scenario != nil {
            if let pixels = image?.cgImage {
                let dimensions = "\(pixels.width)x\(pixels.height)"
                let zoom = zoomScale.map { "@\(String(format: "%.2f", Double($0)))" } ?? ""
                accessibilityValue(dimensions + zoom)
            } else {
                accessibilityValue("loading")
            }
        } else { self }
        #else
        self
        #endif
    }

    @ViewBuilder @MainActor
    func acceptanceTemporaryFiles(_ media: MediaStore) -> some View {
        #if DEBUG && targetEnvironment(simulator)
        if AcceptanceFixture.scenario != nil {
            let files = try? FileManager.default.contentsOfDirectory(atPath: media.tmpRoot.path)
            accessibilityIdentifier("acceptance-temp-files")
                .accessibilityValue(files.map { "tmp:\($0.count)" } ?? "tmp:error")
        } else { self }
        #else
        self
        #endif
    }
}
