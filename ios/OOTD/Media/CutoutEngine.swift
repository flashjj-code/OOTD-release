import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#if !targetEnvironment(simulator)
import Vision
import CoreImage
import CoreVideo
#endif

/// 抠图结果。`done` 给透明底 PNG 与前景主色（15 预设色之一）；`fallback` 表示这次没能抠图。
enum CutoutOutcome: Sendable {
    case done(pngData: Data, dominantPresetColor: String?)
    case fallback
}

/// 抠图引擎的最小接口，实现要能被并发调用。
protocol CutoutEngine: Sendable {
    func cutout(imageURL: URL) async -> CutoutOutcome
}

/// 异步信号量：同时最多 `limit` 个持证者，用于给推理限流。
actor CutoutGate {
    private let limit: Int
    private var busy = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// 取一个名额；名额满时挂起，直到有人释放。
    func acquire() async {
        if busy < limit {
            busy += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    /// 归还名额；有等待者时直接把名额转交，不回收再发放。
    func release() {
        if waiters.isEmpty {
            busy = max(0, busy - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// 把任意引擎包成并发受限的引擎，行为与真机引擎内部的限流一致。
struct LimitedCutoutEngine: CutoutEngine {
    private let base: CutoutEngine
    private let gate: CutoutGate

    init(_ base: CutoutEngine, maxConcurrent: Int = 2) {
        self.base = base
        self.gate = CutoutGate(limit: maxConcurrent)
    }

    func cutout(imageURL: URL) async -> CutoutOutcome {
        await gate.acquire()
        let outcome = await base.cutout(imageURL: imageURL)
        await gate.release()
        return outcome
    }
}

/// 兜底引擎：任何环境下都直接给 `fallback`，界面照常显示普通照片。
struct FallbackCutoutEngine: CutoutEngine {
    func cutout(imageURL: URL) async -> CutoutOutcome {
        .fallback
    }
}

/// 按编译环境挑默认引擎：真机走 Vision，模拟器恒兜底（CI 截图测试不会碰推理）。
enum CutoutEngineFactory {
    static func make() -> CutoutEngine {
        #if targetEnvironment(simulator)
        return FallbackCutoutEngine()
        #else
        return VisionCutoutEngine()
        #endif
    }
}

/// 真机引擎：`VNGenerateForegroundInstanceMaskRequest` 取前景实例掩膜，
/// 用 `CIBlendWithMask` 合成透明底 RGBA，再编成 PNG；主色取前景像素峰值色。
///
/// 模拟器没有可用的推理上下文（会报 "Could not create inference context"），
/// 编译期就分流成恒 `.fallback`，不会把异常抛给界面。
struct VisionCutoutEngine: CutoutEngine {
    private let gate: CutoutGate

    init(maxConcurrent: Int = 2) {
        self.gate = CutoutGate(limit: maxConcurrent)
    }

    func cutout(imageURL: URL) async -> CutoutOutcome {
        #if targetEnvironment(simulator)
        _ = imageURL
        return .fallback
        #else
        await gate.acquire()
        let outcome = await VisionCutoutWork.analyze(imageURL: imageURL)
        await gate.release()
        return outcome
        #endif
    }
}

#if !targetEnvironment(simulator)

/// 真机路径的实际干活部分：都在后台队列里同步跑，不占用主线程。
private enum VisionCutoutWork {
    /// 共享的 CIContext，避免每次渲染都新建。
    private static let context = CIContext()

    static func analyze(imageURL: URL) async -> CutoutOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<CutoutOutcome, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = run(imageURL: imageURL)
                continuation.resume(returning: outcome)
            }
        }
    }

    private static func run(imageURL: URL) -> CutoutOutcome {
        autoreleasepool { () -> CutoutOutcome in
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(url: imageURL, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return .fallback
            }
            guard let observation = request.results?.first else { return .fallback }
            guard !observation.allInstances.isEmpty else { return .fallback }

            let maskBuffer: CVPixelBuffer
            do {
                maskBuffer = try observation.generateScaledMaskForImage(
                    forInstances: observation.allInstances,
                    from: handler
                )
            } catch {
                return .fallback
            }

            // 方向归正后的原始图，与掩膜处在同一坐标系。
            guard let source = CIImage(contentsOf: imageURL, options: [.applyOrientationProperty: true]) else {
                return .fallback
            }
            let extent = source.extent
            guard extent.width >= 1, extent.height >= 1 else { return .fallback }

            let mask = alignedMask(CIImage(cvPixelBuffer: maskBuffer), to: extent)
            guard let filter = CIFilter(name: "CIBlendWithMask") else { return .fallback }
            let background = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent)
            filter.setValue(source, forKey: kCIInputImageKey)
            filter.setValue(background, forKey: kCIInputBackgroundImageKey)
            filter.setValue(mask, forKey: kCIInputMaskImageKey)

            guard let output = filter.outputImage,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let piece = context.createCGImage(output, from: extent, format: .RGBA8, colorSpace: space) else {
                return .fallback
            }
            guard let png = pngData(piece) else { return .fallback }
            return .done(pngData: png, dominantPresetColor: dominantPresetColor(of: piece))
        }
    }

    /// 掩膜按目标矩形拉伸，保证与图像 extent 对齐（CIBlendWithMask 不会自对齐）。
    private static func alignedMask(_ mask: CIImage, to rect: CGRect) -> CIImage {
        let source = mask.extent
        let width = max(1, source.width)
        let height = max(1, source.height)
        let scaleX = rect.width / width
        let scaleY = rect.height / height
        let transform = CGAffineTransform(scaleX: scaleX, y: scaleY)
            .concatenating(CGAffineTransform(translationX: rect.minX - source.minX * scaleX,
                                             y: rect.minY - source.minY * scaleY))
        return mask.transformed(by: transform)
    }

    /// 前景主色：忽略全透明像素，RGB 各取高 4 位量化，按 alpha 加权找峰值桶，
    /// 桶内取加权平均色，再交给 `ColorEngine.nearest` 落成预设色名。
    private static func dominantPresetColor(of image: CGImage) -> String? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var drawn = false
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress,
                  let bitmap = CGContext(data: base,
                                         width: width,
                                         height: height,
                                         bitsPerComponent: 8,
                                         bytesPerRow: bytesPerRow,
                                         space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return
            }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            drawn = true
        }
        guard drawn else { return nil }

        // 每张图最多采样约 12 万个像素，大图按步长跳采。
        let gap = max(1, Int((Double(width * height) / 120000).squareRoot().rounded(.up)))
        var buckets: [Int: (weight: Int, red: Int, green: Int, blue: Int)] = [:]
        for y in stride(from: 0, to: height, by: gap) {
            let row = y * bytesPerRow
            for x in stride(from: 0, to: width, by: gap) {
                let index = row + x * 4
                let alpha = Int(pixels[index + 3])
                guard alpha >= 128 else { continue }
                // 上下文是预乘 alpha，这里按 alpha 还原回直通色。
                let red = min(255, Int(pixels[index]) * 255 / alpha)
                let green = min(255, Int(pixels[index + 1]) * 255 / alpha)
                let blue = min(255, Int(pixels[index + 2]) * 255 / alpha)
                let key = ((red >> 4) << 8) | ((green >> 4) << 4) | (blue >> 4)
                var bucket = buckets[key] ?? (0, 0, 0, 0)
                bucket.weight += alpha
                bucket.red += red * alpha
                bucket.green += green * alpha
                bucket.blue += blue * alpha
                buckets[key] = bucket
            }
        }
        guard let peak = buckets.values.max(by: { $0.weight < $1.weight }), peak.weight > 0 else {
            return nil
        }
        let hex = String(format: "#%02x%02x%02x",
                         UInt32(peak.red / peak.weight),
                         UInt32(peak.green / peak.weight),
                         UInt32(peak.blue / peak.weight))
        return ColorEngine.nearest(hex: hex).name
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), buffer.length > 0 else { return nil }
        return buffer as Data
    }
}

#endif
