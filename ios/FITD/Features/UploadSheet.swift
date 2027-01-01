import SwiftUI
import PhotosUI
import AVFoundation
import UIKit

struct SavedLookSeasons {
    private var saved = Set<String>()

    mutating func insert(_ season: String) {
        saved.insert(season)
    }

    func message(current: String) -> String {
        let ordered = seasons.filter { saved.contains($0) }
        guard ordered.contains(where: { $0 != current }) else { return AppLanguage.text("已存为灵感") }
        let names = ordered.map { AppLanguage.text(labelFor($0)) }
        return AppLanguage.text("已存为灵感 · %@", names.joined(separator: AppLanguage.text("、")))
    }
}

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
        var editedSeason = false
        var typed: Bool {
            slots.contains { slot in
                let values = [slot.style_type, slot.color_name, slot.color_hex, slot.layer, slot.fit]
                return values.contains { !($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    || !(slot.layers ?? []).isEmpty
            }
        }
        var complete: Bool { !slots.isEmpty && slots.allSatisfy(\.valid) }
        var missing: String? {
            var names = [String]()
            if slots.contains(where: { !Garment.filled($0.style_type) }) { names.append("款式") }
            if slots.contains(where: { !Garment.filled($0.color_name) }) { names.append("颜色") }
            if slots.contains(where: { !Garment.filled($0.layer) && ($0.layers ?? []).isEmpty }) { names.append("分层") }
            return names.isEmpty ? nil : AppLanguage.text("请补全" + names.joined(separator: "、"))
        }
    }

    /// 识图未开启时的提示：**不算识别失败**，直接进手动表单、不弹窗（B9 第 6 点）。
    static var manualHint: String { AppLanguage.text(IngestFlowRules.manualHint) }

    let store: LocalStore
    let media: MediaStore
    let keychain: KeychainStore
    let settingsProvider: @MainActor () -> LocalSettings
    var saveNoticeSuffix = ""
    var onSaved: (@MainActor (Int, SavedLookSeasons?) -> Void)?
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
    @Published var notice = "" { didSet { saveFailed = false } }
    private(set) var saveFailed = false
    @Published private(set) var setupHint: String?
    @Published private(set) var loadingCount = 0
    @Published private(set) var retryingID: String?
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
        if mode == "look" {
            let rows = drafts.filter { $0.enabled || ($0.recognitionFailed && ($0.typed || expanded.contains($0.position))) }
            var hints = [String]()
            if max(queue.rows.count, drafts.count) == 1, let missing = rows.first?.missing { hints.append(missing) }
            if rows.contains(where: \.possibleOmissions) { hints.append(AppLanguage.text("可能有漏件")) }
            return hints.isEmpty ? nil : hints.joined(separator: AppLanguage.text("，"))
        }
        let fields: [Garment]
        if mode == "multi" {
            fields = drafts.filter(\.enabled).flatMap(\.pieces)
        } else {
            fields = drafts.filter {
                $0.enabled && $0.usesPresetRouting && !$0.recognitionFailed && $0.item.localKey != nil
            }.map(\.item)
        }
        var names = [String]()
        if fields.contains(where: { !Garment.filled($0.style_type) }) { names.append(AppLanguage.text("款式")) }
        if fields.contains(where: { !Garment.filled($0.layer) && ($0.layers ?? []).isEmpty }) { names.append(AppLanguage.text("功能层")) }
        if fields.contains(where: { !Garment.filled($0.color_name) }) { names.append(AppLanguage.text("颜色")) }
        var messages = names.isEmpty ? [] : [AppLanguage.text("请补填") + names.joined(separator: AppLanguage.text("、"))]
        if drafts.contains(where: { $0.enabled && $0.possibleOmissions }) { messages.append(AppLanguage.text("可能有漏件")) }
        return messages.isEmpty ? nil : messages.joined(separator: AppLanguage.text("，"))
    }

    var canSave: Bool {
        guard !preparing, !saving, !drafts.isEmpty else { return false }
        let rows = drafts.filter(\.enabled)
        guard !rows.isEmpty else { return false }
        switch mode {
        case "look":
            return !savableLooks.isEmpty
        case "multi":
            return rows.allSatisfy { row in
                (1...12).contains(row.pieces.count) && row.pieces.allSatisfy { $0.valid && $0.bbox?.count == 4 }
            }
        default:
            return rows.allSatisfy(\.item.valid)
        }
    }

    /// 新一次入库：清掉上一次的草稿与状态，并锁定本次去向（加号菜单打开 sheet 前调用）。
    func begin(destination: IngestDestination, photoCount: Int = 0) {
        reset()
        self.destination = destination
        if destination == .wardrobe { loadingCount = photoCount }
    }

    // MARK: - 入口

    /// 选图/拍照之后：按页面去向走识别，不再用 classify 决定去向。
    func prepare(_ picks: [PhotosPickerItem], camera: UIImage?, fixtureImages: [Data] = []) async {
        guard !preparing, !saving, drafts.isEmpty, queue.rows.isEmpty else { return }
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
        if destination == .look {
            var loaders = [Loader]()
            if let camera { loaders.append { [media] in try await ImagePipeline.prepareAsync(image: camera, store: media) } }
            #if DEBUG && targetEnvironment(simulator)
            for data in fixtureImages {
                loaders.append { [media] in try await ImagePipeline.prepareAsync(data: data, store: media) }
            }
            #endif
            for pick in picks {
                loaders.append { [media] in
                    guard let file = try await pick.loadTransferable(type: PickedPhoto.self) else { throw AppFailure.invalid }
                    defer { try? FileManager.default.removeItem(at: file.url) }
                    try Task.checkCancellation()
                    return try await ImagePipeline.prepareAsync(url: file.url, store: media)
                }
            }
            sources = Dictionary(uniqueKeysWithValues: loaders.enumerated().map { ($0.offset, $0.element) })
            queue.rows = loaders.indices.map { LookQueue.Row(id: $0) }
            await startLook(service: makeService())
            return
        }
        loadingCount = picks.count + fixtureImages.count + (camera == nil ? 0 : 1)
        if makeService() == nil { showSetupHint() }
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
        loadingCount = 0
        failures = failed
        prepareFailures = failed
        guard !result.isEmpty else {
            preparing = false
            recognitionFailed = false
            recognitionProblem = ""
            drafts = []
            notice = AppLanguage.text("图片载入失败")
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
        if lookBatch {
            guard !preparing, !saving, recognitionFailures > 0 else { return }
            for row in queue.rows { queue.retry(row.id); expanded.remove(row.id) }
            await startLook(service: makeService())
            return
        }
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
        guard !preparing, !saving, !prepared.isEmpty else { return }
        recognitionFailed = false
        recognitionProblem = ""
        recognitionAttempts = 0
        notice = ""
        splitRecognitionFailed = false
        splitOrigin = nil
        if lookBatch {
            for row in queue.rows {
                if case .failed = row.phase {
                    manual(row.id)
                    queue.set(row.id, .ready)
                    if let i = index(row.id) {
                        drafts[i].enabled = true
                        drafts[i].recognitionFailed = false
                    }
                }
            }
            summarize()
        } else { buildManualDrafts() }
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

    typealias Loader = @MainActor () async throws -> PreparedPhoto
    @Published private(set) var queue = LookQueue()
    @Published var expanded = Set<Int>()
    private var sources = [Int: Loader]()
    private var jobs = [Int: Task<Void, Never>]()
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var leaseToken: UUID?
    private var paused = false
    private var parallelLooks = false
    var lookBatch: Bool { mode == "look" && !queue.rows.isEmpty }
    // 载入失败的照片只有队列行，仍能重试。
    var hasUploadContent: Bool { lookBatch || !drafts.isEmpty }
    var savableLooks: [Draft] { drafts.filter { $0.enabled && $0.complete } }
    func lookIDsToSave(excluding skipped: Set<String>) -> Set<String> {
        Set(savableLooks.map(\.id)).subtracting(skipped)
    }

    func index(_ position: Int) -> Int? { drafts.firstIndex { $0.position == position } }

    var leftTitle: String {
        let unfinished = drafts.filter { !$0.complete && ($0.enabled || $0.typed) }.count
        let failed = drafts.filter { $0.recognitionFailed && !$0.typed }.count
        return AppLanguage.lookReminder(failed: failed, loadFailed: prepareFailures, unfinished: unfinished)
    }

    private func startLook(service: VisionService?) async {
        mode = "look"
        splitOrigin = nil
        if queue.rows.isEmpty {
            for (i, photo) in prepared.enumerated() {
                queue.rows.append(.init(id: i, phase: .queued))
                drafts.append(Draft(id: photo.id, prepared: photo, position: i, enabled: false, season: settingsProvider().season))
            }
        }
        let current = session
        parallelLooks = service.map { useBatch($0) } ?? false
        startJobs()
        while current == session, let job = jobs.values.first { await job.value }
    }

    func retry(_ id: Int) {
        guard !saving, !paused, let phase = queue[id], phase.finished, phase != .ready else { return }
        expanded.remove(id)
        queue.retry(id)
        startJobs()
    }

    func manual(_ id: Int) {
        guard !saving, let i = index(id), case .failed = queue[id] else { return }
        if drafts[i].slots.isEmpty { drafts[i].slots = [Self.blankSlot()] }
        expanded.insert(id)
        recognitionFailed = false
    }

    func update(_ draft: Draft) {
        guard !saving, let i = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        var next = draft
        if lookBatch {
            guard queue[draft.position]?.finished == true else { return }
            if next.season != drafts[i].season { next.editedSeason = true }
            reconcileLook(&next)
        }
        drafts[i] = next
        if lookBatch && !preparing && !saveFailed { summarize(alert: false) }
    }

    private func reconcileLook(_ draft: inout Draft) {
        if draft.recognitionFailed && draft.complete {
            draft.recognitionFailed = false
            queue.set(draft.position, .ready)
        }
        draft.enabled = !draft.slots.isEmpty && !draft.recognitionFailed
    }

    private func startJobs() {
        notice = ""
        recognitionFailed = false
        recognitionProblem = ""
        preparing = true
        if leaseToken == nil {
            let token = UUID()
            leaseToken = token
            lease = UIApplication.shared.beginBackgroundTask(withName: "Look import") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.leaseToken == token else { return }
                    self.interruptLooks()
                }
            }
        }
        pump()
    }

    private func pump() {
        guard !paused else { return }
        let width = parallelLooks ? 2 : 1
        while let row = queue.take(width: width) {
            let client = row.phase == .recognizing ? makeService() : nil
            jobs[row.id] = Task { @MainActor in
                guard self.queue.owns(row) else { return }
                if row.phase == .loading {
                    let photo = try? await self.sources[row.id]?()
                    guard self.queue.owns(row) else {
                        if let photo { self.clean(photo) }
                        return
                    }
                    if let photo {
                        self.sources[row.id] = nil
                        self.prepared.append(photo)
                        self.drafts.append(Draft(id: photo.id, prepared: photo, position: row.id,
                                                 enabled: false, season: self.settingsProvider().season))
                        self.drafts.sort { $0.position < $1.position }
                        self.queue.set(row.id, .queued)
                    } else { self.queue.set(row.id, .loadFailed) }
                } else if let i = self.index(row.id) {
                    let photo = self.drafts[i].prepared
                    let result = await self.lookResult(photo, client)
                    guard self.queue.owns(row) else { return }
                    self.finish(row.id, result, client)
                }
                self.jobs[row.id] = nil
                self.pump()
            }
        }
        if !queue.busy {
            endLease()
            preparing = false
            summarize()
            let text = failures == 0 ? AppLanguage.text("vo.done") : AppLanguage.text("vo.done.part", String(failures))
            UIAccessibility.post(notification: .announcement, argument: text)
        }
    }

    private func finish(_ id: Int, _ result: RecognizedLook?, _ client: VisionService?) {
        guard let i = index(id) else { return }
        var draft = drafts[i]
        if let result {
            if !draft.typed {
                draft.slots = result.slots.map { Self.slot($0) }
                draft.possibleOmissions = result.possibleOmissions
            }
            if !draft.editedSeason, let season = result.season, seasons.contains(season) { draft.season = season }
        } else if let client {
            if draft.typed && !draft.recognitionFailed {
                expanded.insert(id)
                if draft.complete {
                    queue.set(id, .ready)
                    return
                }
            }
            draft.enabled = false
            draft.recognitionFailed = true
            drafts[i] = draft
            queue.set(id, .failed(AppLanguage.text("识别失败%@", client.lastFailureStage.displayTag)))
            if queue.busy {
                UIAccessibility.post(notification: .announcement, argument: AppLanguage.text("vo.fail", String(id + 1)))
            }
            return
        } else {
            if draft.slots.isEmpty { draft.slots = [Self.blankSlot()] }
            showSetupHint()
        }
        draft.enabled = true
        draft.recognitionFailed = false
        drafts[i] = draft
        queue.set(id, .ready)
    }

    private func summarize(alert: Bool = true) {
        prepareFailures = queue.rows.filter { $0.phase == .loadFailed }.count
        recognitionFailures = drafts.filter { $0.recognitionFailed }.count
        failures = prepareFailures + recognitionFailures
        recognitionFailed = false
        recognitionProblem = setupHint ?? ""
        notice = recognitionFailures > 0 ? AppLanguage.text("部分图片识别失败")
            : prepareFailures > 0 ? AppLanguage.text("部分图片载入失败") : ""
        if recognitionFailures > 0, recognitionFailures == queue.rows.count, case .failed(let message) = queue.rows.first?.phase {
            notice = ""
            recognitionProblem = message
            recognitionFailed = alert && expanded.isEmpty
            if recognitionFailed { recognitionAttempts += 1 }
        }
    }

    private func endLease() {
        leaseToken = nil
        if lease != .invalid { UIApplication.shared.endBackgroundTask(lease); lease = .invalid }
    }

    func interruptLooks() {
        guard lookBatch, preparing, !paused else { return }
        paused = true
        queue.interrupt(networkFailure: AppLanguage.text("识别失败%@", VisionFailureStage.network.displayTag))
        for row in queue.rows {
            if case .failed = row.phase, let i = index(row.id) { drafts[i].recognitionFailed = true }
        }
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        endLease()
        if UIApplication.shared.applicationState == .active { resumeLooks() }
    }

    func resumeLooks() {
        guard paused else { return }
        paused = false
        startJobs()
    }

    private func clean(_ photo: PreparedPhoto) {
        media.removeFiles([photo.originalURL, photo.previewURL, photo.thumbURL].map { media.relativePath(for: $0) })
    }

    private func resetLooks() {
        queue = LookQueue()
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        endLease()
        paused = false
        sources.removeAll()
        expanded.removeAll()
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
            showSetupHint()
            buildManualDrafts(looks: false)
            return
        }
        recognitionProblem = ""
        let season = settingsProvider().season
        let current = session
        drafts = []
        for (position, photo) in prepared.enumerated() {
            var draft = Draft(id: photo.id, prepared: photo, position: position, season: season)
            let result = await recognizeItem(photo, service: service)
            guard current == session, !Task.isCancelled else { return }
            applyRecognition(result, to: &draft, original: .blank, service: service)
            drafts.append(draft)
        }
        summarizeItems(service)
        loadQuickImage()
    }

    private func showSetupHint() {
        setupHint = VisionFactory.setupHint(settingsProvider())
        recognitionProblem = setupHint ?? ""
    }

    func resumeAfterSettings() async {
        guard setupHint != nil, !saving, !preparing else { return }
        guard let service = makeService() else { showSetupHint(); return }
        setupHint = nil
        recognitionProblem = ""
        notice = ""
        if lookBatch {
            for row in queue.rows where row.phase == .ready { queue.set(row.id, .queued) }
            await startLook(service: service)
        } else {
            await recognizeExisting(drafts.map(\.id), service: service)
        }
    }

    func retryItem(_ id: String) async {
        guard !preparing, !saving, mode == "single" || mode == "quick",
              drafts.contains(where: { $0.id == id && $0.recognitionFailed }) else { return }
        guard let service = makeService() else { showSetupHint(); return }
        await recognizeExisting([id], service: service)
    }

    private func recognizeExisting(_ ids: [String], service: VisionService) async {
        let current = session
        preparing = true
        defer {
            if session == current {
                preparing = false
                retryingID = nil
            }
        }
        for id in ids {
            guard let original = drafts.first(where: { $0.id == id }) else { continue }
            retryingID = id
            let result = await recognizeItem(original.prepared, service: service)
            guard current == session, !Task.isCancelled else { return }
            guard let i = drafts.firstIndex(where: { $0.id == id && $0.prepared.id == original.prepared.id }) else { continue }
            var latest = drafts[i]
            applyRecognition(result, to: &latest, original: original.item, service: service)
            drafts[i] = latest
        }
        summarizeItems(service)
    }

    private func recognizeItem(_ photo: PreparedPhoto, service: VisionService) async -> RecognizedGarment? {
        guard let data = try? await ImagePipeline.downsampledJPEGAsync(url: photo.previewURL, edge: 1024, quality: 0.8),
              !Task.isCancelled, prepared.contains(where: { $0.id == photo.id }) else { return nil }
        return await service.recognizeSingle(imageData: data)
    }

    private func applyRecognition(_ result: RecognizedGarment?, to draft: inout Draft,
                                  original: Garment, service: VisionService) {
        guard let result else {
            draft.recognitionFailed = true
            return
        }
        var item = Self.garment(result)
        let entered = draft.item
        if entered.style_type != original.style_type || Garment.filled(entered.style_type) { item.style_type = entered.style_type }
        if entered.fit != original.fit || Garment.filled(entered.fit) { item.fit = entered.fit }
        if entered.color_name != original.color_name || entered.color_hex != original.color_hex
            || Garment.filled(entered.color_name) || Garment.filled(entered.color_hex) {
            item.color_name = entered.color_name
            item.color_hex = entered.color_hex
        }
        if entered.layer != original.layer || entered.layers != original.layers
            || Garment.filled(entered.layer) || !(entered.layers ?? []).isEmpty {
            item.layer = entered.layer
            item.layers = entered.layers
        }
        draft.item = item
        draft.usesPresetRouting = (service as? CloudVisionClient)?.usesPresetRouting == true
        draft.recognitionFailed = false
    }

    private func summarizeItems(_ service: VisionService) {
        recognitionFailures = drafts.filter(\.recognitionFailed).count
        failures = prepareFailures + recognitionFailures
        recognitionProblem = ""
        notice = ""
        if recognitionFailures > 0 && recognitionFailures == drafts.count {
            recognitionProblem = AppLanguage.text("单品识别失败%@，请重试或手动填写", service.lastFailureStage.displayTag)
        } else if recognitionFailures > 0 {
            notice = AppLanguage.text("部分单品识别失败，请逐项重试或手动填写")
        } else if prepareFailures > 0 {
            notice = AppLanguage.text("部分图片载入失败")
        }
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
        guard !saving, let index = drafts.firstIndex(where: { $0.id == draftID }),
              !lookBatch || queue[drafts[index].position]?.finished == true,
              let slot = drafts[index].slots.firstIndex(where: { $0.selfKey == key }) else { return }
        var draft = drafts[index]
        draft.slots.remove(at: slot)
        if lookBatch { reconcileLook(&draft) }
        else if draft.slots.isEmpty { draft.enabled = false }
        drafts[index] = draft
        if lookBatch && !preparing { summarize(alert: false) }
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
            notice = AppLanguage.text(blocked)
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
        if let toast = plan.toast { onToast?(AppLanguage.text(toast)) }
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
            notice = AppLanguage.text("本机识图不支持一图多件，请切换云端识图")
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
                    notice = AppLanguage.text("识别失败，请手动调整裁切框")
                }
            } else if let garment = await service.recognizeSingle(imageData: data) {
                rows[index].usesPresetRouting = (service as? CloudVisionClient)?.usesPresetRouting == true
                rows[index].item = Self.garment(garment)
            }
        }
    }

    func duplicateCandidates() -> (candidates: [SamePhotoCheck.Candidate], crops: [String: SamePhotoCheck.Crop], existing: [URL]) {
        let wardrobe = mode != "look" && SimilarPhotoCheck.approvedCalibration != nil
            ? store.wardrobeItems() : []
        var candidates = [SamePhotoCheck.Candidate]()
        var crops = [String: SamePhotoCheck.Crop]()
        for draft in drafts where draft.enabled && (mode != "look" || draft.complete) {
            let source = UUID()
            func candidate(_ key: String, piece: Garment) -> SamePhotoCheck.Candidate {
                .init(key: key, source: source, thumbnail: draft.prepared.thumbURL,
                      preview: draft.prepared.previewURL, excludedExisting: [],
                      similarReferences: mode == "look" ? [] : SimilarPhotoCheck.references(for: piece, items: wardrobe, media: media))
            }
            if mode == "multi" {
                for (index, piece) in draft.pieces.enumerated() {
                    guard let box = piece.bbox, box.count == 4, piece.valid else { continue }
                    let key = draft.id + "/" + String(index)
                    candidates.append(candidate(key, piece: piece))
                    crops[key] = .init(original: draft.prepared.originalURL, box: box)
                }
            } else {
                candidates.append(candidate(draft.id, piece: draft.item))
            }
        }
        let paths = mode == "look"
            ? store.allLooks().map(\.thumbImagePath)
            : store.wardrobeItems().map(\.thumbImagePath)
        let existing = paths.filter { !$0.isEmpty }.map { media.url(for: $0) }
        return (candidates, crops, existing)
    }

    func save(excluding skipped: Set<String> = [], duplicateTimedOut: Bool = false) async {
        guard canSave else { return }
        let current = session
        saving = true
        defer { if current == session { saving = false } }
        await presentFeedback()
        guard current == session else { return }
        notice = ""
        recognitionProblem = ""
        recognitionFailed = false
        let isLook = mode == "look"
        // 验收注入（P7 U13）：仅验收模式下、本次启动第一次保存生效一次；生产恒为 nil。
        let fault = AcceptanceSaveFailureHook.consume()
        var captured = [CaptureService.CapturedRow]()
        var savedDrafts = [String: String]()
        let selected = lookIDsToSave(excluding: skipped)
        var saved = 0
        var savedSeasons = SavedLookSeasons()
        do {
            for index in drafts.indices where drafts[index].enabled {
                let draft = drafts[index]
                guard !skipped.contains(draft.id) else { continue }
                switch mode {
                case "look":
                    guard selected.contains(draft.id) else { continue }
                    let id = try capture.saveLook(slots: draft.slots,
                                                  season: draft.season,
                                                  from: draft.prepared,
                                                  fault: fault)
                    savedDrafts[id] = draft.id
                    savedSeasons.insert(draft.season)
                    captured.append(CaptureService.CapturedRow(kind: .look, ids: [id]))
                    saved += 1
                case "multi":
                    // 先在后台把本件各裁切框批量裁好（原图只解码一次、不占主线程），
                    // 再走原有同步事务落盘/插库（内容跳过与整批回滚语义不变）。
                    let pieces = draft.pieces.enumerated().compactMap { index, piece in
                        skipped.contains(draft.id + "/" + String(index)) ? nil : piece
                    }
                    guard !pieces.isEmpty else { continue }
                    let preCropped = await capture.preCropPieces(pieces, from: draft.prepared)
                    let result = try capture.savePieces(pieces, from: draft.prepared,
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
            if isLook && !residuals.isEmpty {
                // 回滚本身失败时，按刚刚提交的库主键排除仍然存在的行，重试不重复插入。
                let retained = Set(store.allLooks().compactMap { savedDrafts[$0.id] })
                if !retained.isEmpty { removeLooks(retained) }
            }
            if let rollback = error as? CaptureRollbackFailure {
                residuals.append(contentsOf: rollback.residuals)
            }
            notice = residuals.isEmpty
                ? AppLanguage.text("保存失败，未写入任何内容")
                : AppLanguage.text("保存失败，有 %@ 项未能回滚，请检查后重试", String(residuals.count))
            saveFailed = true
            UIAccessibility.post(notification: .announcement, argument: notice)
            return
        }
        let outcome = IngestFlowRules.saveOutcome(success: true)
        if outcome.clearSnapshots { workspace.removeAll() }
        if outcome.clearOrigin { splitOrigin = nil }
        if outcome.clearHint { splitHint = false }
        splitRecognitionFailed = false
        saveNoticeSuffix = duplicateTimedOut ? AppLanguage.text("dup.timeout") : ""
        defer { saveNoticeSuffix = "" }
        if lookBatch {
            let omitted = drafts.filter { !$0.recognitionFailed && !$0.enabled }
            // 仅在整批写入成功后清理用户跳过的照片，失败或未填完的行继续留在队列中。
            removeLooks(Set(savableLooks.map(\.id)).union(omitted.map(\.id)))
            if !queue.rows.isEmpty { summarize(alert: false) }
        }
        if !lookBatch {
            if !queue.rows.isEmpty || isLook { resetLooks() }
            clearTemporary()
            drafts = []
            image = nil
            mode = ""
            prepared = []
        }
        if saved == 0 && !skipped.isEmpty {
            onToast?(AppLanguage.text("没有存入") + saveNoticeSuffix)
        } else {
            onSaved?(saved, isLook ? savedSeasons : nil)
        }
    }

    private func removeLooks(_ ids: Set<String>) {
        let removed = drafts.filter { ids.contains($0.id) }
        let positions = Set(removed.map(\.position))
        removed.forEach { clean($0.prepared) }
        queue.rows.removeAll { positions.contains($0.id) }
        expanded.subtract(positions)
        drafts.removeAll { ids.contains($0.id) }
        prepared.removeAll { ids.contains($0.id) }
    }

    /// 无 UI 的保存逻辑统一在 `CaptureService`（规格 B2 / 228，5.2 归 P3），这里只负责计数与状态。
    private var capture: CaptureService { CaptureService(store: store, media: media) }

    func reset() {
        resetLooks()
        wardrobeImport?.cancel()
        wardrobeImport = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        session = UUID()
        setupHint = nil
        loadingCount = 0
        retryingID = nil
        preparing = false
        saving = false
        clearTemporary()
        drafts = []
        image = nil
        mode = ""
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
    @State private var cameraFailure: PhotoDeleteCameraGate.Decision?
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
            return MenuTitles(camera: AppLanguage.text("拍照"), library: AppLanguage.text("从相册选"))
        case .wardrobe:
            return MenuTitles(camera: AppLanguage.text("拍照"), library: AppLanguage.text("从相册选"))
        }
    }

    /// 验收模式的菜单文案（沿用现状：只给「测试图片 N」）。
    static func acceptanceTitles(count: Int = 3) -> [String] {
        guard count > 0 else { return [] }
        return (1...count).map { AppLanguage.text("测试图片 %@", String($0)) }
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
        .accessibilityLabel(AppLanguage.text("添加照片"))
        .accessibilityIdentifier("add-photos-menu")
        // 取加号位置给底栏连线用（B9 第 3 点）。
        .anchorPreference(key: AddPhotosAnchorKey.self, value: .bounds) { [.plus: $0] }
        .disabled(busy || book.ingest.preparing)
        .popover(isPresented: $sourceMenu, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            sourceMenuContent
        }
        .cameraAccessAlert($cameraFailure)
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
            let decision = await PhotoDeleteCameraGate.evaluate(
                isCameraAvailable: UIImagePickerController.isSourceTypeAvailable(.camera),
                requestAccess: { await AVCaptureDevice.requestAccess(for: .video) })
            guard decision == .allowed else {
                cameraFailure = decision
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
        book.beginIngest(photoCount: picks.count + fixtureImages.count + (image == nil ? 0 : 1))
        book.ingest.launchRecognition {
            await book.ingest.prepare(picks, camera: image, fixtureImages: fixtureImages)
            busy = false
        }
    }
}

@MainActor
struct UploadSheet: View {
    private enum Confirmation {
        case discard, retry, partial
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
    @State private var duplicateTask: Task<Void, Never>?
    @State private var duplicateMatches = [String: [SamePhotoCheck.Match]]()
    @State private var duplicateInputs = [SamePhotoCheck.Candidate]()
    @State private var duplicateCrops = [String: SamePhotoCheck.Crop]()
    @State private var skipped = Set<String>()
    @State private var duplicateCheckFailed = false
    @State private var duplicateTimedOut = false
    @State private var revealDuplicate: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene
    @State private var dragging = false
    @State private var confirmation: Confirmation?
    @State private var zoomPhoto: ZoomPhoto?
    @State private var visionSettings = false
    @State private var splitToggleTask: Task<Void, Never>?

    private var showingConfirmation: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .partial: return ingest.leftTitle
        case .discard: return AppLanguage.text("放弃未保存内容？")
        case .retry: return ingest.recognitionProblem
        case .split: return AppLanguage.text("一图多件")
        case nil: return ""
        }
    }

    /// 按 draft.id 解析 Binding：ForEach 对 drafts 做的下标投影 Binding 在 drafts 被清空/缩短后
    /// 仍会被 SwiftUI 按旧 index 读取，导致 Array 下标越界（EXC_BREAKPOINT / SIGTRAP）。
    /// 这里改成按 id 查找：读不到时回退到渲染时的 draft 快照，写回只写仍然存在的那个 index。
    private func binding(for draft: Ingest.Draft) -> Binding<Ingest.Draft> {
        Binding(
            get: { ingest.drafts.first { $0.id == draft.id } ?? draft },
            set: { ingest.update($0) }
        )
    }

    var body: some View {
        if let model = ingest.wardrobeImport {
            WardrobeImportView(model:model)
        } else {
            existingForm
                .sheet(isPresented: $visionSettings, onDismiss: {
                    ingest.launchRecognition { await ingest.resumeAfterSettings() }
                }) {
                    SettingsView(visionOnly: true).environmentObject(book)
                }
        }
    }

    private struct DuplicateDraft: Equatable {
        let id: String
        let source: String
        let enabled: Bool
        let item: Garment
        let pieces: [Garment]
        let slots: [Garment]
        let season: String
    }

    private var duplicateDrafts: [DuplicateDraft] {
        ingest.drafts.map {
            DuplicateDraft(id: $0.id, source: $0.prepared.id, enabled: $0.enabled,
                           item: $0.item, pieces: $0.pieces, slots: $0.slots, season: $0.season)
        }
    }

    private func invalidateDuplicates() {
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateMatches = [:]
        duplicateInputs = []
        duplicateCrops = [:]
        skipped = []
        duplicateCheckFailed = false
        duplicateTimedOut = false
        revealDuplicate = nil
    }

    // UI6 只在查重工作实际进入替身后才检查保存按钮。禁用仍由原业务条件决定。
    #if DEBUG && targetEnvironment(simulator)
    @State private var acceptanceScanRunning = false

    private func acceptanceScanDelay() async {
        guard ProcessInfo.processInfo.arguments.contains("--fitd-ui-acceptance"),
              ProcessInfo.processInfo.environment["FITD_WALK_DELAY_DUPLICATE"] == "1",
              !Task.isCancelled else { return }
        acceptanceScanRunning = true
        defer { acceptanceScanRunning = false }
        await SamePhotoCheck.acceptanceDelay()
    }
    #endif

    private func checkDuplicates() {
        guard duplicateTask == nil, ingest.canSave else { return }
        let (candidates, crops, existing) = ingest.duplicateCandidates()
        let inputs = duplicateDrafts
        let mode = ingest.mode
        duplicateTask = Task {
            #if DEBUG && targetEnvironment(simulator)
            let result = await SamePhotoCheck.scan(candidates, crops: crops, against: existing) {
                await self.acceptanceScanDelay()
            }
            #else
            let result = await SamePhotoCheck.scan(candidates, crops: crops, against: existing,
                                                  beforeWork: SamePhotoCheck.acceptanceDelay)
            #endif
            guard !Task.isCancelled else { return }
            guard inputs == duplicateDrafts, mode == ingest.mode else { invalidateDuplicates(); return }
            duplicateTask = nil
            duplicateCheckFailed = result.failed
            duplicateTimedOut = result.timedOut
            duplicateMatches = result.matches
            duplicateInputs = candidates
            duplicateCrops = crops
            revealDuplicate = candidates.first { result.matches[$0.key] != nil }?.key
            if result.matches.isEmpty && !result.failed { await ingest.save(duplicateTimedOut: result.timedOut) }
        }
    }

    private func duplicateMatch(_ key: String) -> SamePhotoCheck.Match? {
        duplicateMatches[key]?.first { $0.priorKey.map { !skipped.contains($0) } ?? true }
    }

    private func comparisonPreview(_ thumbnail: URL) -> URL {
        let rows = ingest.mode == "look"
            ? ingest.store.allLooks().map { ($0.thumbImagePath, $0.previewImagePath) }
            : ingest.store.wardrobeItems().map { ($0.thumbImagePath, $0.previewImagePath) }
        guard let row = rows.first(where: { ingest.media.url(for: $0.0) == thumbnail }),
              !row.1.isEmpty else { return thumbnail }
        return ingest.media.url(for: row.1)
    }

    private func duplicateMessage(_ hit: SamePhotoCheck.Match) -> String {
        if ingest.lookBatch, let prior = hit.priorKey, let draft = ingest.drafts.first(where: { $0.id == prior }) {
            return AppLanguage.text("dup.batch", String(draft.position + 1))
        }
        return hit.photoIndex.map { AppLanguage.text("dup.batch", String($0)) }
            ?? AppLanguage.text(hit.similar != nil ? "dup.similar" : ingest.mode == "look" ? "dup.same.look" : "dup.same.closet")
    }

    @ViewBuilder private func duplicateRows(for draft: Ingest.Draft) -> some View {
        ForEach(duplicateInputs.filter { $0.key == draft.id || $0.key.hasPrefix(draft.id + "/") }, id: \.key) { candidate in
            if let hit = duplicateMatch(candidate.key) {
                VStack(alignment: .leading) {
                    Text(duplicateMessage(hit)).note().id("duplicate-" + candidate.key)
                    if let reference = hit.similar ?? hit.reference.map({
                        SimilarPhotoCheck.Reference(title: draft.item.displayTitle, preview: comparisonPreview($0))
                    }) {
                        let crop = duplicateCrops[candidate.key]
                        let newURL = crop?.original ?? candidate.preview
                        DuplicateComparison(newImage: UIImage(contentsOfFile: newURL.path),
                                            crop: crop?.box, newURL: newURL,
                                            newTitle: draft.item.displayTitle, existing: reference, existingCrop: hit.referenceCrop,
                                            existingLabel: hit.priorKey != nil ? "本次照片" : ingest.mode == "look" ? "灵感库已有" : "衣橱已有",
                                            lookPhotoNumber: ingest.mode == "look" ? draft.position + 1 : nil)
                    }
                    Picker(AppLanguage.text("dup.group.look", String(draft.position + 1)), selection: Binding(
                        get: { !skipped.contains(candidate.key) },
                        set: { keep in
                            if keep { skipped.remove(candidate.key) }
                            else { skipped.insert(candidate.key) }
                            skipped = skipped.filter { self.duplicateMatch($0) != nil }
                        }
                    )) {
                        Text(AppLanguage.text("dup.keep")).tag(true)
                        Text(AppLanguage.text("dup.drop")).tag(false)
                    }.pickerStyle(.segmented).accessibilityIdentifier("duplicate-choice-" + candidate.key)
                }
            }
        }
    }

    private var dropsAll: Bool {
        !duplicateInputs.isEmpty && duplicateInputs.allSatisfy { skipped.contains($0.key) }
    }

    private func requestCheckedSave() {
        guard duplicateTask == nil, ingest.canSave else { return }
        if !duplicateMatches.isEmpty {
            let all = dropsAll
            Task {
                await ingest.save(excluding: skipped, duplicateTimedOut: duplicateTimedOut)
                if all && !ingest.hasUploadContent { close() }
            }
        } else if duplicateCheckFailed { Task { await ingest.save() } }
        else { checkDuplicates() }
    }

    private var saveTitle: String {
        if dropsAll {
            return AppLanguage.text(ingest.lookBatch && !ingest.leftTitle.isEmpty ? "dup.drop" : "关闭")
        }
        if ingest.savesToWardrobe { return AppLanguage.text("放进衣橱") }
        let count = ingest.lookIDsToSave(excluding: skipped).count
        return ingest.queue.rows.count > 1 && count > 0
            ? AppLanguage.text("dup.save.look", String(count)) : AppLanguage.text("存为灵感")
    }

    private var lookProgress: some View {
        let queue = ingest.queue
        let count = queue.rows.count
        return VStack(spacing: 4) {
            if ingest.preparing {
                let title = count > 1
                    ? AppLanguage.text(queue.loading ? "up.loading.count" : "识别中 %@/%@", String(queue.completed), String(count))
                    : AppLanguage.text(queue.loading ? "up.loading" : "识别中")
                Text(title)
                    .note().accessibilityIdentifier(queue.loading ? "look-loading" : "recognizing")
            } else if ingest.recognitionFailures > 0 && ingest.recognitionFailures == count {
                Button { confirmation = .retry } label: { Text(ingest.recognitionProblem).note().target() }
                if let missing = ingest.missingFields { Text(missing).note() }
            } else {
                let message = [ingest.notice, ingest.missingFields ?? "", ingest.setupHint == nil ? ingest.recognitionProblem : ""]
                    .filter { !$0.isEmpty }.joined(separator: AppLanguage.text("，"))
                if !message.isEmpty { Text(message).note().multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            }
            ProgressView(value: Double(queue.completed), total: Double(max(1, count)))
                .tint(Color.ink).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func lookRow(_ row: LookQueue.Row) -> some View {
        let solo = ingest.queue.rows.count == 1
        let draft = ingest.drafts.first { $0.position == row.id }
        let vertical = solo || typeSize.isAccessibilitySize
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 4) {
            layout {
                Group {
                    if let draft {
                        Photo(paths: [book.media.relativePath(for: draft.prepared.previewURL)],
                              ratio: solo ? 1.3 : 1, zoomable: true, zoomPaths: photoPaths(draft),
                              identifier: "draft-photo-\(row.id)")
                            .accessibilityLabel(AppLanguage.text("放大照片 %@", String(row.id + 1)))
                    } else {
                        Color.canvas.aspectRatio(solo ? 1.3 : 1, contentMode: .fit)
                            .overlay { Image(systemName: "photo").foregroundStyle(Color.captionInk) }
                    }
                }.frame(width: solo ? nil : 88)
                lookStatus(row, draft, solo)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let draft {
                let value = binding(for: draft)
                duplicateRows(for: draft)
                if !skipped.contains(draft.id) && row.phase.finished && ((solo && row.phase == .ready) || ingest.expanded.contains(row.id)) {
                    Breakdown(season: value.season, slots: value.slots,
                              accessibilityPrefix: "draft-\(row.id)-", expandFirst: draft.recognitionFailed,
                              showUnrecognized: true) { key in
                        ingest.removeSlot(key, from: draft.id)
                    }
                }
            }
        }
    }

    @ViewBuilder private func lookStatus(_ row: LookQueue.Row, _ draft: Ingest.Draft?, _ solo: Bool) -> some View {
        let prefix = AppLanguage.text("vo.row", String(row.id + 1)) + AppLanguage.text("，")
        switch row.phase {
        case .ready:
            if let draft, !solo {
                Button {
                    if !ingest.expanded.insert(row.id).inserted { ingest.expanded.remove(row.id) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AppLanguage.text("up.count", String(draft.slots.count))).font(Magazine.serif(17))
                            if let missing = draft.missing { Text(missing).foregroundStyle(.red) }
                            else {
                                let titles = draft.slots.map(\.displayTitle).joined(separator: AppLanguage.text("、"))
                                Text(AppLanguage.text(labelFor(draft.season)) + " · " + titles)
                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2).foregroundStyle(Color.captionInk)
                            }
                        }
                        Spacer()
                        Image(systemName: ingest.expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(skipped.contains(draft.id)).accessibilityIdentifier("look-summary-\(row.id)")
            }
        case .failed(let text):
            VStack(alignment: .leading, spacing: 0) {
                Text(text).foregroundStyle(.red).accessibilityLabel(prefix + text)
                if !solo, let draft, draft.typed || ingest.expanded.contains(row.id), let missing = draft.missing {
                    Text(missing).foregroundStyle(.red)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { failureActions(row.id) }
                    VStack(alignment: .leading) { failureActions(row.id) }
                }
            }
        case .loadFailed:
            VStack(alignment: .leading, spacing: 0) {
                Text(AppLanguage.text("图片载入失败")).foregroundStyle(.red).accessibilityLabel(prefix + AppLanguage.text("图片载入失败"))
                Button { ingest.retry(row.id) } label: { Text(AppLanguage.text("重试")).target() }.accessibilityLabel(AppLanguage.text("vo.reload", String(row.id + 1)))
            }
        default:
            let key = row.phase == .waiting ? "等待" : row.phase == .loading ? "up.loading" :
                      row.phase == .queued ? "等待识别" : "识别中"
            let title = AppLanguage.text(key)
            HStack {
                if row.phase == .loading || row.phase == .recognizing { ProgressView() }
                Text(title)
            }.accessibilityElement(children: .ignore).accessibilityLabel(prefix + title)
        }
    }

    @ViewBuilder private func failureActions(_ id: Int) -> some View {
        Button { ingest.retry(id) } label: {
            Text(AppLanguage.text("重新识别")).target()
        }.accessibilityLabel(AppLanguage.text("vo.again", String(id + 1)))
        Button {
            if ingest.expanded.contains(id) { ingest.expanded.remove(id) }
            else { ingest.manual(id) }
        } label: { Text(AppLanguage.text("自己填")).target() }.accessibilityLabel(AppLanguage.text("vo.self", String(id + 1)))
    }

    private var existingForm: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if !ingest.lookBatch || !typeSize.isAccessibilitySize { header }
                if ingest.mode != "look" && duplicateMatches.count > 1 {
                    let key = duplicateMatches.values.joined().contains(where: { $0.similar != nil }) ? "dup.many.closet" : "dup.many.same"
                    Text(AppLanguage.text(key, String(duplicateMatches.count))).note()
                }
                if duplicateCheckFailed {
                    HStack {
                        Text(AppLanguage.text("dup.failed"))
                        Button(AppLanguage.text("重试")) { checkDuplicates() }
                    }
                }
                let scrollInset: CGFloat = ingest.mode == "look" ? 0 : 16
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 16) {
                            if ingest.lookBatch && typeSize.isAccessibilitySize { header }
                            if ingest.mode == "quick", !ingest.drafts.isEmpty { quickPreview }
                            if ingest.lookBatch {
                                ForEach(ingest.queue.rows) { row in
                                    VStack(spacing: 16) {
                                        lookRow(row)
                                        Divider()
                                    }.id(row.id)
                                }
                            } else {
                                ForEach(ingest.drafts) { draft in
                                    VStack(spacing: 16) {
                                        draftView(binding(for: draft))
                                        duplicateRows(for: draft)
                                        Divider()
                                    }.id(draft.id)
                                }
                                if ingest.loadingCount > 0 {
                                    placeholders(0..<ingest.loadingCount, text: AppLanguage.text("up.loading"))
                                } else if ingest.preparing, ingest.mode == "single", ingest.drafts.count < ingest.prepared.count {
                                    placeholders(ingest.drafts.count..<ingest.prepared.count, text: AppLanguage.text("识别中"))
                                }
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
                    // 衣橱识别时关闭命中测试，灵感允许先查看已完成的行。
                    .allowsHitTesting((!ingest.preparing || ingest.lookBatch) && duplicateTask == nil)
                    .task(id: revealDuplicate) {
                        guard let key = revealDuplicate,
                              let draft = ingest.drafts.first(where: { key == $0.id || key.hasPrefix($0.id + "/") })
                        else { return }
                        if ingest.lookBatch { scroll.scrollTo(draft.position, anchor: .top) }
                        else { scroll.scrollTo(draft.id, anchor: .top) }
                        await Task.yield()
                        guard !Task.isCancelled, let hit = duplicateMatch(key) else { return }
                        scroll.scrollTo("duplicate-" + key, anchor: .top)
                        UIAccessibility.post(notification: .announcement, argument: duplicateMessage(hit))
                    }
                }
                if ingest.hasUploadContent {
                    Button {
                        if ingest.lookBatch && !ingest.leftTitle.isEmpty && duplicateMatches.isEmpty {
                            confirmation = .partial
                        } else { requestCheckedSave() }
                    } label: {
                        Group {
                            if ingest.saving { ProgressView().tint(Color.paper).accessibilityLabel(AppLanguage.text("vo.saving.look")) }
                            else { Text(saveTitle).font(Magazine.sans(12)).tracking(2.4).foregroundStyle(Color.paper) }
                        }.frame(maxWidth: .infinity).padding(.vertical, 15).background(Color.ink)
                    }
                    .accessibilityIdentifier("ingest-save")
                    #if DEBUG && targetEnvironment(simulator)
                    .accessibilityValue(acceptanceScanRunning && duplicateTask != nil ? "duplicate-check-running" : "")
                    #endif
                    .disabled(!ingest.canSave || duplicateTask != nil)
                    .opacity(ingest.canSave || ingest.saving ? 1 : 0.4)
                }
            }
            .paperPage()
            .onDisappear { duplicateTask?.cancel() }
            .onChange(of: duplicateDrafts) { _, _ in
                if !ingest.saving { invalidateDuplicates() }
            }
            .onChange(of: ingest.mode) { _, _ in invalidateDuplicates() }
            .disabled(ingest.saving)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("关闭")) {
                        duplicateTask?.cancel()
                        duplicateTask = nil
                        if !ingest.preparing && !ingest.hasUploadContent { close() } else { confirmation = .discard }
                    }
                    .accessibilityIdentifier("ingest-close")
                    // D06：识别中确认，保存中禁止关闭（规则与 harness 共用同一口径）。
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
                case .partial:
                    Button(AppLanguage.text("up.other", String(ingest.savableLooks.count))) { requestCheckedSave() }
                case .discard:
                    Button(AppLanguage.text("放弃"), role: .destructive) { close() }
                case .retry:
                    // 失败即给两个出口（B9 第 2 点）：重新识别，或放弃识别进手动表单。
                    Button(AppLanguage.text("重新识别")) { ingest.launchRecognition { await ingest.retryRecognition() } }
                    Button(AppLanguage.text("放弃识别"), role: .destructive) { ingest.abandonRecognition() }
                case .split(let closing):
                    Button(closing ? AppLanguage.text("关闭") : AppLanguage.text("一图多件"), role: .destructive) {
                        requestSplitToggle()
                    }
                }
                Button(AppLanguage.text("取消"), role: .cancel) {}
            }
            .overlay(alignment: .top) {
                if ingest.lookBatch && !book.toast.isEmpty {
                    Text(book.toast).font(.caption).foregroundStyle(Color.paper)
                        .padding(10).background(Color.ink).allowsHitTesting(false)
                }
            }
            .onChange(of: scene) {
                if scene == .active { ingest.resumeLooks() }
            }
            .onChange(of: ingest.recognitionFailed, initial: true) {
                guard ingest.recognitionFailed, confirmation == nil else { return }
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
                                                  label: AppLanguage.text("识别结果原图"))
                        }
                    } label: {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                    .accessibilityLabel(AppLanguage.text("识别结果图片"))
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
                        .accessibilityLabel(ingest.previewFailed ? AppLanguage.text("图片载入失败") : AppLanguage.text("图片载入中"))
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
        invalidateDuplicates()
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

    private func placeholders(_ range: Range<Int>, text: String) -> some View {
        ForEach(range, id: \.self) { index in
            HStack {
                ProgressView()
                Text(text).note()
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .accessibilityIdentifier("wardrobe-placeholder-\(index)")
            Divider()
        }
    }

    var header: some View {
        VStack(spacing: 6) {
            Text(ingest.savesToWardrobe ? AppLanguage.text("存进衣橱") : AppLanguage.text("存进灵感库"))
                .font(Magazine.serif(12)).tracking(1.4)
                .foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("ingest-destination")
            if let hint = ingest.setupHint {
                Button { visionSettings = true } label: { Text(hint).note().target() }
                    .disabled(ingest.preparing || duplicateTask != nil)
            }
            if ingest.lookBatch {
                lookProgress
            } else {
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
                    Toggle(AppLanguage.text("一图多件"), isOn: Binding(
                        get: { ingest.mode == "multi" },
                        set: { _ in confirmation = .split(closing: ingest.mode == "multi") }
                    ))
                        .target()
                        .disabled(ingest.preparing || ingest.saving || (ingest.mode != "multi" && ingest.prepared.count > 1))
                }
                if !ingest.notice.isEmpty && !(ingest.setupHint != nil && ingest.notice == Ingest.manualHint) {
                    HStack(spacing: 8) {
                        Text([ingest.notice, ingest.missingFields].compactMap { $0 }.joined(separator: AppLanguage.text("，"))).note()
                        if ingest.splitRecognitionFailed {
                            Button { ingest.launchRecognition { await ingest.retrySplitRecognition() } } label: { Text(AppLanguage.text("重试识别")).target() }
                                .disabled(ingest.preparing)
                        } else if ingest.saveFailed && !ingest.drafts.isEmpty {
                            Button { requestCheckedSave() } label: { Text(AppLanguage.text("重试")).target() }
                        }
                    }
                } else if ingest.mode == "multi", ingest.drafts.contains(where: { row in
                    row.enabled && row.pieces.contains { $0.bbox == nil }
                }) {
                    Text([AppLanguage.text("请手动调整未定位的裁切框"), ingest.missingFields].compactMap { $0 }.joined(separator: AppLanguage.text("，"))).note()
                } else if let missing = ingest.missingFields {
                    Text(missing).note()
                } else if ingest.setupHint == nil && !ingest.recognitionProblem.isEmpty {
                    if ingest.recognitionFailed {
                        Button { confirmation = .retry } label: {
                            Text(ingest.recognitionProblem).note().target()
                        }
                        .accessibilityHint(AppLanguage.text("查看识别操作"))
                    } else {
                        Text(ingest.recognitionProblem).note()
                    }
                } else if ingest.failures > 0 && ingest.drafts.isEmpty && !ingest.preparing {
                    Text(AppLanguage.text("重试")).note()
                }
            }
        }
    }

    @ViewBuilder
    func draftView(_ binding: Binding<Ingest.Draft>) -> some View {
        let draft = binding.wrappedValue
        if ingest.mode == "multi", let image = ingest.image {
            Toggle(AppLanguage.text("入库"), isOn: binding.enabled).target().accessibilityIdentifier("ingest-enabled-\(draft.position)")
            if binding.wrappedValue.enabled {
                MultiCropEditorView(pieces: binding.pieces, dragging: $dragging, image: image) {
                    zoomPhoto = ZoomPhoto(paths: photoPaths(draft), label: AppLanguage.text("识别结果原图"))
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
                Toggle(AppLanguage.text("入库"), isOn: binding.enabled).target().accessibilityIdentifier("ingest-enabled-\(draft.position)")
                if draft.recognitionFailed {
                    HStack {
                        Text(AppLanguage.text("单品识别失败，请重试或手动填写")).note()
                        if ingest.retryingID == draft.id { ProgressView() }
                        else {
                            Button {
                                ingest.launchRecognition { await ingest.retryItem(draft.id) }
                            } label: { Text(AppLanguage.text("重新识别")).target() }
                            .disabled(ingest.preparing)
                        }
                    }
                }
            }
            if binding.wrappedValue.enabled {
                if ingest.mode == "look" {
                    Breakdown(season: binding.season, slots: binding.slots,
                              accessibilityPrefix: "draft-\(draft.position)-") { key in
                        ingest.removeSlot(key, from: draft.id)
                    }
                } else {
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
                    Button(AppLanguage.text("关闭")) { dismiss() }
                        .accessibilityLabel(AppLanguage.text("关闭大图"))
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
    var label = AppLanguage.text("查看大图")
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
