import Foundation

/// Upright image coordinates, normalized from the top left.
enum ForegroundGeometry {
    static func boxes(labels: UnsafeBufferPointer<UInt8>, width: Int, height: Int,
                      bytesPerRow: Int) -> [CGRect] {
        guard width > 0, height > 0, bytesPerRow >= width,
              height <= labels.count / bytesPerRow else { return [] }
        var left = [Int](repeating: width, count: 256)
        var top = [Int](repeating: height, count: 256)
        var right = [Int](repeating: 0, count: 256)
        var bottom = [Int](repeating: 0, count: 256)
        for y in 0..<height {
            let offset = y * bytesPerRow
            for x in 0..<width {
                let index = Int(labels[offset + x])
                guard index != 0 else { continue }
                left[index] = min(left[index], x)
                right[index] = max(right[index], x + 1)
                top[index] = min(top[index], y)
                bottom[index] = y + 1
            }
        }
        return (1...255).compactMap { index in
            guard right[index] > left[index] else { return nil }
            return CGRect(x: CGFloat(left[index]) / CGFloat(width),
                          y: CGFloat(top[index]) / CGFloat(height),
                          width: CGFloat(right[index] - left[index]) / CGFloat(width),
                          height: CGFloat(bottom[index] - top[index]) / CGFloat(height))
        }
    }

    /// Pair only adjacent, similarly sized instances independently classified as footwear.
    static func pairingShoes(_ boxes: [CGRect], footwear: Set<Int>) -> [CGRect] {
        var remaining = footwear
        var result = [CGRect]()
        for (index, box) in boxes.enumerated() {
            guard footwear.contains(index) else {
                result.append(box)
                continue
            }
            guard remaining.remove(index) != nil else { continue }
            var nearest: Int?
            var distance: CGFloat = 1.6
            for other in boxes.indices where remaining.contains(other) {
                let candidate = boxes[other]
                let width = max(box.width, candidate.width)
                let height = max(box.height, candidate.height)
                guard min(box.width, candidate.width) >= width * 0.55,
                      min(box.height, candidate.height) >= height * 0.55 else { continue }
                let separation = hypot((box.midX - candidate.midX) / width,
                                       (box.midY - candidate.midY) / height)
                if separation < distance {
                    nearest = other
                    distance = separation
                }
            }
            if let nearest {
                remaining.remove(nearest)
                result.append(box.union(boxes[nearest]))
            } else {
                result.append(box)
            }
        }
        return result
    }
}

#if canImport(Vision)
import Vision
import CoreVideo
import CoreGraphics
import ImageIO

@available(iOS 17.0, macOS 14.0, *)
enum ForegroundBoxes {
    enum DetectionError: Error { case image, maskFormat, maskAccess }

    static func uprightImage(_ data: Data) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw DetectionError.image }
        return image
    }

    static func detect(_ data: Data) throws -> [CGRect] {
        try detect(uprightImage(data))
    }

    static func detect(_ image: CGImage) throws -> [CGRect] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let mask = request.results?.first?.instanceMask else { return [] }
        let boxes = try readBoxes(mask)
        guard boxes.count > 1 else { return boxes }
        let footwear = Set(boxes.indices.filter { index in
            let pixels = boxes[index].applying(CGAffineTransform(scaleX: CGFloat(image.width),
                                                                 y: CGFloat(image.height)))
            guard let crop = image.cropping(to: pixels.integral) else { return false }
            return isFootwear(crop)
        })
        return ForegroundGeometry.pairingShoes(boxes, footwear: footwear)
    }

    private static func readBoxes(_ mask: CVPixelBuffer) throws -> [CGRect] {
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8 else {
            throw DetectionError.maskFormat
        }
        guard CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else {
            throw DetectionError.maskAccess
        }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { throw DetectionError.maskAccess }
        let labels = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self),
                                         count: CVPixelBufferGetDataSize(mask))
        return ForegroundGeometry.boxes(labels: labels, width: CVPixelBufferGetWidth(mask),
                                        height: CVPixelBufferGetHeight(mask),
                                        bytesPerRow: CVPixelBufferGetBytesPerRow(mask))
    }

    private static func isFootwear(_ image: CGImage) -> Bool {
        let request = VNClassifyImageRequest()
        let names: Set<String> = ["footwear", "shoe", "shoes", "sneaker", "sneakers", "boot",
                                  "boots", "sandal", "sandals", "running_shoe", "sports_shoe"]
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return request.results?.prefix(8).contains {
                $0.confidence >= 0.25 && names.contains($0.identifier.lowercased())
            } ?? false
        } catch {
            // Keep both instances if the optional classifier is unavailable.
            return false
        }
    }
}
#endif
