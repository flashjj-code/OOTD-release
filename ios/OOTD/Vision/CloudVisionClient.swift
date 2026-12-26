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

    private static let pieceFormat = """
        仅返回 JSON {"pieces":[{"layers":["层键"],"style_type":"具体中文款式","fit":"版型","color_name":"色名","color_hex":"#rrggbb","bbox":[0.1,0.1,0.3,0.7]}]}。按实物替换所有示例值和坐标，layers 至少填一个英文键。
        layers 只能从以下七个英文键选择：\(layerList)。禁止填入款式、材质或中文。每件独立按款式选层，不能默认外层或照抄所有层。inner 内搭=T恤/衬衫/打底，mid 中层=毛衣/卫衣/针织开衫，outer 外层=大衣/风衣/夹克/羽绒服，bottom 下装=裤/裙，shoes 鞋靴，bag 包，accessory 配饰=帽/围巾/墨镜/腰带/首饰。
        颜色选最接近的：\(colorList)。bbox 以整张输入图左上角为原点，向右为 x 正向，向下为 y 正向，按图宽、高归一化到 0~1，输出 [x,y,w,h]，前两项为左上角，后两项为宽高，绝非右下角坐标。框紧贴整件轮廓，完整包含两侧袖口和下摆，排除相邻衣物，不越界。
        不要解释文字或代码围栏。
        """

    static let single = "只识别最主要的一件服饰，pieces 只放这一件。style_type 必填，用中文写真实款式。" + pieceFormat
    private static let scan = "从左到右、从上到下扫描全图，逐件输出，最多12件。左右鞋为一双，合并成一件并用一个框包住两只鞋。款式用中文。复查下装（裤、裙）、鞋、包和配饰，尤其别漏掉深色衣物。"
    static let multi = scan + pieceFormat
    static let count = "只数实际展示或穿戴的服饰。一双鞋、一双手套、一双袜子、一对耳环等成对物品各算一件，左右合并。同一件的不同颜色、图案和部件不拆开计数。忽略家具、毯子、背景和道具。" + multi
    static let localizedMulti = """
    找出前景展示的每件服饰、鞋包和配饰，忽略背景和边缘仅露局部的杂物。相同款式分开列，成双的鞋算一件。最多12件。
    只返回 JSON 数组，每项必填 style_type（具体中文款式）、color_name（中文颜色）、layer（\(layerList) 选一）、bbox_2d（整图左上为原点，千分坐标 [xmin,ymin,xmax,ymax]，框紧贴整件）。不要解释。
    """

    static let outfit = localizedMulti + " 第一项另填整套的 season（summer、winter 或 spring_autumn）。"
    static let joinQuestion = "只判断以下两处是否是同一件连体衣。"

    static func missingStyles(_ pieces: [RecognizedPiece]) -> String {
        let boxes = pieces.filter { $0.styleType.isEmpty && $0.bbox.count == 4 }.map { piece in
            let b = piece.bbox
            return [b[0], b[1], b[0] + b[2], b[1] + b[3]].map { Int(($0 * 1000).rounded()) }
        }
        return """
        看图辨认指定框里的服饰。坐标为整图左上角起算的千分坐标 [xmin,ymin,xmax,ymax]。
        目标框为 \(boxes)。每个框只回答具体中文款式，原样抄回对应坐标，不确定就略过。
        只输出 JSON，pieces 数组的每项只写 bbox 和 style_type 两个字段。
        """
    }

    static let missingUpper = """
    复查照片中人物腰部以上实际穿着的上装，只报清晰可见的上衣。没有上装或无法确认就返回 {"slots":[]}。
    不猜测被遮挡的衣物，不报下装、连身衣裙、鞋包或配饰。只输出 JSON，slots 数组中每件写
    layer（外套 outer、毛衣或卫衣 mid、衬衫或T恤 inner）、style_type（具体中文款式）、fit、color_name。
    """

    static let missingInner = """
    只检查开衫或外衣里面是否露出独立内搭。须能看出独立衣物的领口、前襟或下摆，不把皮肤、里衬、图案、袖口或背景当内搭。
    没有或不确定只返回 {"slots":[]}。清晰可见才返回一项，写出实际款式和颜色，格式 {"slots":[{"layer":"inner","style_type":"具体中文款式","color_name":"色名"}]}。
    """

    private static let legacyFormat = """
    仅返回 JSON {"pieces":[{"layers":["层键"],"style_type":"具体中文款式","fit":"版型","color_name":"色名","color_hex":"#rrggbb","bbox":[0.1,0.1,0.3,0.7]}]}。按实物替换所有示例值和坐标，layers 至少填一个英文键。
    每件独立按款式选层，不能默认外层或照抄所有层。inner 内搭=T恤/衬衫/打底，mid 中层=毛衣/卫衣/针织开衫，outer 外层=大衣/风衣/夹克/羽绒服，bottom 下装=裤/裙，shoes 鞋靴，bag 包，accessory 配饰=帽/围巾/墨镜/腰带/首饰。
    颜色选最接近的：\(colorList)。bbox 以整张输入图左上角为原点，向右为 x 正向，向下为 y 正向，按图宽、高归一化到 0~1，输出 [x,y,w,h]，前两项为左上角，后两项为宽高，绝非右下角坐标。框紧贴整件轮廓，完整包含两侧袖口和下摆，排除相邻衣物，不越界。
    不要解释文字或代码围栏。
    """

    static let legacySingle = "只识别最主要的一件服饰，pieces 只放这一件。" + legacyFormat
    static let legacyMulti = "从左到右、从上到下扫描全图，逐件输出，最多12件。复查下装（裤、裙）、鞋、包和配饰，尤其别漏掉深色衣物。" + legacyFormat

    static let confirmation = """
    左上角编号0是要找的服饰，其余有编号格子是候选照片。仅判断是否为同一件实物。
    先比较品类、颜色、轮廓，再看领口、门襟、图案、口袋、扣子、裤脚或鞋型等可见细节。
    同款不同件、只有颜色相近、细节不一致、目标不完整、多件不明确、多个可能或无法确定时均返回0。
    仅返回JSON {"match":数字}，确定唯一同一件时填候选编号，否则填0。
    """

    static let look = "只输出服饰 JSON {\"season\":\"summer|winter|spring_autumn\"," +
        "\"slots\":[{\"layer\":\"\",\"style_type\":\"\",\"fit\":\"\",\"color_name\":\"\"}]}。功能层只能用 " +
        layerList + "。颜色只能用 " + colorList +
        "（不确定就选最接近的一个，不要自造颜色名）。款式和版型用中文。"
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
    private let diagnostics = VisionDiagnostics()
    private let batchLimit = BatchLimit()
    private var photoLimit: BatchLimit?

    // 普通结构体复制会共用 diagnostics。每张图独立记录错误，只共享本批请求的冷却时间。
    func forBatchPhoto() -> CloudVisionClient {
        var photo = CloudVisionClient(config: config, session: session)
        photo.photoLimit = batchLimit
        return photo
    }

    var lastFailureStage: VisionFailureStage { diagnostics.stage }

    init(config: VisionConfig, session: URLSession? = nil) {
        self.config = config
        self.session = session ?? CloudVisionClient.defaultSession
    }

    /// 设置页保存后由工厂按同一份设置构造配置，两者不重复推导。
    static func config(settings: LocalSettings, keychain: KeychainStore) -> VisionConfig {
        // BaseURL 只由预设推出：设置里不再存地址，导入备份也不会出现厂商与入口错配。
        guard let preset = VisionProviderPreset.preset(for: settings.visionProvider) else {
            return VisionConfig(enabled: false, provider: settings.visionProvider, baseURL: "", model: "", apiKey: nil)
        }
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

    private static let thinking = "glm-4.1v-thinking-flash"
    private var model: String {
        let name = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty && config.provider == "zhipu" ? VisionProviderPreset.zhipu.model : name
    }

    var usesPresetRouting: Bool {
        let preset = VisionProviderPreset.zhipu
        return config.provider == preset.id && config.baseURL == preset.baseURL && model == preset.model
    }


    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        guard let object = await completion(imageData: imageData,
                                            prompt: usesPresetRouting ? VisionPrompt.single : VisionPrompt.legacySingle,
                                            timeout: 25) else { return nil }
        let result = sanitizeGarment(object, keepPartial: usesPresetRouting)
        if result == nil { diagnostics.stage = .validation }
        return result
    }

    /// 只供默认智谱入库复核件数。使用已有整图提示，不替换或复用单件草稿。
    func wardrobePieceCount(_ data: Data) async -> Int? {
        await wardrobeCount(data)?.number
    }

    func wardrobeCount(_ data: Data, thinking: Bool = false) async -> (number: Int, categories: Set<String>)? {
        guard usesPresetRouting, !Task.isCancelled,
              let object = await completion(imageData: data, prompt: thinking ? VisionPrompt.localizedMulti : VisionPrompt.count,
                                            timeout: 25, thinking: thinking),
              !Task.isCancelled, let answer = WardrobeCount.inspect(object),
              !thinking || !answer.categories.isEmpty else { return nil }
        switch answer.result {
        case .single: return (1, answer.categories)
        case .multiple(let count): return (count, answer.categories)
        }
    }

    /// 只接收已确认且已裁切的编号拼图，不允许模型改变原框数量或次序。
    func recognizeConfirmedGroup(_ image: Data, count: Int, deadline: ContinuousClock.Instant? = nil) async -> [RecognizedGarment?]? {
        guard usesPresetRouting, (1...4).contains(count), !Task.isCancelled else { return nil }
        let prompt = """
        图片是已确认的\(count)个独立裁图，黑条白字为编号1至\(count)，从左到右、从上到下排列。
        每格仅识别主体服饰，同款也分别输出，不能拆合或新增。只返回 JSON：
        {"pieces":[{"index":1,"style_type":"具体中文款式","layers":["层键"],"color_name":"中文色名","color_hex":"#rrggbb"}]}
        层键只选 outer、mid、inner、bottom、shoes、bag、accessory。不确定的编号留空。
        """
        guard let object = await completion(imageData: image, prompt: prompt, timeout: 25, deadline:deadline),
              !visionGarmentRows([object], unfiltered:true).isEmpty, !Task.isCancelled else { return nil }
        return confirmedGarments(Self.deduplicated(object,localized:false), count: count)
    }

    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        guard let primary = await initialMulti(imageData) else { return nil }
        return await completeMulti(primary, imageData: imageData)
    }

    func initialMulti(_ imageData: Data) async -> [RecognizedPiece]? {
        await pieces(imageData, localized: usesPresetRouting, firstPass: true)
    }

    func completeMulti(_ primary: [RecognizedPiece], imageData: Data,
                       deadline: ContinuousClock.Instant? = nil) async -> [RecognizedPiece]? {
        guard usesPresetRouting else { return primary }
        let missingRows = primary.contains { $0.sourceCount > primary.count }
        let canAskByBox = primary.contains { $0.styleType.isEmpty && $0.bbox.count == 4 }
        // 空数组仅表示首问已收到成功响应，但没有可用行。整图重问与按框补问互斥。
        if primary.isEmpty || missingRows || (!canAskByBox && primary.count > 1 && primary.allSatisfy({ $0.styleType.isEmpty })) {
            let retry = await pieces(imageData, localized: true, deadline: deadline)
            guard !Task.isCancelled else { return nil }
            guard let retry else { return primary.isEmpty ? nil : primary }
            // 先比较有款式的件数，再比较可补填的总件数。同分保留首问，整份取舍。
            func completeness(_ rows: [RecognizedPiece]) -> (Int, Int) {
                (rows.filter { !$0.styleType.isEmpty }.count, rows.count)
            }
            // 同分时，仅在重问给出了完整定位且解决了首问残缺时换用它。
            let completeRetry = retry.allSatisfy { $0.sourceCount == retry.count && $0.bbox.count == 4 }
            let retryScore = completeness(retry)
            let originalScore = completeness(primary)
            let resolvedDamage = missingRows && completeRetry && retryScore == originalScore
            guard retryScore > originalScore || resolvedDamage else { return primary }
            let originalCount = primary.first?.sourceCount ?? primary.count
            guard retry.count < originalCount else { return retry }
            return retry.map { piece in
                var result = piece
                result.sourceCount = max(piece.sourceCount, originalCount)
                return result
            }
        }
        guard canAskByBox else { return primary }
        let answer = await completion(imageData: imageData, prompt: VisionPrompt.missingStyles(primary),
                                      timeout: 25, thinking: true, deadline: deadline)
        guard !Task.isCancelled else { return nil }
        guard let answer else { return primary }
        return fillingMissingStyles(primary, from: answer)
    }

    func recognizePhotoDelete(imageData: Data) async -> [RecognizedPiece]? {
        await pieces(imageData, localized: false)?.map { piece in
            var copy = piece
            copy.needsLayerConfirmation = false
            if usesPresetRouting { copy.photoDisplayStyle = localizedStyle(piece.styleType) }
            return copy
        }
    }

    private func pieces(_ imageData: Data, localized: Bool, firstPass: Bool = false,
                        deadline: ContinuousClock.Instant? = nil) async -> [RecognizedPiece]? {
        guard let object = await completion(imageData: imageData,
                                            prompt: localized ? VisionPrompt.localizedMulti : (usesPresetRouting ? VisionPrompt.multi : VisionPrompt.legacyMulti),
                                            timeout: 25, thinking: localized, deadline: deadline,
                                            allowMalformed: localized && firstPass) else { return nil }
        if let result = sanitizePieces(object, keepPartial: usesPresetRouting, photoDelete: !localized) {
            return result
        }
        diagnostics.stage = localized && object.isEmpty ? .parse : .validation
        return localized && firstPass ? [] : nil
    }

    func confirmPhoto(jpeg: Data, ids: [String], deadline: ContinuousClock.Instant? = nil) async -> String? {
        guard usesPresetRouting, !Task.isCancelled, (1...3).contains(ids.count),
              Set(ids).count == ids.count,
              let object = await completion(imageData: jpeg, prompt: VisionPrompt.confirmation,
                                            timeout: 25, thinking: true, confirming: true, deadline: deadline),
              !Task.isCancelled, let index = object["match"] as? Int, (1...ids.count).contains(index)
        else { return nil }
        return ids[index - 1]
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        guard usesPresetRouting else { return await initialLook(imageData) }
        return await presetLook(imageData)
    }

    /// 每个阶段发布独立快照。到期直接返回最后可用快照，不等待被取消的网络任务。
    func presetLook(_ data:Data, budget:Duration = .seconds(90)) async -> RecognizedLook? {
        guard usesPresetRouting, !Task.isCancelled else { return nil }
        let end = ContinuousClock.now.advanced(by:budget)
        let (stream, updates) = AsyncStream<RecognizedLook>.makeStream()
        let timer = Task {
            try? await Task.sleep(until:end, clock:.continuous)
            if !Task.isCancelled { updates.finish() }
        }
        let worker = Task {
            defer { updates.finish() }
            await analyzeOutfit(data, end:end) { look in
                if !Task.isCancelled, ContinuousClock.now < end { updates.yield(look) }
            }
        }
        defer { timer.cancel(); worker.cancel(); updates.finish() }
        var latest: RecognizedLook?
        for await value in stream { latest = value }
        return Task.isCancelled ? nil : latest
    }

    private func analyzeOutfit(_ data:Data, end:ContinuousClock.Instant,
                               publish:(RecognizedLook)->Void) async {
        var draft: OutfitDraft?
        for attempt in 0...1 {
            guard !Task.isCancelled, ContinuousClock.now < end else { return }
            let raw = await completion(imageData:data,prompt:VisionPrompt.outfit,timeout:25,
                                       thinking:true,deadline:end,allowMalformed:true)
            if let raw {
                draft = OutfitDraft(raw)
                if draft == nil, raw.isEmpty, attempt == 0 { continue }
                break
            }
            if lastFailureStage != .timeout { break }
        }
        if var primary = draft {
            primary.look.missingUpper = primary.look.needsUpperCheck
            publish(primary.look)
            if primary.look.sourceCount > primary.look.slots.count || primary.look.missingUpper {
                // 与多件同样只重问一遍全图。只追加有不重叠位置的新件。
                if let raw = await completion(imageData:data,prompt:VisionPrompt.outfit,timeout:25,thinking:true,deadline:end),
                   let other = OutfitDraft(raw) { primary.appendMissing(other) }
                publish(primary.look)
            }
            draft = primary
        } else {
            guard !Task.isCancelled, ContinuousClock.now < end,
                  var fallback = await initialLook(data,deadline:end) else { return }
            var partial = OutfitDraft(fallback)
            publish(partial.look)
            if let completed = await completeLook(fallback,imageData:data,deadline:end) {
                fallback = completed
                partial = OutfitDraft(fallback)
                publish(partial.look)
            }
            draft = partial
        }
        guard var result = draft, !Task.isCancelled, ContinuousClock.now < end else { return }
        if !result.missing.isEmpty {
            let targets = result.missing.map { i in
                "\(i+1) \(result.look.slots[i].layer) \(result.colors[i]) \(result.location(i))"
            }
            let prompt = """
            只核对下列服饰的具体品类。每项依次为原编号、层、色、整图千分位置[xmin,ymin,xmax,ymax]：\(targets)。
            不确定的略过，不得改编号。仅输出 JSON {"pieces":[{"index":原编号,"style_type":"具体中文品类"}]}。
            """
            if let answer = await completion(imageData:data,prompt:prompt,timeout:25,thinking:true,deadline:end) {
                result.fill(answer)
                publish(result.look)
            }
        }
        if let pair = result.joinCandidate, !Task.isCancelled, ContinuousClock.now < end {
            let prompt = VisionPrompt.joinQuestion + """
            整图千分坐标[xmin,ymin,xmax,ymax]：上身\(result.location(pair.top))，裤装\(result.location(pair.bottom))。
            仅在有清楚连续的连体结构时回答 {"same":true}。同色、遮挡或腰部上下分件均不能证明连体，不确定回答 {"same":false}。
            """
            if let answer = await completion(imageData:data,prompt:prompt,timeout:25,thinking:true,deadline:end),
               let raw = answer["decision"] as? String {
                result.join(pair,answer:raw)
                publish(result.look)
            }
        }
    }

    func initialLook(_ imageData: Data, deadline: ContinuousClock.Instant? = nil) async -> RecognizedLook? {
        guard let object = await completion(imageData: imageData,
                                            prompt: VisionPrompt.look,
                                            timeout: 25, deadline:deadline) else { return nil }
        guard var result = sanitizeLook(object, keepPartial: usesPresetRouting) else {
            diagnostics.stage = .validation
            return nil
        }
        if usesPresetRouting {
            result.missingUpper = result.needsUpperCheck || result.needsInnerCheck
            // 全身照只报出下半身时，补问上衣也无法排除配饰漏报。
            let hasShoes = result.slots.contains { $0.layer == "shoes" }
            let hasBottom = result.slots.contains { $0.layer == "bottom" }
            result.incompleteOutfit = (result.needsUpperCheck && hasShoes) ||
                (hasBottom && !hasShoes && result.slots.contains { $0.colorName.isEmpty || $0.styleType.isEmpty })
        }
        return result
    }

    func completeLook(_ primary: RecognizedLook, imageData: Data,
                      deadline: ContinuousClock.Instant? = nil) async -> RecognizedLook? {
        guard usesPresetRouting, primary.missingUpper else { return primary }
        let prompt = primary.needsUpperCheck ? VisionPrompt.missingUpper : VisionPrompt.missingInner
        let answer = await completion(imageData: imageData, prompt: prompt,
                                      timeout: 25, deadline: deadline)
        guard !Task.isCancelled else { return nil }
        var result = primary
        if primary.needsUpperCheck {
            result.addUpperSlots(answer.flatMap(sanitizeLook))
        } else {
            result.addInnerSlot(answer.flatMap(sanitizeLook))
        }
        return result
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

    private func completion(imageData: Data, prompt: String, timeout: TimeInterval,
                            thinking: Bool = false, confirming: Bool = false,
                            deadline: ContinuousClock.Instant? = nil, allowMalformed: Bool = false) async -> [String: Any]? {
        guard !Task.isCancelled, config.enabled, let key = apiKey, !model.isEmpty,
              let url = rootURL()?.appendingPathComponent("chat/completions") else { diagnostics.stage = .network; return nil }
        guard let jpeg = confirming ? imageData : VisionImage.jpegData(imageData), !jpeg.isEmpty else { diagnostics.stage = .parse; return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let image: [String: Any] = [
            "type": "image_url",
            "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()],
        ]
        let text: [String: Any] = ["type": "text", "text": prompt]
        let message: [String: Any] = ["role": "user", "content": thinking ? [image, text] : [text, image]]
        var body: [String: Any] = ["model": thinking ? Self.thinking : model, "messages": [message]]
        if usesPresetRouting && (prompt == VisionPrompt.localizedMulti || prompt == VisionPrompt.outfit || prompt == VisionPrompt.missingInner) {
            body["temperature"] = 0.1
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = payload
        do {
            try Task.checkCancellation()
            if let deadline {
                let remaining = ContinuousClock.now.duration(to: deadline).components
                let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
                guard seconds > 0 else { return nil }
                if !confirming { request.timeoutInterval = min(timeout, seconds) }
            }
            try await photoLimit?.wait()
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, http.statusCode == 429 {
                await photoLimit?.pause(http.value(forHTTPHeaderField: "Retry-After"))
            }
            guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { diagnostics.stage = .network; return nil }
            if confirming { return Self.confirmationObject(data, key: key) }
            if usesPresetRouting, prompt.hasPrefix(VisionPrompt.joinQuestion) {
                guard let envelope = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                      let choices = envelope["choices"] as? [[String:Any]], choices.count == 1,
                      choices[0]["finish_reason"] as? String == "stop",
                      let message = choices[0]["message"] as? [String:Any],
                      let answer = message["content"] as? String, !answer.contains(key) else { return nil }
                return ["decision":answer]
            }
            let look = prompt == VisionPrompt.outfit || prompt == VisionPrompt.look || prompt == VisionPrompt.missingUpper || prompt == VisionPrompt.missingInner
            guard let object = CloudVisionClient.object(from: data, apiKey: key, single: prompt == VisionPrompt.single, legacy: !usesPresetRouting, look: look, localized: prompt == VisionPrompt.localizedMulti || prompt == VisionPrompt.outfit, allowMalformed: allowMalformed) else { diagnostics.stage = .parse; return nil }
            return object
        } catch let error as URLError {
            diagnostics.stage = error.code == .timedOut ? .timeout : .network
            return nil
        } catch { diagnostics.stage = .network; return nil }
    }

    // 确认不使用宽松服饰解析，拒绝重复键、多解、布尔值、解释文字和截断响应。
    private static func confirmationObject(_ data: Data, key: String) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["model"] as? String == thinking,
              let choices = root["choices"] as? [[String: Any]], choices.count == 1,
              choices[0]["finish_reason"] as? String == "stop",
              let message = choices[0]["message"] as? [String: Any],
              var text = message["content"] as? String, !text.contains(key) else { return nil }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("<|begin_of_box|>", "<|end_of_box|>"), ("```json", "```"), ("```", "```")] {
            if text.hasPrefix(open), text.hasSuffix(close), text.count >= open.count + close.count {
                text = String(text.dropFirst(open.count).dropLast(close.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard text.range(of: #"^\{\s*"match"\s*:\s*[1-3]\s*\}$"#, options: .regularExpression) != nil else { return nil }
        return decodeObject(text)
    }

    /// 取 `choices[0].message.content` 里的 JSON；密钥一旦出现在回包里就整单丢弃。
    private static func object(from data: Data, apiKey: String, single: Bool, legacy: Bool, look: Bool, localized: Bool,
                               allowMalformed: Bool) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let raw = message["content"] as? String else { return allowMalformed ? [:] : nil }
        guard !raw.contains(apiKey) else { return nil }
        let parsed: [String:Any]?
        if localized && look, let root = parseModelObject(raw,look:true,localized:true), root["slots"] != nil {
            parsed = deduplicated(root,localized:true)
        } else {
            parsed = localized ? parseLocalizedPieces(raw) : parseModelObject(raw, legacy:legacy,look:look)
        }
        guard let object = parsed ?? (single ? recoverSingleFields(raw) : nil)
        else { return allowMalformed ? [:] : nil }
        guard let encoded = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: encoded, encoding: .utf8),
              !text.contains(apiKey) else { return nil }
        return look && !legacy && !localized ? deduplicated(object,localized:false) : object
    }

    static func parseLocalizedPieces(_ text: String) -> [String: Any]? {
        localizedObject(text).map { deduplicated($0,localized:true) }
    }

    /// 在截断前处理完整周期；无框不能仅凭两件同名判断重复。
    static func deduplicated(_ object:[String:Any], localized:Bool) -> [String:Any] {
        let rows = visionGarmentRows([object],unfiltered:true)
        guard rows.count >= 2 else { return object }
        let scale = localized ? localizedBoxScale(rows,defaults:object) : 1000
        let boxes = rows.map { cleanBBox($0,defaults:object,localized:localized,scaleHint:scale) }
        let extra = max(0,(object[visionSourceHint] as? Int ?? rows.count) - rows.count)
        func keeping(_ kept:[[String:Any]]) -> [String:Any] {
            var output = object
            let garments = kept.filter { row in
                guard let season = row["season"] as? String, seasons.contains(season),
                      !hasVisionFields(row,look:true), row["layers"] == nil else { return true }
                if output["season"] == nil { output["season"] = season }
                return false
            }
            output[visionCollectionKey(object) ?? "pieces"] = garments
            output[visionSourceHint] = garments.count + extra
            return output
        }
        let fields = rows.map { $0.filter { $0.key != "bbox" && $0.key != "bbox_2d" } as NSDictionary }
        if rows.count >= 4 {
            for size in 2...min(50,rows.count/2) {
                let exact = rows.count.isMultiple(of:size) &&
                    rows.prefix(size).allSatisfy { $0["style_type"] != nil || $0["season"] != nil } &&
                    rows.prefix(size).contains { ($0 as NSDictionary) != (rows[0] as NSDictionary) } &&
                    (size..<rows.count).allSatisfy { (rows[$0] as NSDictionary) == (rows[$0 % size] as NSDictionary) }
                let positioned = boxes.allSatisfy { $0 != nil } &&
                    boxes.prefix(size).contains { !visionBoxesMatch($0 ?? [],boxes[0] ?? []) } &&
                    (size..<rows.count).allSatisfy {
                        fields[$0] == fields[$0 % size] &&
                            visionBoxesMatch(boxes[$0] ?? [],boxes[$0 % size] ?? [],minimumIoU:0.8)
                    }
                if exact || positioned {
                    let end = rows.count - rows.count % size
                    return keeping(Array(rows[(end-size)..<end]))
                }
            }
        }
        let identity = rows.map { row in
            row.filter { ["style_type","layers","color_name","color_hex","index","season"].contains($0.key) } as NSDictionary
        }
        var kept = [Int]()
        for i in rows.indices {
            let row = rows[i]
            if let box = boxes[i], let style = row["style_type"] as? String, !style.isEmpty,
               let color = row["color_name"] as? String, !color.isEmpty, row["layers"] != nil,
               kept.contains(where: { j in
                   identity[j] == identity[i] && visionBoxesMatch(box,boxes[j] ?? [],minimumIoU:0.8)
               }) { continue }
            kept.append(i)
        }
        return kept.count == rows.count ? object : keeping(kept.map { rows[$0] })
    }

    /// 只在默认多件入口接收紧凑数组。字段齐全且四个坐标有效才能确定列的含义。
    private static func localizedObject(_ text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rows = decodeArray(trimmed) as? [[Any]], !rows.isEmpty {
            let pieces = rows.compactMap { row -> [String: Any]? in
                guard row.count == 7, let name = row[4] as? String, let color = row[5] as? String,
                      let layer = row[6] as? String, EngineLayers.all.contains(layer) else { return nil }
                let piece: [String: Any] = ["style_type": name, "color_name": color,
                                            "layer": layer, "bbox_2d": Array(row.prefix(4))]
                return cleanBBox(piece, defaults: [:], localized: true) == nil ? nil : piece
            }
            if !pieces.isEmpty { return ["pieces": pieces, visionSourceHint: rows.count] }
        }

        let parsed = parseModelObject(trimmed, look: false, localized: true)
        // 包装损坏时只抢救自成完整 JSON 的单件，不从残缺字段猜款式或拼接两次响应。
        if let parsed, sanitizePieces(parsed) != nil { return parsed }
        let pattern = #"\{[^{}]*\}"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return parsed }
        let fragments = expression.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))
        let rows = fragments.compactMap { match -> [String: Any]? in
            guard let range = Range(match.range, in: trimmed),
                  let object = decodeObject(String(trimmed[range])),
                  visionCollectionKey(object) == nil, sanitizePieces(object) != nil else { return nil }
            return object
        }
        guard !rows.isEmpty else { return parsed }
        return ["pieces": rows, visionSourceHint: rows.count + 1]
    }

    /// 兼容代码围栏、中文标点、解释文本、数组根和多个 JSON 块。
    /// 解析只返回候选对象，白名单与必填校验仍由 VisionService 统一执行。
    static func recoverSingleFields(_ text: String) -> [String: Any]? {
        // 单件不依赖定位。只舍弃末尾损坏的数值数组，要求前面字段组成完整的单件记录。
        guard let tail = text.range(of: #",\s*"bbox"\s*:\s*\[[0-9.,\s+eE}\-]*\]"#, options: .regularExpression),
              let start = text[..<tail.lowerBound].firstIndex(of: "{") else { return nil }
        let prefix = String(text[start..<tail.lowerBound])
        for end in ["}]}", "}"] {
            if let row = decodeObject(prefix + end), sanitizeGarment(row) != nil { return row }
        }
        return nil
    }

    static func parseModelObject(_ text: String, legacy: Bool = false, look: Bool = true, localized: Bool = false) -> [String: Any]? {
        if let object = parseModelObjectRaw(text, legacy: legacy, look: look, localized: localized) { return object }
        let repaired = text
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‘", with: "\"")
            .replacingOccurrences(of: "’", with: "\"")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
        return parseModelObjectRaw(repaired, legacy: legacy, look: look, localized: localized)
    }

    // 解码器会覆盖同名键。对每个衣物对象独立计数，不把规范键和不同别名相加。
    private static func extraStyleRows(_ text: String, duplicateKeys: inout Bool) -> Int {
        struct Scope {
            let active: Bool
            let array: Bool
            var key = ""
            var counts = [String: Int]()
            var keys = Set<String>()
            var containsCollection = false
        }
        let pattern = #""(?:\\.|[^"\\])*"\s*(:?)|[{}\[\]]"#
        guard let scanner = try? NSRegularExpression(pattern: pattern) else { return 0 }
        let ns = text as NSString
        var stack = [Scope]()
        var extra = 0
        let collections = ["pieces", "slots", "data", "results"]
        for token in scanner.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let value = ns.substring(with: token.range)
            switch value {
            case "{", "[":
                var active = stack.isEmpty
                if let parent = stack.last, parent.active {
                    let collection = collections.contains(parent.key)
                    active = parent.array || collection || ["item", "garment"].contains(parent.key)
                    if collection { stack[stack.count - 1].containsCollection = true }
                }
                stack.append(Scope(active: active, array: value == "["))
            case "}", "]":
                if let scope = stack.popLast(), !scope.containsCollection {
                    extra += (scope.counts.values.max() ?? 1) - 1
                }
            default:
                guard token.range(at: 1).length == 1, let i = stack.indices.last, stack[i].active,
                      let key = try? JSONDecoder().decode(String.self, from: Data(value.dropLast().utf8)) else { continue }
                if !stack[i].keys.insert(key).inserted { duplicateKeys = true }
                stack[i].key = visionCanonicalKey(key)
                if stack[i].key == "style_type" { stack[i].counts[key, default: 0] += 1 }
            }
        }
        return extra
    }

    private static func mergeGarments(_ blocks: [String], look: Bool, localized: Bool) -> [String: Any]? {
        var rows = [[String: Any]]()
        var seen = Set<Data>()
        var standaloneBoxes = [[NSNumber]]()
        var acceptedBlocks = 0
        var total = 0
        var season: Any?
        var isLook = false
        var first: [String: Any]?
        for block in blocks {
            var duplicateKeys = false
            let extra = extraStyleRows(block, duplicateKeys: &duplicateKeys)
            let object = decodeObject(block)
            let array = decodeArray(block)
            guard object != nil || array != nil else {
                total += 1 + extra
                continue
            }
            // 独立坐标可能来自缺少左花括号的衣物，收齐有效行后再逐个匹配。
            if localized, let array, !array.isEmpty {
                let boxes = (array as? [[NSNumber]]) ?? (array as? [NSNumber]).map { [$0] }
                if let boxes, boxes.allSatisfy({ $0.count == 4 }) {
                    standaloneBoxes.append(contentsOf: boxes)
                    continue
                }
            }
            let root = object ?? ["pieces": array ?? []]
            let collection = visionCollectionKey(root)
            let expanded = visionGarmentRows([root], unfiltered: true)
            // 整身槽位没有定位要求。只折叠整份完整回包，不能合并同一套里的同款。
            let outfit = look && collection == "slots"
            if collection != nil, extra == 0, !expanded.isEmpty,
               outfit ? (!duplicateKeys && completeVisionOutfit(root, rows: expanded))
                      : expanded.allSatisfy({ cleanBBox($0, defaults: root, localized: localized) != nil }),
               let key = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
               !seen.insert(key).inserted { continue }
            guard collection == "slots" || expanded.contains(where: { hasVisionFields($0, look: false) || $0["layers"] != nil }) else {
                // 过滤前的空衣物行也占原始件数；纯说明对象不占。
                if extra > 0 || collection != nil || expanded.contains(where: { $0["style_type"] != nil }) {
                    total += expanded.count + extra
                }
                continue
            }
            acceptedBlocks += 1
            if first == nil { first = root }
            total += expanded.count + extra
            rows.append(contentsOf: expanded)
            season = season ?? root["season"] ?? root["季节"]
            isLook = isLook || collection == "slots"
        }
        guard var output = first else { return nil }
        if acceptedBlocks > 1 {
            output = [isLook ? "slots" : "pieces": rows]
            output["season"] = season
        }
        if !standaloneBoxes.isEmpty {
            var available = rows.compactMap { cleanBBox($0, defaults: output, localized: true) }
            for coordinates in standaloneBoxes {
                if let box = cleanBBox(["bbox_2d": coordinates], defaults: [:], localized: true),
                   let match = available.firstIndex(of: box) {
                    available.remove(at: match)
                } else {
                    total += 1
                }
            }
        }
        output[visionSourceHint] = total
        return output
    }

    private static func parseModelObjectRaw(_ text: String, legacy: Bool, look: Bool, localized: Bool) -> [String: Any]? {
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
        if legacy, let object = decodeObject(trimmed) { return object }
        // 优先完整容器，避免重复收集其中的单件。说明行不能抢占后面的识别结果。
        let blocks = jsonBlocks(trimmed, includeArrays: true, keepUnfinished: !legacy).map { block -> String in
            guard !legacy, block.first == "{", block.last == "}" else { return block }
            let inner = String(block.dropFirst().dropLast()).trimmingCharacters(in:.whitespacesAndNewlines)
            return inner.first == "{" && decodeObject(inner) != nil ? inner : block
        }
        if !legacy {
            if let merged = mergeGarments(blocks, look: look, localized: localized) { return merged }
            if let object = decodeObject(trimmed) { return object }
            let fragments = jsonBlocks(trimmed, includeArrays: false, keepUnfinished: true)
            if var merged = mergeGarments(fragments, look: look, localized: localized) {
                // 数组内缺少左花括号时，款式和框都在完整对象之外，只补计一次。
                if localized, !fragments.contains("") {
                    var remainder = trimmed[...]
                    var outside = ""
                    for fragment in fragments {
                        guard let range = remainder.range(of: fragment) else { continue }
                        outside += remainder[..<range.lowerBound]
                        remainder = remainder[range.upperBound...]
                    }
                    outside += remainder
                    if outside.range(of: #""(style_type|bbox_2d)"\s*:"#, options: .regularExpression) != nil {
                        merged[visionSourceHint] = (merged[visionSourceHint] as? Int ?? 0) + 1
                    }
                }
                return merged
            }
            return fragments.compactMap(decodeObject).first
        }
        for block in blocks {
            if let array = decodeArray(block) {
                let rows = visionGarmentRows(array, legacy: legacy)
                if !rows.isEmpty { return ["pieces": rows] }
            } else if let object = decodeObject(block) {
                if object["kind"] != nil || object["slots"] != nil || !visionGarmentRows([object], legacy: legacy).isEmpty {
                    return object
                }
            }
        }

        // 前文方括号未闭合或数组尾部截断时，只取完整对象，按原序合并。
        let objects = jsonBlocks(trimmed, includeArrays: false).compactMap(decodeObject)
        let rows = visionGarmentRows(objects, legacy: true)
        if !rows.isEmpty { return ["pieces": rows] }
        return objects.first
    }

    private static func jsonBlocks(_ text: String, includeArrays: Bool, keepUnfinished: Bool = false) -> [String] {
        var blocks = [String]()
        var start: String.Index?
        var depth = 0
        var inString = false
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
                continue
            }
            if character == "\"" && depth > 0 { inString = true; continue }
            if character == "{" || (includeArrays && character == "[") {
                if depth == 0 { start = index }
                depth += 1
            } else if character == "}" || (includeArrays && character == "]") {
                guard depth > 0 else { continue }
                depth -= 1
                if depth == 0, let start {
                    blocks.append(String(text[start...index]))
                }
            }
        }
        if keepUnfinished && depth > 0 { blocks.append("") }
        return blocks
    }

    private static func decodeArray(_ text: String) -> [Any]? {
        guard text.first == "[", text.last == "]", let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return value as? [Any]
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

private final class VisionDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var value: VisionFailureStage = .unknown
    var stage: VisionFailureStage { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
}

private actor BatchLimit {
    private var until = ContinuousClock.now

    func pause(_ retryAfter: String?) {
        let seconds = max(1, min(60, Int(retryAfter ?? "") ?? 2))
        until = max(until, ContinuousClock.now.advanced(by: .seconds(seconds)))
    }

    func wait() async throws {
        while ContinuousClock.now < until { try await Task.sleep(until: until, clock: .continuous) }
        try Task.checkCancellation()
    }
}
