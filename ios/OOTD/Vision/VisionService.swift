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
    var needsLayerConfirmation = false
}

struct RecognizedSlot: Equatable, Sendable {
    var layer: String
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var needsLayerConfirmation = false
}

struct RecognizedLook: Equatable, Sendable {
    var season: String?
    var slots: [RecognizedSlot]
    /// 仅默认智谱提供漏件计数，其他入口用 0 表示不提示。
    var sourceCount = 0
    var missingUpper = false
    var incompleteOutfit = false
    var possibleOmissions: Bool { missingUpper || incompleteOutfit || sourceCount > slots.count }

    private static let upperLayers = ["outer", "mid", "inner"]
    private static let nonUpperLayers = ["bottom", "shoes", "bag", "accessory"]
    static func coverall(_ style: String) -> Bool {
        style.hasSuffix("服") && (style.contains("连体") || style.contains("连身"))
    }

    static func onePiece(_ style: String) -> Bool {
        coverall(style) ||
        ["连衣裙", "连身裙", "礼服裙", "吊带裙", "背心裙", "背带裙", "衬衫裙", "t恤裙", "连体衣", "连身衣",
         "连体裤", "连身裤", "连体裙", "连衣裤", "连体短裤", "连身短裤", "连体长裤", "连身长裤",
         "jumpsuit", "romper", "dress"].contains(where: style.lowercased().hasSuffix)
    }

    var needsUpperCheck: Bool {
        guard slots.contains(where: { $0.layer == "bottom" }) else { return false }
        // 未知层可能就是漏报层名的上装，交给原槽位补填。
        return slots.allSatisfy { slot in
            guard !Self.onePiece(slot.styleType) else { return false }
            if !slot.layer.isEmpty { return Self.nonUpperLayers.contains(slot.layer) }
            return garmentLayers(nil, style: slot.styleType).contains(where: Self.nonUpperLayers.contains)
        }
    }

    var needsInnerCheck: Bool {
        // 只核查单独出现的可敞开上装。衬衫即使误标 mid 也已经占了内搭的位置。
        let tops = slots.filter { Self.upperLayers.contains($0.layer) }
        guard tops.count == 1, let top = tops.first, top.layer != "inner",
              top.layer == "outer" || top.styleType.contains("开衫") || top.styleType.contains("开襟"),
              garmentLayers(nil, style: top.styleType) != ["inner"] else { return false }
        return slots.allSatisfy { !$0.layer.isEmpty && !Self.onePiece($0.styleType) }
    }

    mutating func addInnerSlot(_ answer: RecognizedLook?) {
        guard needsInnerCheck else { return }
        // 无清晰的独立内搭时保留原清单和漏件提示，避免凭空增加一件。
        missingUpper = true
        guard let answer, answer.slots.count == 1, let inner = answer.slots.first,
              inner.layer == "inner", !inner.styleType.isEmpty, !inner.colorName.isEmpty,
              garmentLayers(nil, style: inner.styleType) == ["inner"],
              !slots.contains(where: { Self.upperFamily($0.styleType) == Self.upperFamily(inner.styleType) }),
              slots.count < 50 else { return }
        sourceCount = max(sourceCount, slots.count) + 1
        slots.append(inner)
        missingUpper = false
    }

    private static func upperFamily(_ style: String) -> String {
        let name = style.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        if name.hasSuffix("针织短袖") || (name.contains("短袖") && (name.hasSuffix("毛衣") || name.hasSuffix("针织衫"))) {
            return "T恤"
        }
        for group in [["衬衫", "衬衣", "衬衫式外套"], ["T恤", "T恤衫", "圆领T", "短袖上衣"],
                      ["开衫", "开襟毛衣"], ["毛衣", "针织衫", "套头衫"], ["卫衣"],
                      ["大衣"], ["风衣"], ["夹克", "牛仔外套", "短外套"], ["棉服", "棉衣", "羽绒服"]] {
            if group.contains(where: name.hasSuffix) { return group[0] }
        }
        return name
    }

    fileprivate static func similarity(_ a: RecognizedSlot, _ b: RecognizedSlot) -> Int {
        guard a.layer.isEmpty || b.layer.isEmpty || a.layer == b.layer else { return 0 }
        return (upperFamily(a.styleType) == upperFamily(b.styleType) && !a.styleType.isEmpty ? 2 : 0)
            + (a.colorName == b.colorName && !a.colorName.isEmpty &&
                (a.layer != "accessory" || a.styleType.isEmpty || b.styleType.isEmpty) ? 1 : 0)
    }

    private func containsUpper(_ candidate: RecognizedSlot) -> Bool {
        slots.contains { existing in
            let sameColor = (!existing.colorName.isEmpty && existing.colorName == candidate.colorName)
                || (!existing.colorHex.isEmpty && existing.colorHex == candidate.colorHex)
            return sameColor && Self.upperFamily(existing.styleType) == Self.upperFamily(candidate.styleType)
        }
    }

    mutating func addUpperSlots(_ answer: RecognizedLook?) {
        guard needsUpperCheck else { return }
        sourceCount = max(sourceCount, slots.count)
        for slot in answer?.slots ?? [] {
            guard Self.upperLayers.contains(slot.layer), !slot.styleType.isEmpty,
                  !Self.onePiece(slot.styleType)
            else { continue }
            // 同色近称也可能是两件实物，合并前计件，让清单和快捷指令提示可能漏件。
            sourceCount += 1
            guard slots.count < 50, !containsUpper(slot) else { continue }
            slots.append(slot)
        }
        missingUpper = needsUpperCheck
    }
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
    var needsLayerConfirmation = false
    /// 款式或层变化时，批删还要核对更改前的候选范围。空层表示原先不能自动勾选。
    var priorMatch: PhotoMatchInput?
    /// 批删只本地化清单文案，候选匹配仍使用原款式。
    var photoDisplayStyle: String?
    /// 与清洗后的行绑定，过滤和补问后仍对应原图这件。
    var rawColorName: String = ""

    // 同名同色且高度重叠仅提示核对，原始行数和可编辑的行都保留。
    static func hasLikelyDuplicate(_ pieces: [RecognizedPiece]) -> Bool {
        for (index, item) in pieces.enumerated() where item.sourceCount > 0 && !item.styleType.isEmpty {
            if pieces.prefix(index).contains(where: {
                $0.styleType == item.styleType && $0.colorName == item.colorName &&
                    visionBoxesMatch($0.bbox, item.bbox, minimumIoU: 0.9)
            }) { return true }
        }
        return false
    }

    struct PhotoMatchInput: Equatable, Sendable {
        let style: String
        let layers: [String]
    }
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
    var displayTag: String { self == .unknown ? "" : "［" + AppLanguage.text(rawValue) + "］" }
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
    /// 仅在工厂未能构造服务时显示。
    static func setupHint(_ settings: LocalSettings) -> String {
        if settings.visionMode == "cloud", settings.visionEnabled {
            return AppLanguage.text("vision.missingKey")
        }
        return AppLanguage.text(IngestFlowRules.manualHint)
    }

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

/// 只处理用户确认的框。先完成所有组，再按缺号单独补问，截止时交还已经取得的结果。
@MainActor
final class ConfirmedGroups {
    private var values: [RecognizedGarment?]
    private var worker: Task<Void,Never>?
    private var timer: Task<Void,Never>?
    private var continuation: CheckedContinuation<[RecognizedGarment?],Never>?

    private init(count: Int) { values = Array(repeating:nil,count:count) }

    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        worker?.cancel()
        timer?.cancel()
        continuation.resume(returning:values)
    }

    static func run(count:Int, budget:Duration = .seconds(120),
                    ask:@escaping @MainActor (Range<Int>, ContinuousClock.Instant) async -> [RecognizedGarment?]?) async -> [RecognizedGarment?] {
        guard (1...12).contains(count) else { return [] }
        let job = ConfirmedGroups(count:count)
        let deadline = ContinuousClock.now.advanced(by:budget)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                job.continuation = continuation
                guard !Task.isCancelled else { job.finish(); return }
                job.timer = Task {
                    try? await Task.sleep(until:deadline,clock:.continuous)
                    if !Task.isCancelled { job.finish() }
                }
                job.worker = Task {
                    defer { job.finish() }
                    var missing = [Int]()
                    for start in stride(from:0,to:count,by:4) {
                        let group = start..<min(start+4,count)
                        for _ in 0..<2 {
                            guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                            guard let rows = await ask(group,deadline), rows.count == group.count else { continue }
                            guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                            for (index,row) in zip(group,rows) {
                                job.values[index] = row
                                if row?.styleType.isEmpty != false { missing.append(index) }
                            }
                            break
                        }
                    }
                    for index in missing {
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                        let rows = await ask(index..<(index+1),deadline)
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                        if let rows, rows.count == 1, let row = rows[0], !row.styleType.isEmpty {
                            job.values[index] = row
                        }
                    }
                }
            }
        } onCancel: { Task { @MainActor in job.finish() } }
    }
}

func confirmedGarments(_ object: [String: Any], count: Int, limit: Int = 4) -> [RecognizedGarment?] {
    guard (1...limit).contains(count) else { return [] }
    let rows = visionGarmentRows([object], unfiltered: true)
    var output = [RecognizedGarment?](repeating: nil, count: count)
    var seen = Set<Int>()
    for row in rows {
        guard let raw = row["index"], let index = Int(String(describing: raw)), (1...count).contains(index) else { continue }
        if let number = raw as? NSNumber, String(cString: number.objCType) == "c" { continue }
        var item = editableGarment(row)
        if let color = plainText(row["color_name"]),
           color.range(of:"(包|衣|衫|裤|裙|鞋|靴|围巾|帽|手套|腰带|眼镜|手表)$",options:.regularExpression) != nil {
            item?.colorName = ""
            item?.colorHex = ""
        }
        output[index - 1] = seen.insert(index).inserted ? item : nil
    }
    return output
}

enum WardrobeCount: Equatable, Sendable {
    case single(RecognizedGarment)
    case multiple(Int)

    private static let uncertainStyles: Set<String> = ["无法确定", "不确定", "无法辨认", "无法识别"]

    static func pairKind(_ style: String) -> String? {
        for (kind, endings) in [
            ("shoes", ["鞋","鞋子","靴","靴子","凉拖","人字拖"]),
            ("hand", ["手套"]), ("socks", ["袜","袜子"]),
            ("earring", ["耳环","耳钉","耳饰","耳坠","耳夹","耳线"]),
            ("cuff", ["袖扣"]), ("sleeve", ["袖套","冰袖"]), ("knee", ["护膝"])
        ] where endings.contains(where:style.hasSuffix) { return kind }
        return nil
    }

    static func pairStyle(_ name: String) -> String {
        let style = name.replacingOccurrences(of:"^[左右](侧|边|只|脚)?",with:"",options:.regularExpression)
        return pairKind(style) == nil ? name : style
    }

    static func category(_ item: RecognizedGarment) -> String? {
        let name = item.styleType
        if RecognizedLook.onePiece(name) { return "onePiece" }
        if let pair = pairKind(name) { return pair }
        let accessory = MatcherEngine.accessoryGroup(name)
        if !accessory.hasPrefix("custom:") { return accessory }
        let layers = compatibleLayers(for:name)
        let layer = (layers.isEmpty ? item.layers : layers).first
        switch layer {
        case "outer","mid","inner": return "top"
        case "shoes","bag","bottom": return layer
        default: return nil
        }
    }

    static func parse(_ raw: [String: Any]) -> Self? {
        inspect(raw)?.result
    }

    static func inspect(_ raw: [String: Any]) -> (result: Self, categories: Set<String>)? {
        let root = normalizedVisionObject(raw)
        guard let rows = root["pieces"] as? [Any], !rows.isEmpty else { return nil }
        let all = visionGarmentRows(rows, unfiltered: true)
        let garments = all.filter { !uncertainStyles.contains(plainText($0["style_type"]) ?? "") }
        let dropped = all.count - garments.count
        let hint = (raw[visionSourceHint] as? Int).map { $0 - dropped }
        let valid = garments.compactMap { editableGarment($0) }
        guard !valid.isEmpty else { return nil }
        let categories = Set(valid.compactMap(category))
        if valid.count > 1 {
            var number = valid.count
            if garments.count == valid.count, (hint ?? valid.count) == valid.count {
                let groups = Dictionary(grouping:valid.indices) { pairKind(valid[$0].styleType) }
                for (kind, indices) in groups where kind != nil && indices.count == 2 {
                    let a = valid[indices[0]], b = valid[indices[1]]
                    if pairStyle(a.styleType) == pairStyle(b.styleType),
                       !a.colorName.isEmpty, a.colorName == b.colorName { number -= 1 }
                }
            }
            return (number == 1 ? .single(valid[0]) : .multiple(number), categories)
        }
        guard garments.count == 1, (hint ?? 1) == 1,
              let garment = sanitizeGarment(dropped == 0 ? raw : garments[0]) else { return nil }
        return (.single(garment), categories)
    }
}

func sanitizeGarment(_ raw: [String: Any]) -> RecognizedGarment? {
    sanitizeGarment(raw, keepPartial: true)
}

func sanitizeGarment(_ raw: [String: Any], keepPartial: Bool) -> RecognizedGarment? {
    if !keepPartial { return legacyFirst(normalizedVisionObject(raw)) }
    // 优先原始层合法的完整结果，再选明确推断，最后保留可手填的首件。
    var inferred: RecognizedGarment?
    var draft: RecognizedGarment?
    var unnamed: RecognizedGarment?
    var withoutColor: RecognizedGarment?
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
        if item.colorName.isEmpty {
            if withoutColor == nil { withoutColor = item }
            return nil
        }
        if !cleanLayers(row["layers"]).isEmpty { return item }
        if !item.layers.isEmpty && inferred == nil { inferred = item }
        if draft == nil { draft = item }
        return nil
    }
    return visit(normalizedVisionObject(raw)) ?? inferred ?? draft ?? unnamed ?? withoutColor
}

// 保留批删的匹配词表。入库、整身和批删展示再使用下方中文款式表。
private let additionalStyles = [
    "camisole": "吊带", "slipdress": "吊带裙", "vest": "背心", "tanktop": "背心",
]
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

private func cleanStyle(_ value: Any?, includeAdditional: Bool = true) -> String? {
    guard let text = plainText(value) else { return nil }
    let key = text.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    if includeAdditional, let style = additionalStyles[key] { return style }
    return styleTranslations[key] ?? text
}

private let presetStyles = [
    "quiltedjacket":"绗缝夹克", "casualshirt":"休闲衬衫", "stripedshirt":"条纹衬衫",
    "denimjeans":"牛仔裤", "denimpants":"牛仔裤", "flatshoes":"平底鞋", "backlessjacket":"露背夹克",
    "coveralls":"连体工作服", "boilersuit":"连体工作服",
]

private let localizedStyles = [
    "blouse": "女式衬衫", "top": "上衣", "croptop": "短款上衣", "polo": "POLO衫",
    "buttondownshirt": "翻领衬衫", "overshirt": "衬衫式外套", "denimshirt": "牛仔衬衫",
    "shortsleevetshirt": "短袖T恤", "longsleevetshirt": "长袖T恤", "graphictee": "印花T恤",
    "knittop": "针织衫", "knittedcardigan": "针织开衫", "turtleneck": "高领衫",
    "blazer": "西装外套", "suitjacket": "西装外套", "windbreaker": "防风外套",
    "leatherjacket": "皮夹克", "bomberjacket": "飞行夹克", "pufferjacket": "羽绒服",
    "raincoat": "雨衣", "overcoat": "大衣", "woolcoat": "羊毛大衣", "jumpsuit": "连体裤",
    "romper": "连体短裤", "minidress": "短款连衣裙", "maxidress": "长款连衣裙",
    "miniskirt": "短裙", "midiskirt": "中长裙", "maxiskirt": "长裙", "alineskirt": "A字裙",
    "pencilskirt": "铅笔裙", "shortskirt": "短裙", "longskirt": "长裙",
    "dresspants": "西裤", "suitpants": "西裤", "slacks": "西裤", "chinos": "休闲裤",
    "cargopants": "工装裤", "casualpants": "休闲裤", "sweatpants": "运动裤",
    "trackpants": "运动裤", "joggers": "束脚运动裤", "leggings": "打底裤",
    "widelegpants": "阔腿裤", "straightlegpants": "直筒裤", "skinnyjeans": "紧身牛仔裤",
    "canvasshoes": "帆布鞋", "canvassneakers": "帆布鞋", "trainers": "运动鞋",
    "runningshoes": "跑鞋", "sportsshoes": "运动鞋", "basketballshoes": "篮球鞋",
    "leathershoes": "皮鞋", "dressshoes": "正装鞋", "highheels": "高跟鞋", "heels": "高跟鞋",
    "flats": "平底鞋", "balletflats": "芭蕾平底鞋", "slippers": "拖鞋", "flipflops": "人字拖鞋",
    "chelseaboots": "切尔西靴", "kneehighboots": "长靴", "martinboots": "马丁靴",
    "shoulderbag": "单肩包", "crossbodybag": "斜挎包", "messengerbag": "邮差包",
    "clutch": "手拿包", "purse": "手提包", "canvasbag": "帆布包", "tote": "托特包",
    "sunhat": "遮阳帽", "buckethat": "渔夫帽", "beret": "贝雷帽", "visor": "遮阳帽",
    "shawl": "披肩", "silkscarf": "丝巾", "gloves": "手套", "socks": "袜子",
    "glasses": "眼镜", "watch": "手表", "bracelet": "手链", "necklace": "项链",
    "earrings": "耳环", "ring": "戒指", "tie": "领带", "bowtie": "领结"
]

func localizedStyle(_ text: String, cleanMixed: Bool = false, preset: Bool = true) -> String {
    let key = text.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    if preset, let style = presetStyles[key] { return style }
    if let style = localizedStyles[key] { return style }
    if let style = localizedStyles[key + "s"] ?? styleTranslations[key + "s"] { return style }
    // 批删展示沿用原规则。入库和整身仅保留中文款式中的惯用字母。
    if cleanMixed, text.range(of: "[一-鿿]", options: .regularExpression) != nil,
       text.range(of: "[a-zA-Z]", options: .regularExpression) != nil {
        let compact = text
            .replacingOccurrences(of: #"(?i)(T)\s+(?=恤)|(POLO)\s+(?=[衫领])"#,
                                  with: "$1$2", options: .regularExpression)
        // 保留 V 字领、3D、H&M 等短标记。英文修饰词可能直接接 T恤或 POLO衫。
        let cleaned = compact.replacingOccurrences(
            of: #"(?i)[（(][a-z ,，'’_-]+[）)]|[a-z]+(?:[-'’][a-z]+)+|(POLO(?=[衫领]))|[a-z]{2,}?(?=T恤|POLO[衫领])|[a-z]{2,}"#,
            with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_/")))
        guard cleaned != compact else { return compact }
        guard !compatibleLayers(for: cleaned).isEmpty else { return "" }
        return cleaned.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
    }
    // 中文款式允许 T恤、POLO衫、A字裙等惯用写法，未知英文交给用户补填。
    let rest = text.uppercased().replacingOccurrences(of: "POLO衫", with: "衫")
        .replacingOccurrences(of: "POLO领", with: "领")
    if rest.range(of: "[A-Z]{2,}", options: .regularExpression) != nil { return "" }
    if rest.range(of: "[A-Z]", options: .regularExpression) != nil &&
        rest.range(of: "[一-鿿]", options: .regularExpression) == nil { return "" }
    return text
}

// 明确的空款式或无法本地化的英文可手填，排除说明和占位文本。
private func unnamedDraft(_ row: [String: Any]) -> RecognizedGarment? {
    guard let value = row["style_type"], value is String || value is NSNull,
          row["note"] == nil, row["说明"] == nil else { return nil }
    if let style = cleanStyle(value) {
        guard !["note", "comment", "unknown", "null"].contains(style.lowercased()),
              localizedStyle(style, cleanMixed: true).isEmpty else { return nil }
    }
    let layers = garmentLayers(row["layers"], style: "")
    let color = firstVisionColor(row["color_name"], row["color_hex"])
    guard !layers.isEmpty || color != nil else { return nil }
    return RecognizedGarment(styleType: "", fit: plainText(row["fit"]) ?? "",
                             colorName: color?.name ?? "", colorHex: color?.hex ?? "", layers: layers, needsLayerConfirmation: shouldCheckLayer(row["layers"], "", layers))
}

// 只读已归一的字段。整图保存不依赖裁切框。
private func garmentFields(_ raw: [String: Any]) -> RecognizedGarment? {
    guard let originalStyle = cleanStyle(raw["style_type"]), !["未知", "无", "null", "unknown", "具体中文款式", "note", "说明", "comment"].contains(originalStyle.lowercased()) else { return nil }
    let styleType = localizedStyle(originalStyle, cleanMixed: true)
    guard !styleType.isEmpty else { return nil }
    let color = firstVisionColor(raw["color_name"], raw["color_hex"]) ?? (name:"",hex:"")
    let layers = garmentLayers(raw["layers"], style: styleType)
    return RecognizedGarment(styleType: styleType,
                             fit: cleanFit(raw["fit"]),
                             colorName: color.name,
                             colorHex: color.hex,
                             layers: layers, needsLayerConfirmation: shouldCheckLayer(raw["layers"], styleType, layers))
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
    let layers = garmentLayers(row["layers"], style: style, policy: .legacy)
    guard !layers.isEmpty else { return nil }
    return RecognizedGarment(styleType: style, fit: cleanFit(row["fit"]),
                             colorName: color.name, colorHex: color.hex, layers: layers)
}

// 说明、无内容占位符不建草稿。款式、层、颜色任一有实质信息即可手动补全。
private func editableGarment(_ row: [String: Any], look: Bool = false, photoDelete: Bool = false) -> RecognizedGarment? {
    let value = cleanStyle(row["style_type"]) ?? ""
    let comment = ["note", "说明", "comment"].contains(value.lowercased())
    if !look && comment { return nil }
    let original = comment || ["未知", "款式未知", "未知款式", "无", "null", "unknown", "具体中文款式"].contains(value.lowercased()) ? "" : value
    let style = photoDelete ? original : localizedStyle(original, cleanMixed: true)
    if !look && style.isEmpty && ["note", "说明", "comment", "description", "explanation"].contains(where: { row[$0] != nil }) { return nil }
    let layers = garmentLayers(row["layers"], style: style, photoDelete: photoDelete)
    var color = firstVisionColor(row["color_name"], row["color_hex"])
    if color == nil, !look, !photoDelete, row["bbox_2d"] != nil,
       let name = plainText(row["color_name"])?.prefix(while: { !"（(".contains($0) }) {
        color = cleanColor(String(name), nil)
    }
    guard !original.isEmpty || !layers.isEmpty || color != nil else { return nil }
    let complete = !style.isEmpty && !layers.isEmpty && color != nil
    return RecognizedGarment(styleType: style, fit: plainText(row["fit"]) ?? (complete ? "常规" : ""),
                             colorName: color?.name ?? "", colorHex: color?.hex ?? "", layers: layers, needsLayerConfirmation: shouldCheckLayer(row["layers"], style, layers, photoDelete: photoDelete))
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
        || ["color_name","color_hex"].contains { (row[$0] as? [Any])?.contains { plainText($0) != nil } == true }
}

/// 仅完整的原始 slots 数组可去重。损坏字段和待补行交给正常的清洗与提示路径。
func completeVisionOutfit(_ root: [String: Any], rows: [[String: Any]]) -> Bool {
    guard let slots = root["slots"] as? [[String: Any]], slots.count == rows.count,
          slots.count <= 50, root["pieces"] == nil else { return false }
    if let season = root["season"], !seasons.contains(plainText(season) ?? "") { return false }
    return rows.allSatisfy { row in
        guard let item = editableGarment(row, look: true), !item.styleType.isEmpty,
              !item.colorName.isEmpty, !cleanLayers(row["layers"]).isEmpty else { return false }
        return row["fit"] == nil || row["fit"] is String
    }
}

/// 「套装」「整套搭配」只概括全身、没有分层时不是一件衣物。带具体修饰词的套装可能是实物，保留。
private func isOutfitSummary(_ row: [String: Any]) -> Bool {
    guard modelLayerKeys(row["layers"]).isEmpty, let style = plainText(row["style_type"]) else { return false }
    return style.range(of: "^(整套|全套|全身|整身|整体|日常)?(服装|服饰|衣物|衣服|穿着)?(套装|搭配|穿搭|造型|整套|全套)$",
                       options: .regularExpression) != nil
}

private func isOutfitRow(_ row: [String: Any]) -> Bool {
    hasVisionFields(row, look: true) && !isOutfitSummary(row)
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
    let ignored = keepPartial ? rows.filter { !isOutfitRow($0) }.count : 0
    var slots = [RecognizedSlot]()
    for row in rows {
        let row = normalizedVisionObject(row)
        if keepPartial {
            // 在推断、补色、默认版型之前判断。未知款式、无效色值也是真实的待补信息。
            guard isOutfitRow(row) else { continue }
            let draft = editableGarment(row, look: true) ?? RecognizedGarment(
                styleType: "", fit: plainText(row["fit"]) ?? "", colorName: "", colorHex: "",
                layers: [], needsLayerConfirmation: true)
            slots.append(RecognizedSlot(layer: draft.layers.first ?? "", styleType: draft.styleType,
                                        fit: draft.fit, colorName: draft.colorName, colorHex: draft.colorHex,
                                        needsLayerConfirmation: draft.needsLayerConfirmation))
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

/// 整身沿用槽位清洗和季节，定位只用于本次补问，不落库。
struct OutfitDraft {
    var look: RecognizedLook
    var boxes: [[Double]]
    var colors: [String]

    init(_ fallback:RecognizedLook) {
        look = fallback
        boxes = Array(repeating:[],count:fallback.slots.count)
        colors = fallback.slots.map(\.colorName)
        for i in look.slots.indices where !Self.named(look.slots[i].styleType) {
            look.slots[i].styleType = ""
        }
    }

    mutating func appendMissing(_ other:OutfitDraft) {
        // 首答无框的一件不能比位置，按同层且同款或同色认领第二答中的一件，避免重复追加。
        var claimed = Set<Int>()
        for i in look.slots.indices where boxes[i].count != 4 {
            let rest = other.look.slots.indices.filter { j in
                !claimed.contains(j) && !boxes.contains { visionBoxesMatch($0,other.boxes[j],minimumIoU:0.35) }
            }
            let ranked = rest.map { (index:$0, score:RecognizedLook.similarity(look.slots[i],other.look.slots[$0])) }
            if let best = ranked.max(by:{ $0.score < $1.score }), best.score > 0 { claimed.insert(best.index) }
        }
        for i in other.look.slots.indices where other.boxes[i].count == 4 && !claimed.contains(i) {
            let box = other.boxes[i]
            guard !boxes.contains(where:{ visionBoxesMatch($0,box,minimumIoU:0.35) }) else { continue }
            boxes.append(box)
            colors.append(other.colors[i])
            look.slots.append(other.look.slots[i])
        }
        look.missingUpper = look.needsUpperCheck
        look.sourceCount = max(look.sourceCount,look.slots.count)
    }

    init?(_ raw:[String:Any]) {
        guard var result = sanitizeLook(raw) else { return nil }
        let all = visionGarmentRows([raw],unfiltered:true)
        let rows = all.filter(isOutfitRow)
        guard rows.count == result.slots.count else { return nil }
        let scale = localizedBoxScale(all,defaults:raw)
        boxes = rows.map { cleanBBox($0,defaults:raw,localized:true,scaleHint:scale) ?? [] }
        colors = rows.map { plainText($0["color_name"]) ?? "" }
        if result.season == nil {
            result.season = all.compactMap { plainText($0["season"]) }.first(where:seasons.contains)
        }
        for i in result.slots.indices where !Self.named(result.slots[i].styleType) {
            result.slots[i].styleType = ""
        }
        look = result
    }

    private static func named(_ name:String) -> Bool {
        !compatibleLayers(for:name).isEmpty || name.range(of:
            #"(衣|衫|恤|上装|外套|大褂|夹克|西装|背心|马甲|吊带|裤|裙|鞋|靴|包|袋|帽|巾|手套|腰带|皮带|镜|表|项链|袜|耳环|戒指|披肩|礼服|球服|连体服|运动服|长袖|短袖)$"#,
            options:.regularExpression) != nil
    }

    var missing: [Int] { look.slots.indices.filter { look.slots[$0].styleType.isEmpty } }

    func location(_ index:Int) -> String {
        let b = boxes[index]
        guard b.count == 4 else { return "无框" }
        return String(describing:[b[0],b[1],b[0]+b[2],b[1]+b[3]].map { Int(($0*1000).rounded()) })
    }

    mutating func fill(_ answer:[String:Any]) {
        let candidates = confirmedGarments(answer,count:look.slots.count,limit:50)
        for i in missing {
            guard candidates.indices.contains(i), let g = candidates[i], Self.named(g.styleType) else { continue }
            let layers = compatibleLayers(for:g.styleType)
            let previous = look.slots[i].layer
            guard previous.isEmpty || layers.isEmpty || layers.contains(previous) else { continue }
            look.slots[i].styleType = g.styleType
            if previous.isEmpty { look.slots[i].layer = g.layers.first ?? (layers.count == 1 ? layers.first : nil) ?? "" }
        }
    }

    typealias Pair = (top:Int, bottom:Int)
    var joinCandidate: Pair? {
        var matches = [Pair]()
        for i in look.slots.indices {
            let a = look.slots[i], x = boxes[i]
            let sleeveless = ["背心","马甲","吊带"].contains(where:a.styleType.hasSuffix) ||
                (a.styleType.contains("无袖") && ["outer","mid","inner"].contains(a.layer))
            guard x.count == 4, sleeveless, !RecognizedLook.onePiece(a.styleType) else { continue }
            for j in look.slots.indices {
                let b = look.slots[j], y = boxes[j]
                guard y.count == 4, ["裤","裤子"].contains(where:b.styleType.hasSuffix), !RecognizedLook.onePiece(b.styleType),
                      x[1] < y[1], x[1]+x[3] < y[1]+y[3],
                      min(x[0]+x[2],y[0]+y[2])-max(x[0],y[0]) >= 0.5*min(x[2],y[2]) else { continue }
                let gap = y[1] - x[1] - x[3]
                guard gap <= 0.12*min(x[3],y[3]), gap >= -0.5*min(x[3],y[3]) else { continue }
                let same = !colors[i].isEmpty && colors[i] == colors[j] &&
                    !["未知","无","多色","不确定"].contains(colors[i])
                let hasHex = ColorEngine.rgb(a.colorHex) != nil && ColorEngine.rgb(b.colorHex) != nil
                guard hasHex ? ColorEngine.ciede2000(a.colorHex,b.colorHex) <= 18 : same else { continue }
                matches.append((i,j))
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }

    mutating func join(_ pair:Pair, answer:String) {
        var decision = answer.trimmingCharacters(in:.whitespacesAndNewlines)
        for (prefix,suffix) in [("<|begin_of_box|>","<|end_of_box|>"),("```json","```"),("```","```")] {
            if decision.hasPrefix(prefix), decision.hasSuffix(suffix) {
                decision = String(decision.dropFirst(prefix.count).dropLast(suffix.count))
                break
            }
        }
        guard decision.range(of:#"^\s*\{\s*"same"\s*:\s*true\s*\}\s*$"#, options:.regularExpression) != nil,
              let current = joinCandidate, current == pair else { return }
        look.slots[pair.bottom].styleType = "连体裤"
        look.slots[pair.bottom].layer = "bottom"
        look.slots[pair.bottom].needsLayerConfirmation = true
        look.slots.remove(at:pair.top)
        look.sourceCount = max(0,look.sourceCount-1)
    }
}

/// 多件：无框仍可匹配或手动裁切，最多 12 件。
func sanitizePieces(_ raw: [String: Any]) -> [RecognizedPiece]? {
    sanitizePieces(raw, keepPartial: true)
}

func sanitizePieces(_ raw: [String: Any], keepPartial: Bool, photoDelete: Bool = false) -> [RecognizedPiece]? {
    let raw = normalizedVisionObject(raw)
    let rows: [[String: Any]]
    if keepPartial {
        rows = visionGarmentRows([raw])
    } else {
        guard let legacy = visionObjectArray(raw["pieces"]) else { return nil }
        rows = legacy
    }
    let sourceCount = keepPartial ? max(rows.count, raw[visionSourceHint] as? Int ?? 0) : 0
    let scale = keepPartial && !photoDelete ? localizedBoxScale(rows,defaults:raw) : 1000
    var pieces = [RecognizedPiece]()
    for row in rows {
        guard let item = keepPartial ? editableGarment(row, photoDelete: photoDelete) : legacyGarment(row) else { continue }
        let box = cleanBBox(row, defaults: raw, localized: keepPartial && !photoDelete, scaleHint:scale)
        guard keepPartial || box != nil else { continue }
        var priorMatch: RecognizedPiece.PhotoMatchInput?
        if keepPartial {
            let style = cleanStyle(row["style_type"], includeAdditional: false) ?? ""
            let previous = garmentLayers(row["layers"], style: style, policy: .priorPhotoMatch)
            if previous != item.layers || style != item.styleType {
                priorMatch = .init(style: style, layers: previous)
            }
        }
        pieces.append(RecognizedPiece(layers: item.layers,
                                      styleType: item.styleType,
                                      fit: item.fit,
                                      colorName: item.colorName,
                                      colorHex: item.colorHex,
                                      bbox: box ?? [], sourceCount: sourceCount,
                                      needsLayerConfirmation: item.needsLayerConfirmation,
                                      priorMatch: priorMatch,
                                      rawColorName: keepPartial ? plainText(row["color_name"]) ?? "" : ""))
        if pieces.count >= 12 { break }
    }
    return pieces.isEmpty ? nil : pieces
}

func visionBoxesMatch(_ a: [Double], _ b: [Double], minimumIoU: Double = 0.5) -> Bool {
    guard a.count == 4, b.count == 4 else { return false }
    let width = min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0])
    let height = min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
    guard width > 0, height > 0 else { return false }
    let intersection = width * height
    return intersection >= minimumIoU * (a[2] * a[3] + b[2] * b[3] - intersection)
}

// 仅用于审核补答和清理中英混写后的品类，不改变首问分层、批删或自选模型。
private func compatibleLayers(for name: String) -> [String] {
    let style = name.replacingOccurrences(of: #"\s*[（(][^()（）]*[）)]$"#, with: "", options: .regularExpression)
    let tops = ["outer", "mid", "inner"]
    if RecognizedLook.coverall(style) { return tops + ["bottom"] }
    if style.hasSuffix("礼服裙") { return tops + ["bottom"] }
    let inferred = garmentLayers(nil, style: style)
    if let layer = inferred.first { return tops.contains(layer) ? tops : inferred }
    if ["领带", "领结", "披肩", "发箍", "发带", "胸针", "手环", "口罩", "发夹", "胸花"].contains(where: style.hasSuffix) {
        return ["accessory"]
    }
    if ["手提袋", "帆布袋", "购物袋", "托特"].contains(where: style.hasSuffix) { return ["bag"] }
    if ["凉拖", "人字拖", "玛丽珍"].contains(where: style.hasSuffix) { return ["shoes"] }
    let garments = ["上衣", "上装", "衬衣", "连帽衫", "高领衫", "套头衫", "开衫毛衣",
                    "马甲", "棉衣", "雨衣", "西装", "马球衫", "短袖", "长袖", "圆领T", "背带裤",
                    "冲锋衣", "皮衣", "防晒衣", "西服", "罩衫", "雪纺衫", "毛衫", "旗袍", "内衣", "斗篷",
                    "皮草", "披风", "棉袄", "睡袍", "睡衣", "泳衣", "文胸"]
    return RecognizedLook.onePiece(style) || garments.contains(where: style.hasSuffix) ? tops : []
}

/// 复查只采信款式，按原层重新纠偏。框须双向唯一，原有款式也参与排歧。
func fillingMissingStyles(_ primary: [RecognizedPiece], from answer: [String: Any]) -> [RecognizedPiece] {
    // 补问已指定千分 xyxy。显式声明其他坐标的回包按自己的声明解析。
    let defaults: [String: Any] = ["bbox_format": "xyxy", "bbox_scale": 1000]
    var candidates = [Int: [String]]()
    let rows = visionGarmentRows([answer])
    let scale = localizedBoxScale(rows,defaults:defaults)
    for row in rows {
        guard let box = cleanBBox(row, defaults: defaults,localized:true,scaleHint:scale),
              let garment = editableGarment(row), !garment.styleType.isEmpty else { continue }
        let indices = primary.indices.filter { visionBoxesMatch(primary[$0].bbox, box) }
        guard indices.count == 1, let index = indices.first, primary[index].styleType.isEmpty else { continue }
        candidates[index, default: []].append(garment.styleType)
    }
    var result = primary
    for (index, styles) in candidates where styles.count == 1 {
        let style = styles[0]
        let original = primary[index]
        // outer/mid/inner 都是上装，允许在三者间纠偏。跨品类冲突保留待填。
        let allowed = compatibleLayers(for: style)
        guard !allowed.isEmpty, original.layers.allSatisfy(allowed.contains) else { continue }
        let layers = garmentLayers(original.layers, style: style)
        result[index].styleType = style
        result[index].layers = layers
        result[index].needsLayerConfirmation = original.needsLayerConfirmation ||
            shouldCheckLayer(original.layers, style, layers)
    }
    return result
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

private func modelLayerKeys(_ value: Any?) -> [String] {
    let aliases = ["外层": "outer", "外套": "outer", "中层": "mid", "内搭": "inner", "内层": "inner",
                   "下装": "bottom", "裤子": "bottom", "裙子": "bottom", "pants": "bottom", "skirt": "bottom",
                   "鞋": "shoes", "鞋靴": "shoes", "shoe": "shoes", "包": "bag", "包袋": "bag",
                   "配饰": "accessory", "饰品": "accessory", "accessories": "accessory"]
    let values = (value as? [Any]) ?? [value ?? ""]
    let keys = values.compactMap(plainText).flatMap {
        $0.lowercased().split { ",，、/|;；".contains($0) || $0.isWhitespace }
    }.map { aliases[String($0)] ?? String($0) }
    return keys
}

private func shouldCheckLayer(_ raw: Any?, _ style: String, _ resolved: [String], photoDelete: Bool = false) -> Bool {
    guard !resolved.isEmpty else { return true }
    let keys = modelLayerKeys(raw)
    let model = EngineLayers.normalize(keys)
    if model != resolved || model.count > 1 || keys.contains(where: { !EngineLayers.all.contains($0) }) { return true }
    let usual = garmentLayers(nil, style: style, photoDelete: photoDelete)
    return !usual.isEmpty && usual != model
}

private enum LayerPolicy { case preset, priorPhotoMatch, legacy }

private func garmentLayers(_ value: Any?, style: String, policy: LayerPolicy = .preset, photoDelete: Bool = false) -> [String] {
    let keys = modelLayerKeys(value)
    let layers = EngineLayers.normalize(keys)
    // 旧路由只对缺省或唯一上身层纠偏。默认智谱按末尾品类识别明确单层款。
    if policy != .preset {
        let missing = layers.isEmpty && (policy == .priorPhotoMatch || keys.isEmpty)
        let singleTop = layers.count == 1 && ["outer", "mid", "inner"].contains(layers[0])
        guard missing || singleTop else { return layers }
    }
    if policy == .preset {
        let name = style.uppercased()
        if !photoDelete && RecognizedLook.onePiece(style) { return layers }
        if ["连衣裙", "吊带裙", "背心裙", "背带裙", "连身裙", "衬衫裙", "T恤裙", "连体裤", "背带裤"].contains(where: name.hasSuffix) {
            return layers
        }
        if ["T恤", "T恤衫", "吊带", "吊带衫"].contains(where: name.hasSuffix) { return ["inner"] }
        if ["头巾", "披巾", "方巾", "袜", "耳饰", "手镯", "戒指"].contains(where: name.hasSuffix) { return ["accessory"] }
    }
    if policy != .legacy && layers.isEmpty && ["大衣", "风衣", "夹克", "羽绒服", "外套", "棉服"].contains(where: { style.hasSuffix($0) }) { return ["outer"] }
    if style.hasSuffix("连帽") || style.hasSuffix("面包") { return layers }
    let rules: [(String, [String])] = [
        ("bottom", ["裤", "裤子", "裙", "裙子"]),
        ("shoes", ["鞋", "鞋子", "靴", "靴子"]),
        ("bag", ["包", "包袋", "手袋", "背囊"]),
        ("accessory", ["帽", "帽子", "围巾", "丝巾", "墨镜", "太阳镜", "腰带", "皮带", "首饰", "项链", "耳环",
                       "手套", "眼镜", "袜子", "手链", "耳钉", "手表"])
    ]
    for (key, endings) in rules where endings.contains(where: { style.hasSuffix($0) }) { return [key] }
    // 轻量模型常把普通上装统一标为 outer。多层和其他有效层保留原值。
    guard layers.isEmpty || layers == ["outer"] else { return layers }
    if policy == .preset && style.hasSuffix("开衫") { return ["mid"] }
    if ["卫衣", "毛衣", "针织开衫", "针织衫"].contains(where: { style.hasSuffix($0) }) { return ["mid"] }
    if style.hasSuffix("衬衫") { return ["inner"] }
    if policy == .preset && !layers.isEmpty { return layers }
    if ["T恤", "T恤衫", "打底衫", "POLO衫", "马球衫", "吊带", "背心"].contains(where: { style.uppercased().hasSuffix($0) }) { return ["inner"] }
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

// 仅用于默认智谱。自定义色随名称保存六位色值，不扩大编辑器的预设调色板。
private let visionHues = [
    "maroon":"栗", "yellow":"黄", "mustard":"芥末黄", "orange":"橙", "purple":"紫", "violet":"紫",
    "lavender":"淡紫", "pink":"粉", "green":"绿", "blue":"蓝", "cyan":"青", "teal":"青绿",
    "red":"红", "brown":"棕", "gray":"灰", "grey":"灰", "beige":"米", "gold":"金",
    "denimblue":"牛仔蓝", "navyblue":"藏青", "winered":"酒红", "olivegreen":"橄榄绿",
    "militarygreen":"军绿", "armygreen":"军绿", "offwhite":"米白", "coral":"珊瑚红"
]
private let visionSwatches = [
    "栗":"#800000","肉":"#ffdfc4","紫罗兰":"#8a2be2","玫瑰":"#e85a85","酒紫":"#722f57",
    "黄":"#ffd700","浅黄":"#fff4aa","芥末黄":"#d4a017","芥黄":"#d4a017","米黄":"#f5e6bd",
    "紫":"#800080","浅紫":"#c8a2da","深紫":"#4b206d","橙":"#ffa500","粉":"#ffc0cb",
    "浅粉":"#ffdae2","粉红":"#ffc0cb","浅绿":"#90ee90","浅米":"#f5eddb","青":"#00bcbc",
    "青绿":"#00a689","深青":"#006565","金":"#d4af37","棕红":"#8b3e2f","红棕":"#8b3e2f",
    "棕褐":"#805640","灰褐":"#88796b","卡其绿":"#898b58","珊瑚红":"#ff7f50",
    "浅红":"#ff9999","浅灰绿":"#b5c6b5","橙红":"#ff4500","砖红":"#b55239","紫红":"#a42465",
    "薄荷绿":"#a8dcc4","薄荷":"#a8dcc4","玫瑰金":"#b76e79","橘":"#ff8c1a","橘红":"#ff4500","橘黄":"#ffa51f",
    "玫红":"#d81b60","玫瑰红":"#d81b60"
]

private func visionColorName(_ text: String) -> String {
    let key = text.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    let prefix = ["light","dark","deep"].first(where:key.hasPrefix) ?? ""
    guard let hue = visionHues[String(key.dropFirst(prefix.count))] else { return text }
    let tone = prefix.isEmpty ? "" : (prefix == "light" ? "浅" : "深")
    return tone + hue + "色"
}

/// 「棕白条纹」这类复色的色值若与名称里每种颜色都相差很远，就不可信。
private func isUnrelatedMixedColor(_ name: String, _ hex: String) -> Bool {
    guard name.range(of: "(条纹|格纹|格子|格|相间|拼色)$", options: .regularExpression) != nil else { return false }
    let known = name.compactMap { hue -> String? in
        ColorEngine.presetName(String(hue)).flatMap { ColorEngine.palette[$0] } ?? visionSwatches[String(hue)]
    }
    return known.count > 1 && known.allSatisfy { ColorEngine.ciede2000($0, hex) > 40 }
}

// 保持原下标；缺色时不能借用下一种颜色的色值。旧服务仍直接调用 cleanColor。
private func firstVisionColor(_ names: Any?, _ hexes: Any?) -> (name:String,hex:String)? {
    visionColor(names,hexes).map(pureColor)
}

/// 入库、展示都只留一种颜色，原始色名另存在 `rawColorName`。
private func pureColor(_ color: (name:String,hex:String)) -> (name:String,hex:String) {
    let value = ColorEngine.single(name:color.name,hex:color.hex)
    return (value.name,value.hex ?? color.hex)
}

private func visionColor(_ names: Any?, _ hexes: Any?) -> (name:String,hex:String)? {
    func parts(_ value:Any?) -> [String] {
        if let list = value as? [Any] { return list.map { plainText($0) ?? "" } }
        guard let text = plainText(value) else { return [] }
        return text.components(separatedBy:CharacterSet(charactersIn:"、,，/;；|+")).map {
            $0.trimmingCharacters(in:.whitespacesAndNewlines)
        }
    }
    let labels = parts(names), values = parts(hexes)
    for i in 0..<max(labels.count,values.count) {
        let name = labels.indices.contains(i) ? visionColorName(labels[i]) : ""
        let hex = values.indices.contains(i) ? cleanHex(values[i]) : nil
        let invalid = ["未知","无","null","unknown","无法辨认","不可识别","不确定","无效","none","-"].contains(name.lowercased())
        if labels.count > 1 || values.count > 1 {
            if let preset = ColorEngine.presetName(name), let standard = ColorEngine.palette[preset],
               let hex, ColorEngine.ciede2000(standard, hex) > 30 { return (preset,standard) }
            if invalid || ["彩色","多色","混色"].contains(name) {
                if let color = cleanColor(nil,hex) { return color }
                continue
            }
        }
        if let hex, isUnrelatedMixedColor(name,hex), let color = visionColor(name,nil) { return (name,color.hex) }
        if let color = cleanColor(invalid ? nil : name,hex) { return color }
        guard !invalid, !name.isEmpty else { continue }
        // 仅从明确的配色描述取首色，避免从衣物名或未知值猜色。
        let pattern = #"^(?:多色|多彩|彩色)?[（(]?([深浅淡亮暗]?[黑白灰红黄蓝绿紫橙橘棕褐青粉米])(?=[黑白灰红黄蓝绿紫橙橘棕褐青粉米与相]|色?[（(配与]|格)"#
        if visionSwatches[name] == nil, visionSwatches[String(name.dropLast())] == nil, let match = name.range(of:pattern,options:.regularExpression) {
            let first = String(name[match]).replacingOccurrences(of:#"^(多色|多彩|彩色)?[（(]?"#,with:"",options:.regularExpression)
            if let color = cleanColor(first,nil) { return color }
            if let value = visionSwatches[first] { return (first+"色",value) }
        }
        let hue = name.hasSuffix("色") ? String(name.dropLast()) : name
        let normalized = hue.replacingOccurrences(of:"^[淡明]",with:hue.hasPrefix("淡") ? "浅" : "",options:.regularExpression)
        if let value = visionSwatches[normalized] { return (name,value) }
        let base = String(normalized.drop(while: { "浅深亮暗".contains($0) }))
        if let value = visionSwatches[base] ?? ColorEngine.presetName(base).flatMap({ColorEngine.palette[$0]}) {
            return (name,value)
        }
    }
    return nil
}

/// 色名对应的参考色值，只用于比较颜色远近。
func visionReferenceHex(_ name: String) -> String? {
    ColorEngine.presetName(name).flatMap { ColorEngine.palette[$0] } ?? visionColor(name, nil)?.hex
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
    return pureColor((name, hex))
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
private func boxNumbers(_ value:Any?, localized:Bool) -> [Double]? {
    let rows: [Any]
    if localized, let nested = value as? [[Any]], nested.count == 1 { rows = nested[0] }
    else if let array = value as? [Any] { rows = array }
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
        numbers.append(number)
    }
    return numbers
}

/// 按整份回包确定定位尺度；有任一有效千分框时，小框也按千分处理。
func localizedBoxScale(_ rows:[[String:Any]], defaults:[String:Any]) -> Int {
    for row in rows {
        guard let raw = boxNumbers(row["bbox"] ?? row["bbox_2d"], localized:true),
              raw.contains(where:{ !(0...1).contains($0) }),
              cleanBBox(row,defaults:defaults,localized:true) != nil else { continue }
        return 1000
    }
    return 1
}

func cleanBBox(_ row: [String: Any], defaults: [String: Any], localized: Bool = false, scaleHint:Int = 1000) -> [Double]? {
    if localized, row["bbox"] == nil, let box = row["bbox_2d"] {
        return cleanBBox(["bbox": box], defaults: ["bbox_format": "xyxy", "bbox_scale": scaleHint],localized:true)
    }
    let value = row["bbox"]
    // 无标注数组始终按归一化 xywh 解释，不能从数值猜测像素、千分比或右下角。
    let format = plainText(row["bbox_format"] ?? defaults["bbox_format"])?.lowercased() ?? "xywh"
    guard ["xywh", "xyxy"].contains(format) else { return nil }
    let scale = row["bbox_scale"] ?? defaults["bbox_scale"] ?? 1
    guard let divisor = Double(String(describing: scale)), divisor == 1 || divisor == 1000 else { return nil }
    guard let raw = boxNumbers(value, localized:localized) else { return nil }
    var numbers = raw.map { $0 / (localized && scaleHint == 1 ? 1 : divisor) }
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
