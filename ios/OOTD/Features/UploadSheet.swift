import SwiftUI
import PhotosUI
import AVFoundation
import UIKit

private struct Camera: UIViewControllerRepresentable {
    let receive: (UIImage?) -> Void
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let receive: (UIImage?) -> Void
        init(_ receive: @escaping (UIImage?) -> Void) { self.receive = receive }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { receive(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            receive(info[.originalImage] as? UIImage)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(receive) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
}

/// 本地入库流水线：拍照/相册 → 方向归正三档 JPEG → 公网或本机识图 → 表单 → 落本地库 + 抠图队列。
@MainActor
final class Ingest: ObservableObject {
    struct Draft: Identifiable {
        let id: String
        var prepared: PreparedPhoto
        var position = 0
        var enabled = true
        var item = Garment.blank
        var pieces = [Garment]()
        var slots = [Garment]()
        var season: String
        var recognitionFailed = false
        var possibleOmissions = false
        var usesPresetRouting = false
    }

    /// 识图未开启时的提示：**不算识别失败**，直接进手动表单、不弹窗（B9 第 6 点）。
    static var manualHint: String { IngestFlowRules.manualHint }

    let store: LocalStore
    let media: MediaStore
    let keychain: KeychainStore
    let settingsProvider: @MainActor () -> LocalSettings
    var onSaved: (@MainActor (Int, Bool) -> Void)?
    /// 显式改去向时的 toast（例如灵感页点「拆多件」→「将存进衣橱」）。
    var onToast: (@MainActor (String) -> Void)?
    /// 本机「无人物的多件平铺」检测器：nil = 未启用（不做提示，只保留手动拆多件出口）。
    var multiFlatDetector: LocalMultiFlatDetector?

    @Published private(set) var wardrobeImport: WardrobeImport?
    @Published var preparing = false
    @Published var saving = false
    @Published var mode = ""
    @Published var drafts = [Draft]()
    @Published var image: UIImage?
    /// 单张表单的图框：图没到时先按这个宽高比占位，读不到文件头按正方形。
    @Published private(set) var previewRatio: CGFloat = 1
    @Published private(set) var previewFailed = false
    @Published var notice = ""
    @Published var failures = 0
    @Published private(set) var prepareFailures = 0
    @Published private(set) var recognitionFailures = 0
    /// 识别失败态：识图服务存在，但请求失败/超时，或 `classify == .unknown`、`recognizeLook == nil`。
    @Published var recognitionFailed = false
    /// 头部文案：失败时为 `识别失败`，识图未开启时为提示语（非失败态，不弹窗）。
    @Published var recognitionProblem = ""
    @Published var recognitionAttempts = 0
    @Published private(set) var splitRecognitionFailed = false
    /// 页面锁定的去向（灵感库 / 衣橱），由 `begin(destination:)` 设置。
    @Published private(set) var destination: IngestDestination = .wardrobe
    /// 打开拆多件时记下的来源形态；关掉开关时回到它。
    @Published private(set) var splitOrigin: SplitOrigin?
    /// 本机提示条（灵感页入库时判断「像是多件平铺」）。
    @Published var splitHint = false

    /// 换形态时保留的完整原稿快照（复审 ①）：保存成功或明确丢弃前都不丢，
    /// 关掉拆多件直接还原它，不重新识别，也不覆盖用户改过的季节/槽位/裁切框。
    /// 识别失败过的形态由 `IngestFlowRules.toggleSplit` 决定作废，避免还原脏数据。
    private var workspace = SplitWorkspace<Draft>()

    private(set) var prepared = [PreparedPhoto]()

    /// 测试注入：生产默认走 VisionFactory；单测用 mock 覆盖云端识图结果。
    var serviceOverride: VisionService?

    /// 保存去哪：拆多件（multi）一定进衣橱，其余跟随页面去向。
    var savesToWardrobe: Bool { destination.savesToWardrobe(mode: mode) }

    /// 测试取首张待处理图的只读入口。
    func firstPreparedPhoto() -> PreparedPhoto? {
        prepared.first
    }

    private var recognitionTask: Task<Void, Never>?
    private var session = UUID()

    func launchRecognition(_ operation: @escaping @MainActor () async -> Void) {
        guard !preparing else { return }
        recognitionTask?.cancel()
        recognitionTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    private func useBatch(_ service: VisionService) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ["batch-upload","batch-bounds"].contains(AcceptanceFixture.scenario ?? "") { return true }
        #endif
        return serviceOverride == nil && (service as? CloudVisionClient)?.usesPresetRouting == true
    }

    private func makeService() -> VisionService? {
        serviceOverride ?? VisionFactory.make(settings: settingsProvider(), keychain: keychain)
    }

    init(store: LocalStore,
         media: MediaStore,
         keychain: KeychainStore,
         settings: @escaping @MainActor () -> LocalSettings) {
        self.store = store
        self.media = media
        self.keychain = keychain
        self.settingsProvider = settings
    }

    var missingFields: String? {
        let fields: [Garment]
        if mode == "look" || mode == "multi" {
            fields = drafts.filter(\.enabled).flatMap { mode == "look" ? $0.slots : $0.pieces }
        } else {
            fields = drafts.filter {
                $0.enabled && $0.usesPresetRouting && !$0.recognitionFailed && $0.item.localKey != nil
            }.map(\.item)
        }
        var names = [String]()
        if fields.contains(where: { !Garment.filled($0.style_type) }) { names.append("款式") }
        if fields.contains(where: { !Garment.filled($0.layer) && ($0.layers ?? []).isEmpty }) { names.append("功能层") }
        if fields.contains(where: { !Garment.filled($0.color_name) }) { names.append("颜色") }
        var messages = names.isEmpty ? [] : ["请补填" + names.joined(separator: "、")]
        if drafts.contains(where: { $0.enabled && $0.possibleOmissions }) { messages.append("可能有漏件") }
        return messages.isEmpty ? nil : messages.joined(separator: "，")
    }

    var canSave: Bool {
        guard !preparing, !saving, !drafts.isEmpty else { return false }
        let rows = drafts.filter(\.enabled)
        guard !rows.isEmpty else { return false }
        switch mode {
        case "look":
            return rows.allSatisfy { !$0.slots.isEmpty && $0.slots.allSatisfy(\.valid) }
        case "multi":
            return rows.allSatisfy { row in
                (1...12).contains(row.pieces.count) && row.pieces.allSatisfy { $0.valid && $0.bbox?.count == 4 }
            }
        default:
            return rows.allSatisfy(\.item.valid)
        }
    }

    /// 新一次入库：清掉上一次的草稿与状态，并锁定本次去向（加号菜单打开 sheet 前调用）。
    func begin(destination: IngestDestination) {
        reset()
        self.destination = destination
    }

    // MARK: - 入口

    /// 选图/拍照之后：按页面去向走识别，不再用 classify 决定去向。
    func prepare(_ picks: [PhotosPickerItem], camera: UIImage?, fixtureImages: [Data] = []) async {
        guard !preparing, drafts.isEmpty else { return }
        let current = session
        preparing = true
        notice = ""
        failures = 0
        prepareFailures = 0
        recognitionFailures = 0
        recognitionFailed = false
        recognitionProblem = ""
        recognitionAttempts = 0
        splitRecognitionFailed = false
        splitOrigin = nil
        splitHint = false
        workspace.removeAll()
        image = nil
        if makeService() == nil { recognitionProblem = Self.manualHint }
        var failed = 0
        var result = [PreparedPhoto]()
        if let camera {
            do {
                // 解码/方向归正/三档编码在后台完成（不占主线程）；主线程只做临时文件落地。
                result.append(try await ImagePipeline.prepareAsync(image: camera, store: media))
            } catch { failed += 1 }
        }
        #if DEBUG && targetEnvironment(simulator)
        for data in fixtureImages {
            do { result.append(try await ImagePipeline.prepareAsync(data: data, store: media)) }
            catch { failed += 1 }
        }
        #endif
        for pick in picks {
            guard current == session, !Task.isCancelled else { break }
            do {
                guard let file = try await pick.loadTransferable(type: PickedPhoto.self) else {
                    failed += 1
                    continue
                }
                let url = file.url
                defer { try? FileManager.default.removeItem(at: url) }
                let photo = try await ImagePipeline.prepareAsync(url: url, store: media)
                result.append(photo)
            } catch {
                failed += 1
            }
        }
        guard current == session, !Task.isCancelled else {
            for photo in result {
                media.removeFiles([photo.originalURL, photo.previewURL, photo.thumbURL].map { media.relativePath(for: $0) })
            }
            if current == session { preparing = false }
            return
        }
        failures = failed
        prepareFailures = failed
        guard !result.isEmpty else {
            preparing = false
            recognitionFailed = false
            recognitionProblem = ""
            drafts = []
            notice = "图片载入失败"
            return
        }
        prepared = result
        if destination == .wardrobe, let service = makeService(), useBatch(service) {
            let batch = WardrobeImport(result, service:service)
            wardrobeImport = batch
            preparing = false
            batch.start()
            return
        }
        await recognizeDestination()
        guard current == session else { return }
        if destination == .wardrobe { await waitForSplitHint() }
        if current == session { preparing = false }
    }

    /// 识别失败后重试：按同一去向重跑（衣橱页单张重新 classify，灵感页重新 recognizeLook）。
    func retryRecognition() async {
        guard !preparing, !prepared.isEmpty, drafts.isEmpty else { return }
        let current = session
        preparing = true
        recognitionFailed = false
        recognitionFailures = 0
        recognitionProblem = makeService() == nil ? Self.manualHint : ""
        notice = ""
        splitRecognitionFailed = false
        await recognizeDestination()
        guard current == session else { return }
        if destination == .wardrobe { await waitForSplitHint() }
        if current == session { preparing = false }
    }

    /// 放弃识别：不再重试，直接进手动表单（灵感表单 / 单品表单），可手动保存。
    func abandonRecognition() {
        guard !preparing, !prepared.isEmpty else { return }
        recognitionFailed = false
        recognitionProblem = ""
        recognitionAttempts = 0
        notice = ""
        splitRecognitionFailed = false
        splitOrigin = nil
        buildManualDrafts()
    }

    /// 统一入口（旧调用点与单测沿用）：`looks` 为真建灵感表单，否则建单品表单。
    func start(looks: Bool) async {
        guard !preparing, drafts.isEmpty, !prepared.isEmpty else { return }
        let current = session
        preparing = true
        defer { if current == session { preparing = false } }
        notice = ""
        recognitionFailed = false
        recognitionProblem = ""
        recognitionAttempts = 0
        splitRecognitionFailed = false
        if looks {
            await startLook(service: makeService())
        } else {
            await startItems(service: makeService())
        }
    }

    // MARK: - 识别分派

    /// 灵感页识别穿搭，衣橱页每张只填一件，用户打开拆分后才识别多件。
    private func recognizeDestination() async {
        let service = makeService()
        switch destination {
        case .look:
            await startLook(service: service)
        case .wardrobe:
            if prepared.count > 1 {
                await startItems(service: service)
                return
            }
            guard let service else {
                await startItems(service: nil)
                return
            }
            // 衣橱单张默认按单品识别。只有用户在表单中开启“一图多件”才调用 recognizeMulti。
            await startItems(service: service)
        }
    }

    /// 识别失败：头部显示 `识别失败`，弹「重新识别 / 放弃识别」；不清空已备好的照片，重试要用。
    private func markFailure(stage: VisionFailureStage = .unknown) {
        recognitionFailed = true
        recognitionProblem = "识别失败\(stage.promptTag)"
        recognitionAttempts += 1
        drafts = []
        image = nil
    }

    /// 灵感表单逐张识别，成功项保留，失败图片留在列表并单独标记。
    private func startLook(service: VisionService?) async {
        mode = "look"
        splitOrigin = nil
        image = nil
        guard let service else {
            recognitionProblem = Self.manualHint
            buildManualDrafts(looks: true)
            return
        }
        recognitionProblem = ""
        let settings = settingsProvider()
        var rows = [Draft]()
        // 默认智谱两张一起识别，每张的请求内容不变；其他服务仍逐张。
        let width = useBatch(service) ? 2 : 1
        for start in stride(from: 0, to: prepared.count, by: width) {
            let photos = Array(prepared.dropFirst(start).prefix(width))
            guard let photo = photos.first else { return }
            let other = photos.count > 1 ? makeService() : nil
            async let next = lookResult(photos.last, other)
            let results = [await lookResult(photo, service), await next]
            guard !Task.isCancelled, prepared.dropFirst(start).prefix(width).map(\.id) == photos.map(\.id) else { return }
            for (offset, photo) in photos.enumerated() {
                var draft = Draft(id: photo.id, prepared: photo, position: start + offset, season: settings.season)
                guard let look = results[offset] else {
                    draft.recognitionFailed = true
                    draft.enabled = false
                    failures += 1
                    recognitionFailures += 1
                    rows.append(draft)
                    continue
                }
                draft.possibleOmissions = look.possibleOmissions
                draft.slots = look.slots.map { Self.slot($0) }
                if let season = look.season, seasons.contains(season) { draft.season = season }
                rows.append(draft)
            }
        }
        drafts = rows
        if recognitionFailures == rows.count {
            markFailure(stage: service.lastFailureStage)
            return
        }
        if recognitionFailures > 0 { notice = "部分图片识别失败" }
    }

    private func lookResult(_ photo: PreparedPhoto?, _ service: VisionService?) async -> RecognizedLook? {
        guard let photo, let service,
              let data = try? await ImagePipeline.downsampledJPEGAsync(url: photo.previewURL, edge: 1024, quality: 0.8),
              !Task.isCancelled else { return nil }
        return await service.recognizeLook(imageData: data)
    }

    /// 单品表单：多张时每张一件。识别失败保留图片但明确标记，避免静默留下空白表单。
    private func startItems(service: VisionService?) async {
        mode = prepared.count == 1 ? "quick" : "single"
        splitOrigin = nil
        image = nil
        guard let service else {
            recognitionProblem = Self.manualHint
            buildManualDrafts(looks: false)
            return
        }
        recognitionProblem = ""
        let settings = settingsProvider()
        var rows = [Draft]()
        for (position, photo) in prepared.enumerated() {
            var draft = Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
            let data = try? await ImagePipeline.downsampledJPEGAsync(url: photo.previewURL, edge: 1024, quality: 0.8)
            guard !Task.isCancelled, prepared.indices.contains(position), prepared[position].id == photo.id else { return }
            let result = if let data { await service.recognizeSingle(imageData: data) } else { nil as RecognizedGarment? }
            guard !Task.isCancelled, prepared.indices.contains(position), prepared[position].id == photo.id else { return }
            if let garment = result {
                draft.usesPresetRouting = (service as? CloudVisionClient)?.usesPresetRouting == true
                draft.item = Self.garment(garment)
            } else {
                draft.recognitionFailed = true
                draft.enabled = true
                recognitionFailures += 1
            }
            rows.append(draft)
        }
        drafts = rows
        if recognitionFailures == rows.count {
            recognitionProblem = "单品识别失败\(service.lastFailureStage.promptTag)，请重试或手动填写"
        } else if recognitionFailures > 0 {
            notice = "部分单品识别失败，请逐项重试或手动填写"
        }
        loadQuickImage()
    }

    /// 衣橱页 `classify == .multi`：直接进拆多件预览（保存即进衣橱）。
    ///
    /// 识别与预览图都准备好后，再把 `mode`/`drafts`/`image` 一次性提交：避免渲染
    /// 「mode=multi 但 image 还是 nil / pieces 还是空」的中间视图（S5C 卡死疑似与中间态布局/切换有关）。
    private func startMulti(service: VisionService) async {
        splitOrigin = nil
        recognitionProblem = ""
        splitRecognitionFailed = false
        let settings = settingsProvider()
        var rows = prepared.enumerated().map { position, photo in
            Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
        }
        await recognizeRows("multi", service: service, rows: &rows)
        var newImage: UIImage?
        if let first = rows.first,
           let data = try? await ImagePipeline.downsampledJPEGAsync(url: first.prepared.previewURL,
                                                                    edge: 1200, quality: 0.82) {
            newImage = UIImage(data: data)
        }
        guard !Task.isCancelled, rows.first?.id == prepared.first?.id else { return }
        // 先结束识别状态，再一次性发布 multi 编辑器状态，避免可访问性树出现「裁切框已显示但仍 recognizing」的中间态。
        preparing = false
        mode = "multi"
        drafts = rows
        image = newImage
    }

    /// 识图未开启、或用户放弃识别：直接建手动表单（灵感表单 / 单品表单），可保存。
    /// `looks` 为 nil 时按页面去向决定表单形态（灵感页 → 灵感表单，衣橱页 → 单品表单）。
    private func buildManualDrafts(looks: Bool? = nil) {
        let settings = settingsProvider()
        splitHint = false
        image = nil
        if looks ?? (destination == .look) {
            mode = "look"
            drafts = prepared.enumerated().map { position, photo in
                var draft = Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
                draft.slots = [Self.blankSlot()]
                return draft
            }
        } else if prepared.count == 1 {
            mode = "quick"
            drafts = [Draft(id: prepared[0].id, prepared: prepared[0], position: 0, season: settings.season)]
            loadQuickImage()
        } else {
            mode = "single"
            drafts = prepared.enumerated().map { position, photo in
                Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
            }
        }
    }

    private func loadQuickImage() {
        guard mode == "quick", let first = prepared.first else { return }
        let url = first.previewURL
        previewRatio = ImagePipeline.aspectRatio(url: url) ?? 1
        previewFailed = false
        // 降采样放到后台，主线程只挂结果；形态/准备状态变了就丢弃。
        Task { @MainActor [weak self] in
            #if DEBUG && targetEnvironment(simulator)
            try? await Task.sleep(for: .seconds(AcceptanceFixture.Switch.previewDelay))
            let source = AcceptanceFixture.Switch.previewFails ? URL(fileURLWithPath: "/dev/null") : url
            #else
            let source = url
            #endif
            let data = try? await ImagePipeline.downsampledJPEGAsync(url: source, edge: 1200, quality: 0.82)
            guard let self, self.mode == "quick", self.prepared.first?.previewURL == url else { return }
            self.image = data.flatMap { UIImage(data: $0) }
            self.previewFailed = self.image == nil
        }
    }

    /// 灵感页不再运行本机多件平铺提示判断（V2.3 返工，第三版原型）；
    /// 保留空实现供旧调用点与单测编译（等待 nil 的 no-op）。
    func waitForSplitHint() async {}

    func dismissSplitHint() {
        splitHint = false
    }

    /// 统一入口：移除灵感槽位后同步“入库”状态，最后一个槽位移除时该行不再入库。
    func removeSlot(_ key: String, from draftID: String) {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }),
              let slot = drafts[index].slots.firstIndex(where: { $0.selfKey == key }) else { return }
        drafts[index].slots.remove(at: slot)
        if drafts[index].slots.isEmpty { drafts[index].enabled = false }
    }

    private func classify(_ photos: [PreparedPhoto]) async -> ClassifyKind {
        guard let service = makeService() else {
            return .unknown
        }
        var seen: ClassifyKind?
        for photo in photos {
            guard let data = try? await ImagePipeline.downsampledJPEGAsync(url: photo.previewURL, edge: 512, quality: 0.7) else {
                return .unknown
            }
            let kind = await service.classify(imageData: data)
            if kind == .unknown { return .unknown }
            if let seen, seen != kind { return .unknown }
            seen = kind
        }
        return seen ?? .unknown
    }

    /// 拆多件开关（灵感页、衣橱页单张都可用）：开 → multi + 多件识别；关 → **直接还原**来源形态的原稿。
    ///
    /// 复审 ①：换形态只切展示，**不重新识别**——否则会覆盖用户改过的季节/槽位，
    /// 或把灵感表单刷成模型结果。完整原稿留在快照里，直到保存成功或明确丢弃；
    /// 保存失败后关掉开关，原稿仍在，可以继续按灵感/单品存。
    func toggleSplit() async {
        guard !preparing else { return }
        let current = session
        // 决策是纯函数（`IngestFlowRules.toggleSplit`，本机 harness 直跑）：
        // 无服务且无缓存 → 明确阻断；有缓存 → 直接还原；拆分失败过 → 作废脏缓存保证可重试。
        let plan = IngestFlowRules.toggleSplit(mode: mode,
                                               splitOrigin: splitOrigin,
                                               singlePhoto: prepared.count == 1,
                                               hasService: makeService() != nil,
                                               multiRecognitionFailed: splitRecognitionFailed,
                                               hasCache: { self.workspace.has($0) })
        if let blocked = plan.blockedNotice {
            notice = blocked
            return
        }
        guard !plan.targetMode.isEmpty else { return }

        if plan.stashCurrent { workspace.stash(drafts, mode: mode) }
        if let invalidate = plan.invalidateSnapshot {
            // 复审 ②：识别失败的 multi 快照不能留，否则关再开会还原一份失败稿、永远重试不了。
            workspace.invalidate(invalidate)
        }
        splitOrigin = plan.origin
        splitHint = false
        notice = ""
        splitRecognitionFailed = false

        if plan.useCachedSnapshot, let snapshot = workspace.snapshot(plan.targetMode) {
            var newImage: UIImage?
            if plan.targetMode == "multi", let first = snapshot.first {
                // 解码后再一次提交，先切形态会闪出单件表单。
                preparing = true
                newImage = (try? await ImagePipeline.downsampledJPEGAsync(url: first.prepared.previewURL,
                                                                          edge: 1200, quality: 0.82)).flatMap { UIImage(data: $0) }
                guard current == session else { return }
                preparing = false
                guard !Task.isCancelled else { return }
            }
            mode = plan.targetMode
            drafts = snapshot
            image = newImage
            loadQuickImage()
        } else {
            await applyRecognition(mode: plan.targetMode)
        }
        guard current == session, !Task.isCancelled else { return }
        if let toast = plan.toast { onToast?(toast) }
    }

    /// 目标形态没有缓存时现场识别一次（look / 单品 / 多件拆解）。
    private func applyRecognition(mode target: String) async {
        let current = session
        preparing = true
        defer { if current == session { preparing = false } }
        switch target {
        case "multi":
            guard let service = makeService() else {
                notice = Self.manualHint
                image = nil
                mode = "multi"
                return
            }
            var rows = drafts
            await recognizeRows("multi", service: service, rows: &rows)
            var newImage: UIImage?
            if let first = rows.first,
               let data = try? await ImagePipeline.downsampledJPEGAsync(url: first.prepared.previewURL,
                                                                        edge: 1200, quality: 0.82) {
                newImage = UIImage(data: data)
            }
            guard !Task.isCancelled, current == session else { return }
            // 一次性提交 mode/drafts/image：不出现「multi 但旧图/无图/无 pieces」的中间视图。
            preparing = false
            mode = "multi"
            drafts = rows
            image = newImage
        case "look":
            image = nil
            await startLook(service: makeService())
        default:
            image = nil
            await startItems(service: makeService())
        }
    }

    func retrySplitRecognition() async {
        guard mode == "multi", splitRecognitionFailed, !preparing, let service = makeService() else { return }
        let current = session
        preparing = true
        defer { if current == session { preparing = false } }
        notice = ""
        splitRecognitionFailed = false
        await recognize(mode, service: service)
    }

    private func recognize(_ target: String, service: VisionService) async {
        var rows = drafts
        await recognizeRows(target, service: service, rows: &rows)
        guard !Task.isCancelled, rows.first?.id == prepared.first?.id else { return }
        drafts = rows
        if target == "multi", let first = drafts.first,
           let data = try? await ImagePipeline.downsampledJPEGAsync(url: first.prepared.previewURL, edge: 1200, quality: 0.82) {
            guard !Task.isCancelled, first.id == prepared.first?.id else { return }
            image = UIImage(data: data)
        }
    }

    /// 逐张识别并写入 `rows`：**不改 `@Published` 的 mode/drafts/image**，由调用方决定一次性提交，
    /// 避免识别等待期间出现形态与草稿/预览图不一致的中间视图。
    private func recognizeRows(_ target: String, service: VisionService, rows: inout [Draft]) async {
        if target == "multi", service is LocalServerVisionClient {
            splitRecognitionFailed = true
            notice = "本机识图不支持一图多件，请切换云端识图"
            return
        }
        for index in rows.indices {
            let photo = rows[index].prepared
            guard let data = try? await ImagePipeline.downsampledJPEGAsync(url: photo.previewURL, edge: 1024, quality: 0.8) else { continue }
            guard !Task.isCancelled, prepared.contains(where: { $0.id == photo.id }) else { return }
            if target == "multi" {
                let result = await service.recognizeMulti(imageData: data)
                guard !Task.isCancelled, prepared.contains(where: { $0.id == photo.id }) else { return }
                rows[index].possibleOmissions = false
                if let pieces = result {
                    rows[index].possibleOmissions = (pieces.first?.sourceCount ?? 0) > pieces.count ||
                        RecognizedPiece.hasLikelyDuplicate(pieces)
                    rows[index].pieces = pieces.map { piece in
                        var garment = Self.garment(RecognizedGarment(styleType: piece.styleType,
                                                                     fit: piece.fit,
                                                                     colorName: piece.colorName,
                                                                     colorHex: piece.colorHex,
                                                                     layers: piece.layers,
                                                                     needsLayerConfirmation: piece.needsLayerConfirmation))
                        garment.bbox = piece.bbox.isEmpty ? nil : CropBox.clamp(piece.bbox)
                        garment.localKey = UUID().uuidString.lowercased()
                        return garment
                    }
                } else {
                    var garment = Garment.blank
                    garment.bbox = [0.1, 0.1, 0.8, 0.8]
                    garment.localKey = UUID().uuidString.lowercased()
                    rows[index].pieces = [garment]
                    splitRecognitionFailed = true
                    notice = "识别失败，请手动调整裁切框"
                }
            } else if let garment = await service.recognizeSingle(imageData: data) {
                rows[index].usesPresetRouting = (service as? CloudVisionClient)?.usesPresetRouting == true
                rows[index].item = Self.garment(garment)
            }
        }
    }

    func save() async {
        guard canSave else { return }
        saving = true
        notice = ""
        recognitionProblem = ""
        recognitionFailed = false
        let isLook = mode == "look"
        defer { saving = false }
        // 验收注入（P7 U13）：仅验收模式下、本次启动第一次保存生效一次；生产恒为 nil。
        let fault = AcceptanceSaveFailureHook.consume()
        var captured = [CaptureService.CapturedRow]()
        var saved = 0
        do {
            for index in drafts.indices where drafts[index].enabled {
                let draft = drafts[index]
                switch mode {
                case "look":
                    let id = try capture.saveLook(slots: draft.slots,
                                                  season: draft.season,
                                                  from: draft.prepared,
                                                  fault: fault)
                    captured.append(CaptureService.CapturedRow(kind: .look, ids: [id]))
                    saved += 1
                case "multi":
                    // 先在后台把本件各裁切框批量裁好（原图只解码一次、不占主线程），
                    // 再走原有同步事务落盘/插库（内容跳过与整批回滚语义不变）。
                    let preCropped = await capture.preCropPieces(draft.pieces, from: draft.prepared)
                    let result = try capture.savePieces(draft.pieces, from: draft.prepared,
                                                        fault: fault, preCropped: preCropped)
                    captured.append(CaptureService.CapturedRow(kind: .item, ids: result.ids))
                    saved += result.ids.count
                default:
                    let id = try capture.saveItem(draft.item, from: draft.prepared, fault: fault)
                    captured.append(CaptureService.CapturedRow(kind: .item, ids: [id]))
                    saved += 1
                }
            }
        } catch {
            // 复审 ①：保存失败要**整单原子**——本单已经落下的行/文件全部回滚，
            // 草稿、来源、去向与快照都保留，用户可重试，也可以关掉拆多件还原原稿再存。
            var residuals = capture.rollback(captured)
            if let rollback = error as? CaptureRollbackFailure {
                residuals.append(contentsOf: rollback.residuals)
            }
            notice = residuals.isEmpty
                ? "保存失败，未写入任何内容"
                : "保存失败，有 \(residuals.count) 项未能回滚，请检查后重试"
            return
        }
        let outcome = IngestFlowRules.saveOutcome(success: true)
        if outcome.clearSnapshots { workspace.removeAll() }
        if outcome.clearOrigin { splitOrigin = nil }
        if outcome.clearHint { splitHint = false }
        splitRecognitionFailed = false
        clearTemporary()
        drafts = []
        image = nil
        mode = ""
        prepared = []
        onSaved?(saved, isLook)
    }

    /// 无 UI 的保存逻辑统一在 `CaptureService`（规格 B2 / 228，5.2 归 P3），这里只负责计数与状态。
    private var capture: CaptureService { CaptureService(store: store, media: media) }

    func reset() {
        wardrobeImport?.cancel()
        wardrobeImport = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        session = UUID()
        preparing = false
        clearTemporary()
        drafts = []
        image = nil
        mode = ""
        notice = ""
        failures = 0
        recognitionFailed = false
        recognitionProblem = ""
        recognitionAttempts = 0
        splitRecognitionFailed = false
        splitOrigin = nil
        splitHint = false
        workspace.removeAll()
        prepared = []
    }

    private func clearTemporary() {
        var paths = [String]()
        for draft in drafts {
            for url in [draft.prepared.originalURL, draft.prepared.previewURL, draft.prepared.thumbURL] {
                paths.append(media.relativePath(for: url))
            }
        }
        for photo in prepared {
            for url in [photo.originalURL, photo.previewURL, photo.thumbURL] {
                paths.append(media.relativePath(for: url))
            }
        }
        media.removeFiles(paths)
        prepared = []
    }

    static func garment(_ value: RecognizedGarment) -> Garment {
        Garment(localKey: UUID().uuidString.lowercased(),
                id: nil,
                layer: nil,
                layers: value.layers,
                needsLayerConfirmation: value.needsLayerConfirmation ? true : nil,
                style_type: value.styleType,
                fit: value.fit,
                color_name: value.colorName,
                color_hex: value.colorHex.isEmpty ? nil : value.colorHex,
                bbox: nil,
                cutout_image_path: nil,
                preview_image_path: nil,
                thumb_image_path: nil,
                cutout_status: nil,
                slot_id: nil)
    }

    private static func slot(_ value: RecognizedSlot) -> Garment {
        Garment(localKey: UUID().uuidString.lowercased(),
                id: nil,
                layer: value.layer,
                layers: nil,
                needsLayerConfirmation: value.needsLayerConfirmation ? true : nil,
                style_type: value.styleType,
                fit: value.fit,
                color_name: value.colorName,
                color_hex: value.colorHex.isEmpty ? nil : value.colorHex,
                bbox: nil,
                cutout_image_path: nil,
                preview_image_path: nil,
                thumb_image_path: nil,
                cutout_status: nil,
                slot_id: nil)
    }

    private static func blankSlot() -> Garment {
        var slot = Garment.blank
        slot.localKey = UUID().uuidString.lowercased()
        slot.layers = nil
        slot.layer = ""
        return slot
    }
}

@MainActor
struct AddPhotos: View {
    @EnvironmentObject var book: Catalog
    @State private var selection = [PhotosPickerItem]()
    @State private var library = false
    @State private var camera = false
    @State private var captured: UIImage?
    @State private var busy = false
    /// 来源面板开关。原来用系统 `Menu` + `.simultaneousGesture(TapGesture())` 触发连线，但 iOS 18 上
    /// `Menu` 吞掉 SwiftUI 手势，`flashAddingDestination()` 从不触发 → `add-photos-line` 永远不出现
    ///（CI run 50074899355 U1/U2 实测）。改成「Button 显式置位 + popover 来源面板」。
    @State private var sourceMenu = false
    /// 来源面板里选中的来源；等面板收起后再执行，避免收起动画未完成就呈现 sheet/picker 被系统吞掉。
    @State private var pendingSource: Source?

    /// 来源选择：验收模式是「测试图片 N」，生产是「拍照 / 从相册选」。
    private enum Source: Equatable {
        case camera
        case library
        #if DEBUG && targetEnvironment(simulator)
        case fixture(Int)
        #endif
    }

    /// 菜单两项文案（B9：随页面去向变，真机可读）。
    struct MenuTitles: Equatable {
        let camera: String
        let library: String
    }

    /// 纯函数：菜单文案只由去向决定，`DestinationTests` 直接断言，不依赖界面。
    static func menuTitles(for destination: IngestDestination) -> MenuTitles {
        switch destination {
        case .look:
            return MenuTitles(camera: "拍照", library: "从相册选")
        case .wardrobe:
            return MenuTitles(camera: "拍照", library: "从相册选")
        }
    }

    /// 验收模式的菜单文案（沿用现状：只给「测试图片 N」）。
    static func acceptanceTitles(count: Int = 3) -> [String] {
        guard count > 0 else { return [] }
        return (1...count).map { "测试图片 \($0)" }
    }

    var body: some View {
        Button {
            // 点加号立刻置位连线/高亮（0.3s 内可观测，约 2s 后由 Catalog 清零）。
            book.flashAddingDestination()
            sourceMenu = true
        } label: {
            ZStack {
                if busy {
                    ProgressView().target()
                } else {
                    Image(systemName: "plus").font(.system(size: 15, weight: .light)).foregroundStyle(Color.ink)
                        .frame(width: 34, height: 34)
                        .overlay(Circle().strokeBorder(Color.hairlineStrong, lineWidth: 1))
                        .target()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加照片")
        .accessibilityIdentifier("add-photos-menu")
        // 取加号位置给底栏连线用（B9 第 3 点）。
        .anchorPreference(key: AddPhotosAnchorKey.self, value: .bounds) { [.plus: $0] }
        .disabled(busy || book.ingest.preparing)
        .popover(isPresented: $sourceMenu, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            sourceMenuContent
        }
        .photosPicker(isPresented: $library, selection: $selection, maxSelectionCount: 20,
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: selection) {
            guard !selection.isEmpty else { return }
            let picks = selection
            selection = []
            process(picks, image: nil)
        }
        .fullScreenCover(isPresented: $camera, onDismiss: {
            if let captured { process([], image: captured) }
            captured = nil
        }) {
            Camera { captured = $0; camera = false }.ignoresSafeArea()
        }
    }

    /// 来源面板内容（强制 popover 形态：iPhone 上也贴在加号上方，底栏连线保持可见）。
    @ViewBuilder private var sourceMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if DEBUG && targetEnvironment(simulator)
            if AcceptanceFixture.scenario != nil {
                ForEach(Array(Self.acceptanceTitles().enumerated()), id: \.offset) { row in
                    sourceRow(row.element) { choose(.fixture(row.offset + 1)) }
                }
            } else {
                sourceActions
            }
            #else
            sourceActions
            #endif
        }
        .padding(.vertical, 4)
        .frame(minWidth: 176)
        .presentationCompactAdaptation(.popover)
        .presentationBackground(Color.paper)
    }

    private func sourceRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Magazine.serif(13)).tracking(0.6).foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var sourceActions: some View {
        let titles = Self.menuTitles(for: book.addDestination)
        let identifier = book.addDestination == .look ? "add-photos-menu-inspiration" : "add-photos-menu-wardrobe"
        sourceRow(titles.camera) { choose(.camera) }
            .accessibilityIdentifier(identifier)
        sourceRow(titles.library) { choose(.library) }
            .accessibilityIdentifier(identifier)
    }

    /// 选完来源：先收起面板，等 popover 收起完成后再呈现入库 sheet / 相册 / 相机。
    private func choose(_ source: Source) {
        pendingSource = source
        sourceMenu = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard let source = pendingSource else { return }
            pendingSource = nil
            await run(source)
        }
    }

    private func run(_ source: Source) async {
        switch source {
        case .camera:
            guard UIImagePickerController.isSourceTypeAvailable(.camera),
                  await AVCaptureDevice.requestAccess(for: .video) else {
                book.notify("未开启相机权限")
                return
            }
            camera = true
        case .library:
            library = true
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let count):
            process([], image: nil, fixtureImages: AcceptanceFixture.photos(count))
        #endif
        }
    }

    func process(_ picks: [PhotosPickerItem], image: UIImage?, fixtureImages: [Data] = []) {
        busy = true
        book.beginIngest()
        book.ingest.launchRecognition {
            await book.ingest.prepare(picks, camera: image, fixtureImages: fixtureImages)
            busy = false
        }
    }
}

@MainActor
struct UploadSheet: View {
    private enum Confirmation {
        case discard, retry
        /// `closing` 在弹层弹出时锁定（multi 态点开关 = 关闭、其它 = 开启），
        /// 避免弹层收起期间 `ingest.mode` 变化导致按钮文案在呈现中断翻。
        case split(closing: Bool)

        var isSplit: Bool {
            if case .split = self { return true }
            return false
        }
    }

    @EnvironmentObject var book: Catalog
    @EnvironmentObject var ingest: Ingest
    @State private var dragging = false
    @State private var confirmation: Confirmation?
    @State private var zoomPhoto: ZoomPhoto?
    @State private var splitToggleTask: Task<Void, Never>?

    private var showingConfirmation: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .discard: return "放弃未保存内容？"
        case .retry: return ingest.recognitionProblem
        case .split: return "一图多件"
        case nil: return ""
        }
    }

    /// 按 draft.id 解析 Binding：ForEach 对 drafts 做的下标投影 Binding 在 drafts 被清空/缩短后
    /// 仍会被 SwiftUI 按旧 index 读取，导致 Array 下标越界（EXC_BREAKPOINT / SIGTRAP）。
    /// 这里改成按 id 查找：读不到时回退到渲染时的 draft 快照，写回只写仍然存在的那个 index。
    private func binding(for draft: Ingest.Draft) -> Binding<Ingest.Draft> {
        Binding(
            get: { ingest.drafts.first { $0.id == draft.id } ?? draft },
            set: { newValue in
                if let index = ingest.drafts.firstIndex(where: { $0.id == draft.id }) {
                    ingest.drafts[index] = newValue
                }
            }
        )
    }

    var body: some View {
        if let model = ingest.wardrobeImport {
            WardrobeImportView(model:model)
        } else {
            existingForm
        }
    }

    private var existingForm: some View {
        NavigationStack {
            VStack(spacing: 8) {
                header
                let scrollInset: CGFloat = ingest.mode == "look" ? 0 : 16
                ScrollView {
                    LazyVStack(spacing: 16) {
                        if ingest.mode == "quick", !ingest.drafts.isEmpty { quickPreview }
                        ForEach(ingest.drafts) { draft in
                            draftView(binding(for: draft))
                            Divider()
                        }
                    }
                    .padding(.horizontal, scrollInset)
                }
                .padding(.horizontal, -scrollInset)
                .accessibilityIdentifier("ingest-scroll")
                // S5C：形态切换（quick → multi）时重建滚动容器，从顶部开始排版新内容，
                // 避免「已滚动位置 + 内容整段替换 + 裁切编辑器内的 GeometryReader」的布局抖动/卡死。
                .id(ingest.mode)
                .scrollDisabled(dragging)
                // S5C：preparing 时不再对整个已滚动的 ScrollView 切换 `.disabled`（会把里面的
                // TextField/Menu/ColorPicker 等 UIKit 控件集体置灰，实测在已滚动状态下触发主线程卡死）；
                // 只关闭命中测试，保留「识别中不可交互」语义。外层 `.disabled(ingest.saving)` 不变。
                .allowsHitTesting(!ingest.preparing)
                if !ingest.drafts.isEmpty {
                    Button { Task { await ingest.save() } } label: {
                        Text(ingest.savesToWardrobe ? "放进衣橱" : "存为灵感")
                            .font(Magazine.sans(12)).tracking(2.4).foregroundStyle(Color.paper)
                            .frame(maxWidth: .infinity).padding(.vertical, 15).background(Color.ink)
                    }
                    .accessibilityIdentifier("ingest-save")
                    .disabled(!ingest.canSave || ingest.saving)
                    .opacity(ingest.canSave ? 1 : 0.4)
                }
            }
            .paperPage()
            .disabled(ingest.saving)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if ingest.drafts.isEmpty { close() } else { confirmation = .discard }
                    }
                    .accessibilityIdentifier("ingest-close")
                    // D06：识别中/保存中禁止关闭（规则与 harness 共用同一口径）。
                    .disabled(!IngestFlowRules.canClose(preparing: ingest.preparing, saving: ingest.saving))
                }
            }
            .confirmationDialog(confirmationTitle,
                                isPresented: showingConfirmation,
                                // S5C：标题可见性不再依赖 ingest.mode——确认「拆多件」时 mode 会由 quick 变 multi，
                                // 弹层正在收起时改 titleVisibility 会动摇正在 dismiss 的呈现状态（不必要地重配弹层）。
                                titleVisibility: confirmation?.isSplit == true ? .hidden : .visible,
                                presenting: confirmation) { action in
                switch action {
                case .discard:
                    Button("放弃", role: .destructive) { close() }
                case .retry:
                    // 失败即给两个出口（B9 第 2 点）：重新识别，或放弃识别进手动表单。
                    Button("重新识别") { ingest.launchRecognition { await ingest.retryRecognition() } }
                    Button("放弃识别", role: .destructive) { ingest.abandonRecognition() }
                case .split(let closing):
                    Button(closing ? "关闭" : "一图多件", role: .destructive) {
                        requestSplitToggle()
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .onChange(of: ingest.recognitionFailed) {
                guard ingest.recognitionFailed else { return }
                confirmation = .retry
            }
            .fullScreenCover(item: $zoomPhoto) { payload in
                PreviewZoomPhoto(payload: payload)
                    .environmentObject(book)
            }
        }
        .interactiveDismissDisabled()
        .onDisappear { splitToggleTask?.cancel() }
    }

    /// 单张预览。加载中、失败和加载后外框同尺寸，图晚到不会顶动下面的表单。
    private var quickPreview: some View {
        Color.canvas.aspectRatio(ingest.previewRatio, contentMode: .fit)
            .overlay {
                if let image = ingest.image {
                    Button {
                        if let original = ingest.prepared.first {
                            zoomPhoto = ZoomPhoto(paths: [book.media.relativePath(for: original.originalURL),
                                                         book.media.relativePath(for: original.previewURL)],
                                                  label: "识别结果原图")
                        }
                    } label: {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                    .accessibilityLabel("识别结果图片")
                } else {
                    Color.clear
                        .overlay {
                            if ingest.previewFailed {
                                Image(systemName: "photo").foregroundStyle(Color.captionInk)
                            } else {
                                ProgressView()
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(ingest.previewFailed ? "图片载入失败" : "图片载入中")
                        .accessibilityIdentifier("ingest-preview-placeholder")
                }
            }
            .frame(maxHeight: 240)
    }

    /// 确认「拆多件」：等确认弹层真正收起后再切形态。
    ///
    /// CI run 50074899355 的 S5C 在确认后主线程 busy 90s（录屏停在旧表单、状态切换未渲染）；
    /// 同路径的 D05（未先开合弹层、未滚动）正常。这里把形态切换挪到弹层收起之后，
    /// 并配合 `Ingest` 把解码/裁切移出主线程，避免弹层 dismiss 期间同时改 mode/视图树。
    private func requestSplitToggle() {
        splitToggleTask?.cancel()
        splitToggleTask = Task { @MainActor in
            // 录屏实测确认弹层收起约 0.5s：先给一段基础等待，再等 confirmation 绑定归零后留余量，
            // 保证弹层彻底收起后才改 mode/视图树。
            try? await Task.sleep(for: .milliseconds(400))
            var waited = 0
            while confirmation != nil && waited < 20 {
                try? await Task.sleep(for: .milliseconds(50))
                waited += 1
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            await ingest.toggleSplit()
        }
    }

    var header: some View {
        VStack(spacing: 6) {
            Text(ingest.savesToWardrobe ? "存进衣橱" : "存进灵感库")
                .font(Magazine.serif(12)).tracking(1.4)
                .foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("ingest-destination")
            // S5C：preparing 切换时 header 高度必须恒定（固定 20pt 占位，不插入/移除整行），
            // 否则上方 header 高度变化会挤压已滚动的 ScrollView，触发布局抖动/主线程卡死。
            // 非 preparing 时容器里没有 ProgressView，`recognizing` 不在无障碍树中（D06 依赖 exists 判定）。
            ZStack {
                if ingest.preparing {
                    ProgressView().accessibilityIdentifier("recognizing")
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            if ingest.destination == .wardrobe && !ingest.drafts.isEmpty && (ingest.mode != "look" || ingest.prepared.count == 1) {
                Toggle("一图多件", isOn: Binding(
                    get: { ingest.mode == "multi" },
                    set: { _ in confirmation = .split(closing: ingest.mode == "multi") }
                ))
                    .target()
                    .disabled(ingest.preparing || ingest.saving || (ingest.mode != "multi" && ingest.prepared.count > 1))
            }
            if !ingest.notice.isEmpty {
                HStack(spacing: 8) {
                    Text([ingest.notice, ingest.missingFields].compactMap { $0 }.joined(separator: "，")).note()
                    if ingest.splitRecognitionFailed {
                        Button { ingest.launchRecognition { await ingest.retrySplitRecognition() } } label: { Text("重试识别").target() }
                            .disabled(ingest.preparing)
                    } else if ingest.mode != "look" && !ingest.drafts.isEmpty {
                        Button { Task { await ingest.save() } } label: { Text("重试").target() }
                    }
                }
            } else if ingest.mode == "multi", ingest.drafts.contains(where: { row in
                row.enabled && row.pieces.contains { $0.bbox == nil }
            }) {
                Text(["请手动调整未定位的裁切框", ingest.missingFields].compactMap { $0 }.joined(separator: "，")).note()
            } else if let missing = ingest.missingFields {
                Text(missing).note()
            } else if !ingest.recognitionProblem.isEmpty {
                if ingest.recognitionFailed {
                    Button { confirmation = .retry } label: {
                        Text(ingest.recognitionProblem).note().target()
                    }
                    .accessibilityHint("查看识别操作")
                } else {
                    Text(ingest.recognitionProblem).note()
                }
            } else if ingest.failures > 0 && ingest.drafts.isEmpty && !ingest.preparing {
                Text("重试").note()
            }
        }
    }

    @ViewBuilder
    func draftView(_ binding: Binding<Ingest.Draft>) -> some View {
        let draft = binding.wrappedValue
        if ingest.mode == "multi", let image = ingest.image {
            Toggle("入库", isOn: binding.enabled).target().accessibilityIdentifier("ingest-enabled-\(draft.position)")
            if binding.wrappedValue.enabled {
                MultiCropEditorView(pieces: binding.pieces, dragging: $dragging, image: image) {
                    zoomPhoto = ZoomPhoto(paths: photoPaths(draft), label: "识别结果原图")
                }
            }
        } else {
            if ingest.mode != "quick" {
                Photo(paths: [book.media.relativePath(for: draft.prepared.previewURL)],
                      ratio: 1.3,
                      zoomable: true,
                      zoomPaths: photoPaths(draft),
                      identifier: "draft-photo-\(draft.position)")
            }
            if ingest.mode != "look" {
                Toggle("入库", isOn: binding.enabled).target().accessibilityIdentifier("ingest-enabled-\(draft.position)")
            }
            if binding.wrappedValue.enabled {
                if ingest.mode == "look" {
                    Breakdown(season: binding.season, slots: binding.slots,
                              accessibilityPrefix: "draft-\(draft.position)-") { key in
                        ingest.removeSlot(key, from: draft.id)
                    }
                } else {
                    if draft.recognitionFailed {
                        Text("单品识别失败，请重试或手动填写").note()
                    }
                    Fields(item: binding.item)
                }
            }
        }
    }

    private func photoPaths(_ draft: Ingest.Draft) -> [String] {
        [book.media.relativePath(for: draft.prepared.originalURL),
         book.media.relativePath(for: draft.prepared.previewURL)]
    }

    func close() {
        splitToggleTask?.cancel()
        splitToggleTask = nil
        ingest.reset()
        book.showingIngest = false
        book.reload()
    }
}

/// 全屏查看原图：按 original 路径加载较大边长；捏合/拖动分别累计基准值并收敛边界；
/// 画面任意处单击关闭、双击复位，工具栏关闭按钮带 VoiceOver 标签。
@MainActor
struct PreviewZoomPhoto: View {
    let payload: ZoomPhoto
    @EnvironmentObject var book: Catalog
    @Environment(\.dismiss) var dismiss
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ink.ignoresSafeArea()
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(zoom.simultaneously(with: pan))
                        .accessibilityLabel(payload.label)
                        .accessibilityIdentifier("zoom-image")
                        .acceptancePixels(image, zoomScale: scale)
                } else {
                    ProgressView().tint(Color.paper)
                }
            }
            // 单击关闭（黑底与图片都算，缩放与否都生效）；双击复位先挂，双击优先消歧，单击约延迟 0.25s。
            // 拖动/捏合仍由图片上的 simultaneously 手势处理，不会误触单击。
            .onTapGesture(count: 2) { reset() }
            .onTapGesture { dismiss() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("zoom-dismiss-tap")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityLabel("关闭大图")
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task(id: payload.id) {
            image = await book.image(paths: payload.paths, edge: 1800)
        }
    }

    private var zoom: some Gesture {
        MagnificationGesture()
            .onChanged { value in scale = ZoomMath.clampScale(baseScale, value) }
            .onEnded { _ in
                baseScale = scale
                if scale <= 1.02 { reset() }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = ZoomMath.clampOffset(CGSize(width: baseOffset.width + value.translation.width,
                                                     height: baseOffset.height + value.translation.height),
                                              scale: scale)
            }
            .onEnded { _ in baseOffset = offset }
    }

    private func reset() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
    }
}

struct ZoomPhoto: Identifiable {
    let id = UUID()
    let paths: [String]
    var label = "查看大图"
}

enum ZoomMath {
    static func clampScale(_ base: CGFloat, _ value: CGFloat) -> CGFloat {
        max(1, min(6, base * value))
    }

    static func clampOffset(_ offset: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 1 else { return .zero }
        let limit = 240 * (scale - 1)
        return CGSize(width: max(-limit, min(limit, offset.width)),
                      height: max(-limit, min(limit, offset.height)))
    }
}
