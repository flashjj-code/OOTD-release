import Foundation
import ImageIO

/// 三家服务商的兼容入口；火山豆包要用户自己填模型名，故预设模型留空。
struct VisionProviderPreset: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var baseURL: String
    var model: String

    static let zhipu = VisionProviderPreset(id: "zhipu",
                                            title: "智谱",
                                            baseURL: "https://open.bigmodel.cn/api/paas/v4",
                                            model: "glm-4v-flash")
    static let bailian = VisionProviderPreset(id: "dashscope",
                                              title: "阿里百炼",
                                              baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                                              model: "qwen-vl-plus")
    static let doubao = VisionProviderPreset(id: "ark",
                                             title: "火山豆包",
                                             baseURL: "https://ark.cn-beijing.volces.com/api/v3",
                                             model: "")

    static let all: [VisionProviderPreset] = [zhipu, bailian, doubao]

    static func preset(for id: String) -> VisionProviderPreset? {
        all.first { $0.id == id }
    }
}

/// 发给模型的固定提示词：只要 JSON，层与色名限定在本地枚举里。
///
/// 非 private：B9 的提示词口径由 `DestinationTests` 直接断言（改文案必须同步规格）。
enum VisionPrompt {
    private static let layerList = EngineLayers.all.joined(separator: ",")
    private static let colorList = ColorEngine.orderedPalette.map { $0.name }.joined(separator: ",")

    /// B9：多件平铺/合照单独一类，衣橱页据此直接进拆多件；拿不准仍归 `unknown`。
    static let classify = "仅返回 JSON {\"kind\":\"look\"|\"item\"|\"multi\"|\"unknown\"}。" +
        "有人物穿着的全身或半身成套穿搭为 look；没有人物的单件衣物平铺、挂拍或实拍为 item；" +
        "没有人物的多件衣物平铺或合照为 multi；混合图或拿不准为 unknown。"

    static let single = "只输出服饰 JSON {\"layers\":[],\"style_type\":\"\",\"fit\":\"\"," +
        "\"color_name\":\"\",\"color_hex\":\"#rrggbb\"}。功能层只能用 " + layerList +
        "。颜色只能用 " + colorList +
        "（不确定就选最接近的一个，不要自造颜色名）。款式和版型用中文，color_hex 给 6 位色值。"

    static let look = "只输出服饰 JSON {\"season\":\"summer|winter|spring_autumn\"," +
        "\"slots\":[{\"layer\":\"\",\"style_type\":\"\",\"fit\":\"\",\"color_name\":\"\"}]}。功能层只能用 " +
        layerList + "。颜色只能用 " + colorList +
        "（不确定就选最接近的一个，不要自造颜色名）。款式和版型用中文。"

    static let multi = "只输出服饰 JSON {\"pieces\":[{\"layers\":[],\"style_type\":\"\",\"fit\":\"\"," +
        "\"color_name\":\"\",\"color_hex\":\"#rrggbb\",\"bbox\":[x,y,w,h]}]}。逐件识别，最多12件。" +
        "bbox 为整图归一化左上角横纵坐标和宽高，范围 0 到 1，不得越界。功能层只能用 " +
        layerList + "。颜色只能用 " + colorList + "。款式和版型用中文。"
}

/// 送模型前的降采样：方向归正、长边不超过 1024，编码为 JPEG。
enum VisionImage {
    static func jpegData(_ data: Data, maxEdge: Int = 1024, quality: Double = 0.8) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let settings: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, settings as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return buffer as Data
    }
}

/// 拒绝 3xx：服务端契约要求任何重定向都视为失败。
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 兼容式聊天接口的云端识图；任何失败都静默回落到 nil/unknown，不抛异常。
struct CloudVisionClient: VisionService, Sendable {
    let config: VisionConfig
    let session: URLSession

    init(config: VisionConfig, session: URLSession? = nil) {
        self.config = config
        self.session = session ?? CloudVisionClient.defaultSession
    }

    /// 设置页保存后由工厂按同一份设置构造配置，两者不重复推导。
    static func config(settings: LocalSettings, keychain: KeychainStore) -> VisionConfig {
        // BaseURL 只由预设推出：设置里不再存地址，导入备份也不会出现厂商与入口错配。
        let preset = VisionProviderPreset.preset(for: settings.visionProvider) ?? .zhipu
        let model = settings.visionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = keychain.load(account: VisionSecret.account(for: preset.id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return VisionConfig(enabled: settings.visionEnabled,
                            provider: preset.id,
                            baseURL: preset.baseURL,
                            model: model.isEmpty ? preset.model : model,
                            apiKey: (key?.isEmpty ?? true) ? nil : key)
    }

    func classify(imageData: Data) async -> ClassifyKind {
        guard let object = await completion(imageData: imageData,
                                            prompt: VisionPrompt.classify,
                                            timeout: 10) else { return .unknown }
        guard let kind = object["kind"] as? String else { return .unknown }
        return ClassifyKind(rawValue: kind) ?? .unknown
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        guard let object = await completion(imageData: imageData,
                                            prompt: VisionPrompt.single,
                                            timeout: 25) else { return nil }
        return sanitizeGarment(object)
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        guard let object = await completion(imageData: imageData,
                                            prompt: VisionPrompt.multi,
                                            timeout: 25) else { return nil }
        return sanitizePieces(object)
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        guard let object = await completion(imageData: imageData,
                                            prompt: VisionPrompt.look,
                                            timeout: 25) else { return nil }
        return sanitizeLook(object)
    }

    func testConnection() async -> VisionTestResult {
        guard config.enabled, apiKey != nil, let root = rootURL() else { return .failed }
        let url = root.appendingPathComponent("models")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        if let key = apiKey { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        guard let (_, response) = try? await session.data(for: request),
              response.url == url,
              let http = response as? HTTPURLResponse else { return .failed }
        switch http.statusCode {
        case 200: return .ok
        case 404, 405: return .unsupported
        default: return .failed
        }
    }

    // MARK: - 内部

    private var apiKey: String? {
        guard let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }

    /// 只接受 https、无账号密码、无查询与片段的绝对地址。
    private func rootURL() -> URL? {
        var text = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty,
              let url = URL(string: text),
              let host = url.host,
              !host.isEmpty,
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              url.query == nil,
              url.fragment == nil else { return nil }
        return url
    }

    private func completion(imageData: Data, prompt: String, timeout: TimeInterval) async -> [String: Any]? {
        guard config.enabled, let key = apiKey, !config.model.isEmpty,
              let url = rootURL()?.appendingPathComponent("chat/completions"),
              let jpeg = VisionImage.jpegData(imageData) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let image: [String: Any] = [
            "type": "image_url",
            "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()],
        ]
        let text: [String: Any] = ["type": "text", "text": prompt]
        let message: [String: Any] = ["role": "user", "content": [text, image]]
        let body: [String: Any] = ["model": config.model, "messages": [message]]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = payload
        guard let (data, response) = try? await session.data(for: request),
              response.url == url,
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return CloudVisionClient.object(from: data, apiKey: key)
    }

    /// 取 `choices[0].message.content` 里的 JSON；密钥一旦出现在回包里就整单丢弃。
    private static func object(from data: Data, apiKey: String) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let raw = message["content"] as? String,
              !raw.contains(apiKey) else { return nil }
        guard let object = jsonObject(raw),
              let encoded = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: encoded, encoding: .utf8),
              !text.contains(apiKey) else { return nil }
        return object
    }

    /// 兼容代码块围栏与前后多余文字：先剥围栏，再退化为取第一对花括号之间的内容。
    private static func jsonObject(_ text: String) -> [String: Any]? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            if let newline = trimmed.firstIndex(of: "\n") {
                trimmed = String(trimmed[trimmed.index(after: newline)...])
            } else {
                trimmed = ""
            }
        }
        if trimmed.hasSuffix("```") {
            trimmed = String(trimmed.dropLast(3))
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = decodeObject(trimmed) { return object }
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else { return nil }
        return decodeObject(String(trimmed[start...end]))
    }

    private static func decodeObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 40
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration,
                          delegate: NoRedirectDelegate(),
                          delegateQueue: nil)
    }()
}
