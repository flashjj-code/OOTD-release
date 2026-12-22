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
    /// 仅默认智谱提供漏件计数，其他入口用 0 表示不提示。
    var sourceCount = 0
}

struct RecognizedPiece: Equatable, Sendable {
    var layers: [String]
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    /// 空数组表示未定位，不能用于裁切或直接保存。
    var bbox: [Double]
    /// 单次回包展开后的行数，先于字段过滤与 12 件上限。
    var sourceCount: Int = 1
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
    /// 本机地址错误时保留手填，不转云端。
    static func make(settings: LocalSettings, keychain: KeychainStore = KeychainStore()) -> VisionService? {
        if settings.visionMode == "local" {
            return LocalServerVisionClient(address: settings.localServerAddress)
        }
        guard settings.visionMode == "cloud", settings.visionEnabled else { return nil }
        let config = CloudVisionClient.config(settings: settings, keychain: keychain)
        guard config.apiKey?.isEmpty == false else { return nil }
        return CloudVisionClient(config: config)
    }
}

// MARK: - 模型输出清洗

/// 空款式但有层或颜色时仅保留待填稿，优先选用后续完整记录。
func sanitizeGarment(_ raw: [String: Any]) -> RecognizedGarment? {
    sanitizeGarment(raw, keepPartial: true)
}

func sanitizeGarment(_ raw: [String: Any], keepPartial: Bool) -> RecognizedGarment? {
    if !keepPartial { return legacyFirst(normalizedVisionObject(raw)) }
    // 优先原始层合法的完整结果，再选明确推断，最后保留可手填的首件。
    var inferred: RecognizedGarment?
    var draft: RecognizedGarment?
    var unnamed: RecognizedGarment?
    func visit(_ row: [String: Any]) -> RecognizedGarment? {
        for child in visionObjectArray(row["pieces"]) ?? [] {
            if let valid = visit(child) { return valid }
        }
        guard let item = garmentFields(row) else {
            if unnamed == nil, let partial = unnamedDraft(row) {
                unnamed = partial
            }
            return nil
        }
        if !cleanLayers(row["layers"]).isEmpty { return item }
        if !item.layers.isEmpty && inferred == nil { inferred = item }
        if draft == nil { draft = item }
        return nil
    }
    return visit(normalizedVisionObject(raw)) ?? inferred ?? draft ?? unnamed
}

// 只映射明确品类，未收录的自由文本保留原值。
private let styleTranslations = [
    "tshirt": "T恤", "tee": "T恤", "shirt": "衬衫", "buttonupshirt": "衬衫",
    "longsleeveshirt": "长袖衬衫", "shortsleeveshirt": "短袖衬衫", "poloshirt": "POLO衫",
    "sweater": "毛衣", "roundnecksweater": "圆领毛衣", "pullover": "套头毛衣",
    "knitwear": "针织衫", "cardigan": "针织开衫", "sweatshirt": "卫衣", "hoodie": "连帽卫衣",
    "jacket": "夹克", "denimjacket": "牛仔外套", "coat": "大衣", "dickenscoat": "大衣",
    "trenchcoat": "风衣", "trench": "风衣", "parka": "派克大衣", "downjacket": "羽绒服",
    "jeans": "牛仔裤", "straightjeans": "牛仔裤", "straightlegjeans": "牛仔裤",
    "pants": "长裤", "trouser": "长裤", "trousers": "长裤",
    "shorts": "短裤", "denimshorts": "牛仔短裤", "skirt": "半身裙", "pleatedskirt": "百褶裙",
    "mididenimskirt": "牛仔半身裙", "denimskirt": "牛仔裙", "dress": "连衣裙",
    "sneakers": "运动鞋", "sneaker": "运动鞋", "loafers": "乐福鞋", "boots": "靴子",
    "ankleboots": "短靴", "shoes": "鞋子", "sandals": "凉鞋", "handbag": "手提包",
    "mocassin": "莫卡辛鞋", "moccasin": "莫卡辛鞋", "moccasins": "莫卡辛鞋",
    "totebag": "托特包", "bag": "包", "backpack": "双肩包", "hat": "帽子",
    "strawhat": "草帽", "beanie": "针织帽", "knitcap": "针织帽", "cableknitbeanie": "针织帽",
    "cap": "帽子", "baseballcap": "棒球帽", "scarf": "围巾", "belt": "腰带", "sunglasses": "墨镜"
]

private func cleanStyle(_ value: Any?) -> String? {
    guard let text = plainText(value) else { return nil }
    let key = text.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    return styleTranslations[key] ?? text
}

// 只有明确的空款式字段才表示待填件。说明、缺失字段和无内容的占位行不算衣物。
private func unnamedDraft(_ row: [String: Any]) -> RecognizedGarment? {
    guard let value = row["style_type"],
          value is NSNull || (value is String && plainText(value) == nil),
          row["note"] == nil, row["说明"] == nil else { return nil }
    let layers = garmentLayers(row["layers"], style: "")
    let color = cleanColor(row["color_name"], row["color_hex"])
    guard !layers.isEmpty || color != nil else { return nil }
    return RecognizedGarment(styleType: "", fit: plainText(row["fit"]) ?? "",
                             colorName: color?.name ?? "", colorHex: color?.hex ?? "", layers: layers)
}

// 只读已归一的字段。整图保存不依赖裁切框。
private func garmentFields(_ raw: [String: Any]) -> RecognizedGarment? {
    guard let styleType = cleanStyle(raw["style_type"]), !["未知", "无", "null", "unknown", "具体中文款式", "note", "说明", "comment"].contains(styleType.lowercased()) else { return nil }
    guard let color = cleanColor(raw["color_name"], raw["color_hex"]) else { return nil }
    let layers = garmentLayers(raw["layers"], style: styleType)
    return RecognizedGarment(styleType: styleType,
                             fit: cleanFit(raw["fit"]),
                             colorName: color.name,
                             colorHex: color.hex,
                             layers: layers)
}

// 其他厂商、自选模型和本机沿用旧字段契约，不翻译、不修复非法层、不增加待填件。
private func legacyFirst(_ row: [String: Any]) -> RecognizedGarment? {
    for child in visionObjectArray(row["pieces"]) ?? [] {
        if let item = legacyFirst(child) { return item }
    }
    return legacyGarment(row)
}

private func legacyGarment(_ row: [String: Any]) -> RecognizedGarment? {
    guard let style = plainText(row["style_type"]),
          let color = cleanColor(row["color_name"], row["color_hex"]) else { return nil }
    let layers = garmentLayers(row["layers"], style: style, legacy: true)
    guard !layers.isEmpty else { return nil }
    return RecognizedGarment(styleType: style, fit: cleanFit(row["fit"]),
                             colorName: color.name, colorHex: color.hex, layers: layers)
}

// 说明、无内容占位符不建草稿。款式、层、颜色任一有实质信息即可手动补全。
private func editableGarment(_ row: [String: Any], look: Bool = false) -> RecognizedGarment? {
    let value = cleanStyle(row["style_type"]) ?? ""
    let comment = ["note", "说明", "comment"].contains(value.lowercased())
    if !look && comment { return nil }
    let style = comment || ["未知", "款式未知", "未知款式", "无", "null", "unknown", "具体中文款式"].contains(value.lowercased()) ? "" : value
    if !look && style.isEmpty && ["note", "说明", "comment", "description", "explanation"].contains(where: { row[$0] != nil }) { return nil }
    let layers = garmentLayers(row["layers"], style: style)
    let color = cleanColor(row["color_name"], row["color_hex"])
    guard !style.isEmpty || !layers.isEmpty || color != nil else { return nil }
    let complete = !style.isEmpty && !layers.isEmpty && color != nil
    return RecognizedGarment(styleType: style, fit: plainText(row["fit"]) ?? (complete ? "常规" : ""),
                             colorName: color?.name ?? "", colorHex: color?.hex ?? "", layers: layers)
}

let visionSourceHint = "_visionSourceCount"

func visionCollectionKey(_ root: [String: Any]) -> String? {
    let normalized = normalizedVisionObject(root)
    return ["pieces", "slots", "data", "results"].first {
        normalized[$0] is [Any] || normalized[$0] is [String: Any]
    }
}

func hasVisionFields(_ row: [String: Any], look: Bool) -> Bool {
    let style = plainText(row["style_type"])?.lowercased()
    if !look && ["note", "说明", "comment"].contains(style ?? "") { return false }
    if !look && style == nil && ["note", "说明", "comment"].contains(where: { row[$0] != nil }) { return false }
    return ["style_type", "fit", "color_name", "color_hex"].contains { plainText(row[$0]) != nil }
}

/// 默认整套缺字段也保留原位，保存前必须补齐。
func sanitizeLook(_ raw: [String: Any]) -> RecognizedLook? {
    sanitizeLook(raw, keepPartial: true)
}

func sanitizeLook(_ raw: [String: Any], keepPartial: Bool) -> RecognizedLook? {
    let raw = normalizedVisionObject(raw)
    guard let source = raw["slots"] ?? raw["pieces"] else { return nil }
    let rows = keepPartial ? visionGarmentRows([["pieces": source]], unfiltered: true) : visionObjectArray(source) ?? []
    // 四字段均为空的模板槽不是漏件。超出上限或原文重复键导致的真实缺口仍要报告。
    let ignored = keepPartial ? rows.filter { !hasVisionFields($0, look: true) }.count : 0
    var slots = [RecognizedSlot]()
    for row in rows {
        let row = normalizedVisionObject(row)
        if keepPartial {
            // 在推断、补色、默认版型之前判断。未知款式、无效色值也是真实的待补信息。
            guard hasVisionFields(row, look: true) else { continue }
            let draft = editableGarment(row, look: true) ?? RecognizedGarment(
                styleType: "", fit: plainText(row["fit"]) ?? "", colorName: "", colorHex: "",
                layers: garmentLayers(row["layers"], style: ""))
            slots.append(RecognizedSlot(layer: draft.layers.first ?? "", styleType: draft.styleType,
                                        fit: draft.fit, colorName: draft.colorName, colorHex: draft.colorHex))
        } else {
            guard let layer = cleanLayers(row["layers"]).first,
                  let style = plainText(row["style_type"]),
                  let color = cleanColor(row["color_name"], row["color_hex"]) else { continue }
            slots.append(RecognizedSlot(layer: layer, styleType: style, fit: cleanFit(row["fit"]),
                                        colorName: color.name, colorHex: color.hex))
        }
        if slots.count >= 50 { break }
    }
    guard !slots.isEmpty else { return nil }
    let season = plainText(raw["season"]).flatMap { seasons.contains($0) ? $0 : nil }
    return RecognizedLook(season: season, slots: slots,
                          sourceCount: keepPartial ? max(rows.count, raw[visionSourceHint] as? Int ?? 0) - ignored : 0)
}

/// 多件：无框仍可匹配或手动裁切，最多 12 件。
func sanitizePieces(_ raw: [String: Any]) -> [RecognizedPiece]? {
    sanitizePieces(raw, keepPartial: true)
}

func sanitizePieces(_ raw: [String: Any], keepPartial: Bool) -> [RecognizedPiece]? {
    let raw = normalizedVisionObject(raw)
    let rows: [[String: Any]]
    if keepPartial {
        rows = visionGarmentRows([raw])
    } else {
        guard let legacy = visionObjectArray(raw["pieces"]) else { return nil }
        rows = legacy
    }
    let sourceCount = keepPartial ? max(rows.count, raw[visionSourceHint] as? Int ?? 0) : 0
    var pieces = [RecognizedPiece]()
    for row in rows {
        guard let item = keepPartial ? editableGarment(row) : legacyGarment(row) else { continue }
        let box = cleanBBox(row, defaults: raw)
        guard keepPartial || box != nil else { continue }
        pieces.append(RecognizedPiece(layers: item.layers,
                                      styleType: item.styleType,
                                      fit: item.fit,
                                      colorName: item.colorName,
                                      colorHex: item.colorHex,
                                      bbox: box ?? [], sourceCount: sourceCount))
        if pieces.count >= 12 { break }
    }
    return pieces.isEmpty ? nil : pieces
}

private let visionAliases: [String: String] = [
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
func visionCanonicalKey(_ key: String) -> String {
    let compact = key.lowercased().replacingOccurrences(of: "_", with: "")
        .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
    return visionAliases[compact] ?? visionAliases[key] ?? key
}

/// glm-4v-flash 常把字段写成 camelCase、同义词或中文字段名，并偶尔把单件
/// 结果包在 `item`/`garment` 对象里。先收敛字段名，再走同一套白名单和必填校验。
private func normalizedVisionObject(_ input: [String: Any]) -> [String: Any] {
    var output = [String: Any]()
    let canonicalFields = Set(["style_type", "fit", "color_name", "color_hex", "layers", "bbox", "pieces", "slots", "season"])
    // 规范字段优先，单数 layer 比泛分类 category 更具体。
    func priority(_ key: String) -> Int {
        if canonicalFields.contains(key) { return 0 }
        return ["layer", "功能层", "层"].contains(key.lowercased()) ? 1 : 2
    }
    let entries = input.sorted { (priority($0.key), $0.key) < (priority($1.key), $1.key) }
    for (key, value) in entries {
        let canonical = visionCanonicalKey(key)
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

/// 数组可能含说明行或多层包装。沿用字段别名，保留每个包装声明的坐标约定。
func visionGarmentRows(_ rows: [Any], legacy: Bool = false, unfiltered: Bool = false) -> [[String: Any]] {
    func flatten(_ row: [String: Any]) -> [[String: Any]] {
        if !legacy, let wrapped = row["pieces"] ?? row["slots"] ?? row["data"] ?? row["results"],
           wrapped is [Any] || wrapped is [String: Any] {
            return ((wrapped as? [Any]) ?? [wrapped]).flatMap { value -> [[String: Any]] in
                var child = value as? [String: Any] ?? [:]
                for key in ["bbox_format", "bbox_scale"] where child[key] == nil { child[key] = row[key] }
                return flatten(child)
            }
        }
        if let nested = visionObjectArray(row["pieces"]) {
            return nested.flatMap { child -> [[String: Any]] in
                var child = child
                for key in ["bbox_format", "bbox_scale"] where child[key] == nil {
                    child[key] = row[key]
                }
                return flatten(child)
            }
        }
        if !legacy { return [row] }
        guard plainText(row["style_type"]) != nil,
              row["color_name"] != nil || row["color_hex"] != nil else { return [] }
        return [row]
    }
    let expanded = rows.map { normalizedVisionObject($0 as? [String: Any] ?? [:]) }.flatMap(flatten)
    // 无关数组不抢占后续结果。选定容器后须保留无效行，直到记录原始件数。
    return legacy || unfiltered || expanded.contains(where: { editableGarment($0) != nil }) ? expanded : []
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

private func garmentLayers(_ value: Any?, style: String, legacy: Bool = false) -> [String] {
    let aliases = ["外层": "outer", "外套": "outer", "中层": "mid", "内搭": "inner", "内层": "inner",
                   "下装": "bottom", "裤子": "bottom", "裙子": "bottom", "pants": "bottom", "skirt": "bottom",
                   "鞋": "shoes", "鞋靴": "shoes", "shoe": "shoes", "包": "bag", "包袋": "bag",
                   "配饰": "accessory", "饰品": "accessory", "accessories": "accessory"]
    let values = (value as? [Any]) ?? [value ?? ""]
    let keys = values.compactMap(plainText).flatMap {
        $0.lowercased().split { ",，、/|;；".contains($0) || $0.isWhitespace }
    }.map { aliases[String($0)] ?? String($0) }
    let layers = EngineLayers.normalize(keys)
    // 只纠正唯一上身层或补明确缺层。用末尾品类，避免把连帽卫衣、包臀裙按前缀归类。
    guard (layers.isEmpty && (!legacy || keys.isEmpty)) || (layers.count == 1 && ["outer", "mid", "inner"].contains(layers[0])) else { return layers }
    if !legacy && layers.isEmpty && ["大衣", "风衣", "夹克", "羽绒服", "外套", "棉服"].contains(where: { style.hasSuffix($0) }) { return ["outer"] }
    if style.hasSuffix("连帽") || style.hasSuffix("面包") { return layers }
    let rules: [(String, [String])] = [
        ("bottom", ["裤", "裤子", "裙", "裙子"]),
        ("shoes", ["鞋", "鞋子", "靴", "靴子"]),
        ("bag", ["包", "包袋", "手袋", "背囊"]),
        ("accessory", ["帽", "帽子", "围巾", "丝巾", "墨镜", "太阳镜", "腰带", "皮带", "首饰", "项链", "耳环",
                       "手套", "眼镜", "袜子", "手链", "耳钉", "手表"])
    ]
    for (key, endings) in rules where endings.contains(where: { style.hasSuffix($0) }) { return [key] }
    guard layers.isEmpty || layers == ["outer"] else { return layers }
    if ["卫衣", "毛衣", "针织开衫", "针织衫"].contains(where: { style.hasSuffix($0) }) { return ["mid"] }
    if ["T恤", "T恤衫", "衬衫", "打底衫", "POLO衫", "吊带", "背心"].contains(where: { style.uppercased().hasSuffix($0) }) { return ["inner"] }
    return layers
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
    let input = plainText(nameValue) ?? ""
    let embeddedHex = input.hasPrefix("#") ? cleanHex(input) : nil
    let rawName = embeddedHex == nil ? input : ""
    let preset = rawName.isEmpty ? nil : ColorEngine.presetName(rawName)
    var name = preset ?? rawName
    var hex = cleanHex(hexValue) ?? embeddedHex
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
func cleanBBox(_ row: [String: Any], defaults: [String: Any]) -> [Double]? {
    let value = row["bbox"]
    // 无标注数组始终按归一化 xywh 解释，不能从数值猜测像素、千分比或右下角。
    let format = plainText(row["bbox_format"] ?? defaults["bbox_format"])?.lowercased() ?? "xywh"
    guard ["xywh", "xyxy"].contains(format) else { return nil }
    let scale = row["bbox_scale"] ?? defaults["bbox_scale"] ?? 1
    guard let divisor = Double(String(describing: scale)), divisor == 1 || divisor == 1000 else { return nil }
    let rows: [Any]
    if let array = value as? [Any] { rows = array }
    else if let text = value as? String {
        rows = text.split { ",，[]".contains($0) || $0.isWhitespace }.map(String.init)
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
        numbers.append(number / divisor)
    }
    if format == "xyxy" {
        numbers[2] -= numbers[0]
        numbers[3] -= numbers[1]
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
