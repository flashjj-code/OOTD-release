import SwiftUI
import Photos

// Same 1200 × 1500 inner canvas and wearing positions as web/src/lib.ts cells().
struct FlatlayCanvas: View {
    let items: [Garment]
    let images: [String: UIImage]

    static func boxes(_ items: [Garment]) -> [String: CGRect] {
        let present = Set(items.map(ClothingGroup.position))
        let tops = ["outer", "mid", "inner"].filter { present.contains($0) }
        let columns: [[CGFloat]]
        switch tops.count {
        case 1: columns = [[25, 50]]
        case 2: columns = [[0, 50], [52, 48]]
        default: columns = [[0, 37], [38.5, 31], [71, 29]]
        }
        var result = [
            "bottom": CGRect(x: 0, y: 50, width: 44, height: 50),
            "bag": CGRect(x: 46, y: 50, width: present.contains("accessory") ? 29 : 54, height: 24),
            "accessory": present.contains("bag") ? CGRect(x: 76, y: 50, width: 24, height: 24)
                                                 : CGRect(x: 46, y: 50, width: 54, height: 24),
            "shoes": CGRect(x: 46, y: 76, width: 54, height: 24),
        ]
        for (i, key) in tops.enumerated() {
            result[key] = CGRect(x: columns[i][0], y: 0, width: columns[i][1], height: 46)
        }
        return result
    }

    var body: some View {
        let boxes = Self.boxes(items)
        let grouped = Dictionary(grouping: items, by: ClothingGroup.position)
        Color.canvas.aspectRatio(1280.0 / 1580, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let scale = proxy.size.width / 1280
                    ForEach(layers, id: \.self) { key in
                        if let box = boxes[key], let clothes = grouped[key] {
                            cell(clothes, box: box, scale: scale)
                        }
                    }
                }
            }
    }

    func cell(_ clothes: [Garment], box: CGRect, scale: CGFloat) -> some View {
        let width = box.width * 12
        let height = box.height * 15
        let count = CGFloat(clothes.count)
        let columns = min(count, max(1, ceil(sqrt(count * width / height))))
        let rows = ceil(count / columns)
        let w = width / columns, h = height / rows
        return ForEach(clothes.indices, id: \.self) { index in
            if let image = images[clothes[index].selfKey] {
                let x = CGFloat(index).truncatingRemainder(dividingBy: columns)
                let y = floor(CGFloat(index) / columns)
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: w * scale * 0.96, height: h * scale * 0.96)
                    .position(x: (40 + box.minX * 12 + (x + 0.5) * w) * scale,
                              y: (40 + box.minY * 15 + (y + 0.5) * h) * scale)
            }
        }
    }
}

enum FlatlayExporter {
    static func preload(_ items: [Garment], catalog: Catalog) async -> [String: UIImage] {
        var result = [String: UIImage]()
        for item in items {
            if let image = await catalog.image(paths: item.paths, edge: 800) {
                result[item.selfKey] = image
            }
        }
        return result
    }

    @MainActor static func render(_ items: [Garment], _ images: [String: UIImage]) -> Data? {
        guard !items.isEmpty, items.allSatisfy({ images[$0.selfKey] != nil }) else { return nil }
        let canvas = FlatlayCanvas(items: items, images: images).frame(width: 1280, height: 1580)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        return renderer.uiImage?.pngData()
    }

    @MainActor static func render(_ matches: [Match], _ images: [String: UIImage]) -> Data? {
        let items = matches.compactMap { match -> Garment? in
            guard var item = match.item else { return nil }
            item.id = match.id
            if let layer = match.slot.layer { item.layers = [layer] }
            return item
        }
        return render(items, images)
    }

    enum SaveResult { case saved, denied, failed }

    static func save(_ data: Data) async -> SaveResult {
        let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard auth == .authorized || auth == .limited else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return .saved
        } catch {
            return .failed
        }
    }
}
