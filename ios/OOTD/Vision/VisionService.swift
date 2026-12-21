import Foundation

/// 一张照片的粗分类，`unknown` 与旧后端兜底值一致。
///
/// V2.3 B9 增加 `multi`：没有人物的多件衣物平铺或合照。衣橱页单张图靠它决定初始是否直接进拆多件。
enum ClassifyKind: String, Equatable, Sendable {
    case look
    case item
    case multi
    case unknown
}

struct RecognizedGarment: Equatable, Sendable {
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var layers: [String]
}

struct RecognizedSlot: Equatable, Sendable {
    var layer: String
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
}

struct RecognizedLook: Equatable, Sendable {
    var season: String?
    var slots: [RecognizedSlot]
}

struct RecognizedPiece: Equatable, Sendable {
    var layers: [String]
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var bbox: [Double]
}

/// 连接测试的三种结局，界面按它选提示文案。
enum VisionTestResult: Equatable, Sendable {
    case ok
    case failed
    case unsupported
}

enum VisionFailureStage: String, Equatable, Sendable {
    case network = "网络"
    case timeout = "超时"
    case parse = "解析"
    case validation = "校验"
    case unknown = "识别"
    var promptTag: String { self == .unknown ? "" : "［" + rawValue + "］" }
}

protocol VisionService: Sendable {
    func classify(imageData: Data) async -> ClassifyKind
    func recognizeSingle(imageData: Data) async -> RecognizedGarment?
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]?
    func recognizeLook(imageData: Data) async -> RecognizedLook?
    func testConnection() async -> VisionTestResult
    var lastFailureStage: VisionFailureStage { get }
}

extension VisionService { var lastFailureStage: VisionFailureStage { .unknown } }

struct VisionConfig: Equatable, Sendable {
    var enabled: Bool
    var provider: String
    var baseURL: String
    var model: String
    var apiKey: String?
}

/// 密钥在 Keychain 里的账号名：按厂商隔离，写入方（设置页）与读取方（工厂）必须一致；
/// 账号名带厂商 id，切换厂商后只读该厂商自己的 Key，绝不串用旧厂商的密钥。
enum VisionSecret {
    static func account(for provider: String) -> String {
        "visionApiKey." + provider
    }
}

enum VisionFactory {
    /// 本机模式优先；地址不可解析时按契约回落到云端分支，两者都不满足给 nil。
    static func make(settings: LocalSettings, keychain: KeychainStore = KeychainStore()) -> VisionService? {
        if settings.visionMode == "local",
           let client = LocalServerVisionClient(address: settings.localServerAddress) {
            return client
        }
        guard settings.visionEnabled else { return nil }
        let config = CloudVisionClient.config(settings: settings, keychain: keychain)
        guard config.apiKey?.isEmpty == false else { return nil }
        return CloudVisionClient(config: config)
    }
}

// MARK: - 模型输出清洗

/// 单件：款式必填；层只保留 7 个合法值；颜色名归一，归不了一律保留原词。
func sanitizeGarment(_ raw: [String: Any]) -> RecognizedGarment? {
    firstGarment(in: normalizedVisionObject(raw))
}

private func firstGarment(in raw: [String: Any]) -> RecognizedGarment? {
    if let rows = visionObjectArray(raw["pieces"]) {
        for row in rows {
            if let garment = firstGarment(in: row) { return garment }
        }
    }
    return garmentFields(raw)
}

// 只读已归一的字段。整图保存不依赖裁切框。
private func garmentFields(_ raw: [String: Any]) -> RecognizedGarment? {
    guard let styleType = plainText(raw["style_type"]) else { return nil }
    guard let color = cleanColor(raw["color_name"], raw["color_hex"]) else { return nil }
    let layers = cleanLayers(raw["layers"])
    guard !layers.isEmpty else { return nil }
    return RecognizedGarment(styleType: styleType,
                             fit: cleanFit(raw["fit"]),
                             colorName: color.name,
                             colorHex: color.hex,
                             layers: layers)
}

/// 整套：季节可缺省；层非法的槽位直接丢弃，全部非法则给 nil。
func sanitizeLook(_ raw: [String: Any]) -> RecognizedLook? {
    let raw = normalizedVisionObject(raw)
    guard let rows = visionObjectArray(raw["slots"] ?? raw["pieces"]) else { return nil }
    var slots = [RecognizedSlot]()
    for row in rows {
        let row = normalizedVisionObject(row)
        guard let layer = cleanLayers(row["layers"]).first else { continue }
        guard let styleType = plainText(row["style_type"]) else { continue }
        guard let color = cleanColor(row["color_name"], row["color_hex"]) else { continue }
        slots.append(RecognizedSlot(layer: layer,
                                    styleType: styleType,
                                    fit: cleanFit(row["fit"]),
                                    colorName: color.name,
                                    colorHex: color.hex))
        if slots.count >= 50 { break }
    }
    guard !slots.isEmpty else { return nil }
    let season = plainText(raw["season"]).flatMap { seasons.contains($0) ? $0 : nil }
    return RecognizedLook(season: season, slots: slots)
}

/// 多件：每件都要有合法 bbox（0..1 且不越界），最多 12 件。
func sanitizePieces(_ raw: [String: Any]) -> [RecognizedPiece]? {
    let raw = normalizedVisionObject(raw)
    guard let rows = visionObjectArray(raw["pieces"]) else { return nil }
    var pieces = [RecognizedPiece]()
    for row in rows {
        guard let item = garmentFields(row), let box = cleanBBox(row["bbox"]) else { continue }
        pieces.append(RecognizedPiece(layers: item.layers,
                                      styleType: item.styleType,
                                      fit: item.fit,
                                      colorName: item.colorName,
                                      colorHex: item.colorHex,
                                      bbox: box))
        if pieces.count >= 12 { break }
    }
    return pieces.isEmpty ? nil : pieces
}

/// glm-4v-flash 常把字段写成 camelCase、同义词或中文字段名，并偶尔把单件
/// 结果包在 `item`/`garment` 对象里。先收敛字段名，再走同一套白名单和必填校验。
private func normalizedVisionObject(_ input: [String: Any]) -> [String: Any] {
    var output = [String: Any]()
    let aliases: [String: String] = [
        "styletype": "style_type", "style": "style_type", "type": "style_type", "款式": "style_type",
        "fit": "fit", "shape": "fit", "silhouette": "fit", "版型": "fit",
        "colorname": "color_name", "colourname": "color_name", "color": "color_name", "colour": "color_name", "颜色": "color_name", "色名": "color_name",
        "colorhex": "color_hex", "colourhex": "color_hex", "hex": "color_hex", "颜色值": "color_hex",
        "layers": "layers", "layer": "layers", "category": "layers", "categories": "layers", "功能层": "layers", "层": "layers",
        "bbox": "bbox", "box": "bbox", "boundingbox": "bbox", "边界框": "bbox",
        "pieces": "pieces", "items": "pieces", "garments": "pieces", "服饰": "pieces", "单品": "pieces",
        "slots": "slots", "outfit": "slots", "garmentslots": "slots", "搭配": "slots", "槽位": "slots",
        "season": "season", "季节": "season"
    ]
    let canonicalFields = Set(["style_type", "fit", "color_name", "color_hex", "layers", "bbox", "pieces", "slots", "season"])
    let entries = input.sorted { lhs, rhs in
        canonicalFields.contains(lhs.key) && !canonicalFields.contains(rhs.key)
    }
    for (key, value) in entries {
        let compact = key.lowercased().replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        let canonical = aliases[compact] ?? aliases[key] ?? key
        // 规范字段优先。字典顺序不稳定时，别名不能覆盖已提供的规范值。
        if output[canonical] != nil && !canonicalFields.contains(key) { continue }
        if let nested = value as? [String: Any] {
            output[canonical] = normalizedVisionObject(nested)
        } else if let rows = value as? [Any] {
            output[canonical] = rows.map { row -> Any in
                if let object = row as? [String: Any] { return normalizedVisionObject(object) }
                return row
            }
        } else {
            output[canonical] = value
        }
    }
    // 单件模型常返回 {"item": {...}} 或 {"garment": {...}}。
    for wrapper in ["item", "garment", "服饰", "单品"] {
        if let nested = input[wrapper] as? [String: Any] {
            let merged = normalizedVisionObject(nested)
            for (key, value) in merged where output[key] == nil { output[key] = value }
        }
    }
    return output
}

private func visionObjectArray(_ value: Any?) -> [[String: Any]]? {
    if let rows = value as? [[String: Any]] { return rows }
    if let row = value as? [String: Any] {
        for key in ["pieces", "slots", "items", "garments", "data", "results"] {
            if let nested = visionObjectArray(row[key]) { return nested }
        }
        return [row]
    }
    if let rows = value as? [Any] {
        let objects = rows.compactMap { $0 as? [String: Any] }
        return objects.isEmpty ? nil : objects
    }
    return nil
}

private func plainText(_ value: Any?) -> String? {
    guard let string = value as? String else { return nil }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func cleanFit(_ value: Any?) -> String {
    plainText(value) ?? "常规"
}

private func cleanLayers(_ value: Any?) -> [String] {
    if let rows = value as? [Any] {
        return EngineLayers.normalize(rows.compactMap { plainText($0) })
    }
    if let single = plainText(value) {
        return EngineLayers.normalize([single])
    }
    return []
}

/// 色名先按 15 预设色归一（含同义词与色值），归不了保留原词；
/// 色值缺省时用预设标准值，两者都拿不到就判该件非法。
private func cleanColor(_ nameValue: Any?, _ hexValue: Any?) -> (name: String, hex: String)? {
    let rawName = plainText(nameValue) ?? ""
    let preset = rawName.isEmpty ? nil : ColorEngine.presetName(rawName)
    var name = preset ?? rawName
    var hex = cleanHex(hexValue)
    if hex == nil, let preset { hex = ColorEngine.palette[preset] }
    if name.isEmpty, let hex { name = ColorEngine.nearest(hex: hex).name }
    guard let hex, !name.isEmpty else { return nil }
    return (name, hex)
}

private func cleanHex(_ value: Any?) -> String? {
    guard var text = plainText(value) else { return nil }
    if !text.hasPrefix("#") { text = "#" + text }
    let body = String(text.dropFirst())
    if body.count == 3 {
        var expanded = "#"
        for character in body {
            expanded.append(character)
            expanded.append(character)
        }
        text = expanded
    }
    guard text.range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) != nil else { return nil }
    return text.lowercased()
}

/// bbox 必须是 4 个有限数：左上角落在 [0,1)，宽高在 (0,1]，且右下角不越界。
private func cleanBBox(_ value: Any?) -> [Double]? {
    let rows: [Any]
    if let array = value as? [Any] { rows = array }
    else if let text = value as? String {
        rows = text.split { $0 == "," || $0 == " " || $0 == "[" || $0 == "]" }.map(String.init)
    } else { return nil }
    guard rows.count == 4 else { return nil }
    var numbers = [Double]()
    for row in rows {
        let number: Double?
        if let value = row as? Double { number = value }
        else if let value = row as? NSNumber { number = value.doubleValue }
        else if let value = row as? String { number = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        else { number = nil }
        guard let number, number.isFinite else { return nil }
        numbers.append(number)
    }
    let x = numbers[0], y = numbers[1], width = numbers[2], height = numbers[3]
    guard x >= -0.02, x < 1.02, y >= -0.02, y < 1.02,
          width > 0, width <= 1.02, height > 0, height <= 1.02,
          x + width <= 1.02, y + height <= 1.02 else { return nil }
    let safeX = max(0, x), safeY = max(0, y)
    let safeWidth = width + min(0, x)
    let safeHeight = height + min(0, y)
    guard safeWidth > 0, safeHeight > 0 else { return nil }
    let normalizedWidth = min(safeWidth, 1 - safeX)
    let normalizedHeight = min(safeHeight, 1 - safeY)
    guard normalizedWidth > 0, normalizedHeight > 0 else { return nil }
    return [safeX, safeY, normalizedWidth, normalizedHeight]
}
