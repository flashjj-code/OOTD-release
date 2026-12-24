import SwiftUI
import Photos

/// 按算好的位置摆放。预览和导出都用它，只差缩放。
struct FlatlayCanvas: View {
    let layout: FlatlayLayout
    let images: [String: UIImage]

    var body: some View {
        Color.canvas.aspectRatio(CGFloat(FlatlayLayout.width / layout.height), contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let scale = proxy.size.width / CGFloat(FlatlayLayout.width)
                    ForEach(layout.boxes.keys.sorted(), id: \.self) { key in
                        if let box = layout.boxes[key], let image = images[key] {
                            Image(uiImage: image).resizable()
                                .frame(width: box.width * scale, height: box.height * scale)
                                .position(x: box.midX * scale, y: box.midY * scale)
                        }
                    }
                }
            }
    }
}

enum FlatlayExporter {
    /// 裁好的图跟着原图走，原图释放后一起释放。
    @MainActor private static let trims = NSMapTable<UIImage, UIImage>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    @MainActor static func preload(_ items: [Garment], catalog: Catalog) async -> [String: UIImage] {
        var result = [String: UIImage]()
        for item in items {
            guard let image = await catalog.image(paths: item.paths, edge: 800) else { continue }
            if let known = trims.object(forKey: image) {
                result[item.selfKey] = known
                continue
            }
            let trimmed = await Task.detached(priority: .userInitiated) { trim(image) }.value
            trims.setObject(trimmed, forKey: image)
            result[item.selfKey] = trimmed
        }
        return result
    }

    /// 裁掉四周透明边。没有透明通道或整张透明时保持原样。
    static func trim(_ image: UIImage) -> UIImage {
        guard let source = image.cgImage else { return image }
        let whole = UIImage(cgImage: source, scale: image.scale, orientation: image.imageOrientation)
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(source.alphaInfo) else { return whole }
        // 缩到长边 400 再找边界，误差不到原图的 0.3%。
        let scale = min(1, 400 / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale)), height = max(1, Int(CGFloat(source.height) * scale))
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return whole }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > 12 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        guard right >= left else { return whole }
        let x = CGFloat(source.width) / CGFloat(width), y = CGFloat(source.height) / CGFloat(height)
        let box = CGRect(x: CGFloat(left) * x, y: CGFloat(top) * y,
                         width: CGFloat(right - left + 1) * x, height: CGFloat(bottom - top + 1) * y).integral
        guard let cut = source.cropping(to: box) else { return whole }
        return UIImage(cgImage: cut, scale: image.scale, orientation: image.imageOrientation)
    }

    /// 读不出图的不排，预览照常显示其余衣物。能否导出由 `render` 和调用方判断。
    static func layout(_ items: [Garment], _ images: [String: UIImage]) -> FlatlayLayout? {
        let pieces = items.compactMap { item -> FlatlayLayout.Piece? in
            guard let image = images[item.selfKey] else { return nil }
            let raw = item.style_type ?? "", name = localizedStyle(raw)
            return .init(id: item.selfKey,
                         kind: FlatlayKind.of(style: name.isEmpty ? raw : name, layer: ClothingGroup.position(item)),
                         width: Double(image.size.width), height: Double(image.size.height))
        }
        return FlatlayLayout(pieces)
    }

    @MainActor static func render(_ layout: FlatlayLayout, _ images: [String: UIImage]) -> Data? {
        let renderer = ImageRenderer(content: FlatlayCanvas(layout: layout, images: images)
            .frame(width: CGFloat(FlatlayLayout.width), height: CGFloat(layout.height)))
        renderer.scale = 1
        return renderer.uiImage?.pngData()
    }

    @MainActor static func render(_ items: [Garment], _ images: [String: UIImage]) -> Data? {
        guard items.allSatisfy({ images[$0.selfKey] != nil }) else { return nil }
        return layout(items, images).flatMap { render($0, images) }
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
