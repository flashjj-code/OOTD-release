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

/// 入库去向：只由当前页面决定（灵感页 → 灵感库，衣橱页 → 衣橱）。
///
/// 唯一例外是用户在 sheet 里显式点「拆多件」：那时保存路径改到衣橱并有 toast 说明（B9）。
enum IngestDestination: String, Equatable, Sendable {
    case look
    case wardrobe

    /// 入库 sheet 顶部的小标题。
    var title: String { self == .look ? "存进灵感库" : "存进衣橱" }
}

/// 「拆多件」开关的来源形态：关掉开关时回到来源，不能一律掉回单品（灵感页来的要回灵感表单）。
enum SplitOrigin: String, Equatable, Sendable {
    case look
    case quick
    case single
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
    }

    /// 识图未开启时的提示：**不算识别失败**，直接进手动表单、不弹窗（B9 第 6 点）。
    static let manualHint = "识图未开启，请在设置里开启识图"

    let store: LocalStore
    let media: MediaStore
    let keychain: KeychainStore
    let settingsProvider: @MainActor () -> LocalSettings
    var onSaved: (@MainActor (Int, Bool) -> Void)?
    /// 显式改去向时的 toast（例如灵感页点「拆多件」→「将存进衣橱」）。
    var onToast: (@MainActor (String) -> Void)?
    /// 本机「无人物的多件平铺」检测器：nil = 未启用（不做提示，只保留手动拆多件出口）。
    var multiFlatDetector: LocalMultiFlatDetector?

    @Published var preparing = false
    @Published var saving = false
    @Published var mode = ""
    @Published var drafts = [Draft]()
    @Published var image: UIImage?
    @Published var notice = ""
    @Published var failures = 0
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

    private(set) var prepared = [PreparedPhoto]()

    /// 测试注入：生产默认走 VisionFactory；单测用 mock 覆盖云端识图结果。
    var serviceOverride: VisionService?

    /// 保存去哪：拆多件（multi）一定进衣橱，其余跟随页面去向。
    var savesToWardrobe: Bool { destination == .wardrobe || mode == "multi" }

    /// 测试取首张待处理图的只读入口。
    func firstPreparedPhoto() -> PreparedPhoto? {
        prepared.first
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

    var canSave: Bool {
        guard !preparing, !saving, !drafts.isEmpty else { return false }
        let rows = drafts.filter(\.enabled)
        guard !rows.isEmpty else { return false }
        switch mode {
        case "look":
            return rows.allSatisfy { !$0.slots.isEmpty && $0.slots.allSatisfy(\.valid) }
        case "multi":
            return rows.allSatisfy { (1...12).contains($0.pieces.count) && $0.pieces.allSatisfy(\.valid) }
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
        preparing = true
        notice = ""
        failures = 0
        recognitionFailed = false
        recognitionProblem = ""
        recognitionAttempts = 0
        splitRecognitionFailed = false
        splitOrigin = nil
        splitHint = false
        image = nil
        if makeService() == nil { recognitionProblem = Self.manualHint }
        var result = [PreparedPhoto]()
        if let camera {
            do {
                result.append(try ImagePipeline.prepare(image: camera, store: media))
            } catch { failures += 1 }
        }
        #if DEBUG && targetEnvironment(simulator)
        for data in fixtureImages {
            do { result.append(try ImagePipeline.prepare(data: data, store: media)) }
            catch { failures += 1 }
        }
        #endif
        for pick in picks {
            do {
                guard let file = try await pick.loadTransferable(type: PickedPhoto.self) else {
                    failures += 1
                    continue
                }
                let url = file.url
                defer { try? FileManager.default.removeItem(at: url) }
                let photo = try ImagePipeline.prepare(url: url, store: media)
                result.append(photo)
            } catch {
                failures += 1
            }
        }
        guard !result.isEmpty else {
            preparing = false
            notice = "识图失败"
            return
        }
        prepared = result
        await recognizeDestination()
        preparing = false
    }

    /// 识别失败后重试：按同一去向重跑（衣橱页单张重新 classify，灵感页重新 recognizeLook）。
    func retryRecognition() async {
        guard !preparing, !prepared.isEmpty, drafts.isEmpty else { return }
        preparing = true
        recognitionFailed = false
        recognitionProblem = makeService() == nil ? Self.manualHint : ""
        notice = ""
        splitRecognitionFailed = false
        await recognizeDestination()
        preparing = false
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
        preparing = true
        defer { preparing = false }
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

    /// 按去向识别：灵感页只 `recognizeLook`；衣橱页单张先 `classify`（multi → 拆多件，item/look → 单品），
    /// 多张每张一件（现状）。`service == nil`（识图未开启）不分类、不报失败，直接进手动表单。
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
            switch await classify(prepared) {
            case .multi:
                await startMulti(service: service)
            case .unknown:
                markFailure()
            case .item, .look:
                await startItems(service: service)
            }
        }
    }

    /// 识别失败：头部显示 `识别失败`，弹「重新识别 / 放弃识别」；不清空已备好的照片，重试要用。
    private func markFailure() {
        recognitionFailed = true
        recognitionProblem = "识别失败"
        recognitionAttempts += 1
        drafts = []
        image = nil
    }

    /// 灵感表单：`recognizeLook` 返回 nil 视为识别失败；识图未开启只给空表单，不弹窗。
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
        for (position, photo) in prepared.enumerated() {
            var draft = Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
            let data = try? ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 1024, quality: 0.8)
            guard let data, let look = await service.recognizeLook(imageData: data) else {
                markFailure()
                return
            }
            draft.slots = look.slots.map { Self.slot($0) }
            if let season = look.season, seasons.contains(season) { draft.season = season }
            rows.append(draft)
        }
        drafts = rows
        await detectSplitHint()
    }

    /// 单品表单：多张时每张一件；`recognizeSingle` 返回 nil 只留空表单，不算识别失败。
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
            let data = try? ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 1024, quality: 0.8)
            if let data, let garment = await service.recognizeSingle(imageData: data) {
                draft.item = Self.garment(garment)
            }
            rows.append(draft)
        }
        drafts = rows
        loadQuickImage()
    }

    /// 衣橱页 `classify == .multi`：直接进拆多件预览（保存即进衣橱）。
    private func startMulti(service: VisionService) async {
        mode = "multi"
        splitOrigin = nil
        recognitionProblem = ""
        splitRecognitionFailed = false
        let settings = settingsProvider()
        drafts = prepared.enumerated().map { position, photo in
            Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
        }
        await recognize("multi", service: service)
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
        guard mode == "quick",
              let data = try? ImagePipeline.downsampledJPEG(url: prepared[0].previewURL, edge: 1200, quality: 0.82) else { return }
        image = UIImage(data: data)
    }

    /// 灵感页本机提示：检测器（可注入）说「无人物的多件平铺」时亮提示条；不自动改去向。
    private func detectSplitHint() async {
        guard destination == .look, mode == "look", prepared.count == 1,
              let detector = multiFlatDetector,
              let data = try? ImagePipeline.downsampledJPEG(url: prepared[0].previewURL, edge: 1024, quality: 0.8)
        else { return }
        splitHint = await detector.isMultiFlat(imageData: data)
    }

    func dismissSplitHint() {
        splitHint = false
    }

    /// 提示条上的「拆多件」：等同用户手动打开拆多件（去向变衣橱，有 toast 说明）。
    func acceptSplitHint() async {
        splitHint = false
        await toggleSplit()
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
            guard let data = try? ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 512, quality: 0.7) else {
                return .unknown
            }
            let kind = await service.classify(imageData: data)
            if kind == .unknown { return .unknown }
            if let seen, seen != kind { return .unknown }
            seen = kind
        }
        return seen ?? .unknown
    }

    /// 拆多件开关（灵感页、衣橱页单张都可用）：开 → multi + 多件识别；关 → 回到 `splitOrigin`。
    func toggleSplit() async {
        guard !preparing else { return }
        guard ["look", "quick", "single", "multi"].contains(mode) else { return }
        if mode == "multi" {
            let origin = splitOrigin ?? (prepared.count == 1 ? .quick : .single)
            preparing = true
            defer { preparing = false }
            splitOrigin = nil
            splitHint = false
            notice = ""
            splitRecognitionFailed = false
            image = nil
            if origin == .look {
                await startLook(service: makeService())
            } else {
                await startItems(service: makeService())
            }
            onToast?(origin == .look ? "将存为灵感" : "将存进衣橱")
            return
        }
        guard prepared.count == 1, let service = makeService() else {
            if makeService() == nil { notice = Self.manualHint }
            return
        }
        preparing = true
        defer { preparing = false }
        splitOrigin = SplitOrigin(rawValue: mode)
        splitHint = false
        notice = ""
        splitRecognitionFailed = false
        mode = "multi"
        await recognize("multi", service: service)
        onToast?("将存进衣橱")
    }

    func retrySplitRecognition() async {
        guard mode == "multi", splitRecognitionFailed, !preparing, let service = makeService() else { return }
        preparing = true
        defer { preparing = false }
        notice = ""
        splitRecognitionFailed = false
        await recognize(mode, service: service)
    }

    private func recognize(_ target: String, service: VisionService) async {
        var rows = drafts
        for index in rows.indices {
            let photo = rows[index].prepared
            guard let data = try? ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 1024, quality: 0.8) else { continue }
            if target == "multi" {
                if let pieces = await service.recognizeMulti(imageData: data) {
                    rows[index].pieces = pieces.map { piece in
                        var garment = Self.garment(RecognizedGarment(styleType: piece.styleType,
                                                                     fit: piece.fit,
                                                                     colorName: piece.colorName,
                                                                     colorHex: piece.colorHex,
                                                                     layers: piece.layers))
                        garment.bbox = CropBox.clamp(piece.bbox)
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
                rows[index].item = Self.garment(garment)
            }
        }
        drafts = rows
        if target == "multi", let first = drafts.first,
           let data = try? ImagePipeline.downsampledJPEG(url: first.prepared.previewURL, edge: 1200, quality: 0.82) {
            image = UIImage(data: data)
        }
    }

    func save() async {
        guard canSave else { return }
        saving = true
        notice = ""
        recognitionProblem = ""
        recognitionFailed = false
        splitRecognitionFailed = false
        splitHint = false
        splitOrigin = nil
        let isLook = mode == "look"
        defer { saving = false }
        var saved = 0
        do {
            for index in drafts.indices where drafts[index].enabled {
                let draft = drafts[index]
                switch mode {
                case "look":
                    saved += try saveLook(draft)
                case "multi":
                    saved += try savePieces(draft)
                default:
                    saved += try saveItem(item: draft.item, prepared: draft.prepared)
                }
            }
        } catch {
            notice = message(error)
            return
        }
        clearTemporary()
        drafts = []
        image = nil
        mode = ""
        prepared = []
        onSaved?(saved, isLook)
    }

    private func saveItem(item garment: Garment, prepared photo: PreparedPhoto) throws -> Int {
        var garment = garment
        Self.normalizeColor(&garment)
        guard garment.valid else { throw AppFailure.invalid }
        let id = UUID().uuidString.lowercased()
        let color = try ColorEngine.color(name: garment.color_name ?? "", hex: garment.color_hex)
        let staged = PreparedPhoto(id: id,
                                   originalURL: photo.originalURL,
                                   previewURL: photo.previewURL,
                                   thumbURL: photo.thumbURL)
        let paths = try media.finalize(prepared: staged)
        let draft = ItemDraft(id: id,
                              styleType: garment.style_type ?? "",
                              fit: garment.fit ?? "常规",
                              layers: garment.layers ?? [],
                              colorName: color.colorName,
                              colorHex: color.colorHex,
                              originalImagePath: paths.original,
                              previewImagePath: paths.preview,
                              thumbImagePath: paths.thumb)
        try store.insertItem(draft)
        return 1
    }

    private func savePieces(_ draft: Draft) throws -> Int {
        var count = 0
        for original in draft.pieces where original.valid {
            var piece = original
            Self.normalizeColor(&piece)
            guard let bbox = piece.bbox else { continue }
            let cropped = try ImagePipeline.crop(originalURL: draft.prepared.originalURL, bbox: bbox)
            let id = UUID().uuidString.lowercased()
            let color = try ColorEngine.color(name: piece.color_name ?? "", hex: piece.color_hex)
            let staged = PreparedPhoto(id: id,
                                       originalURL: cropped.originalURL,
                                       previewURL: cropped.previewURL,
                                       thumbURL: cropped.thumbURL)
            let paths = try media.finalize(prepared: staged)
            let item = ItemDraft(id: id,
                                 styleType: piece.style_type ?? "",
                                 fit: piece.fit ?? "常规",
                                 layers: piece.layers ?? [],
                                 colorName: color.colorName,
                                 colorHex: color.colorHex,
                                 originalImagePath: paths.original,
                                 previewImagePath: paths.preview,
                                 thumbImagePath: paths.thumb)
            try store.insertItem(item)
            count += 1
        }
        if count == 0 { throw AppFailure.invalid }
        return count
    }

    private func saveLook(_ draft: Draft) throws -> Int {
        guard !draft.slots.isEmpty else { throw AppFailure.invalid }
        let id = UUID().uuidString.lowercased()
        let staged = PreparedPhoto(id: id,
                                   originalURL: draft.prepared.originalURL,
                                   previewURL: draft.prepared.previewURL,
                                   thumbURL: draft.prepared.thumbURL)
        let paths = try media.finalize(prepared: staged)
        var slotDrafts = [SlotDraft]()
        for original in draft.slots where original.valid {
            var slot = original
            Self.normalizeColor(&slot)
            let color = try ColorEngine.color(name: slot.color_name ?? "", hex: slot.color_hex)
            slotDrafts.append(SlotDraft(id: UUID().uuidString.lowercased(),
                                        layer: slot.layer ?? "",
                                        styleType: slot.style_type ?? "",
                                        fit: slot.fit ?? "常规",
                                        colorName: color.colorName,
                                        colorHex: color.colorHex))
        }
        guard !slotDrafts.isEmpty else { throw AppFailure.invalid }
        let look = LookDraft(id: id,
                             season: draft.season,
                             coverImagePath: paths.original,
                             previewImagePath: paths.preview,
                             thumbImagePath: paths.thumb,
                             slots: slotDrafts)
        try store.insertLook(look)
        return 1
    }

    func reset() {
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

    private static func garment(_ value: RecognizedGarment) -> Garment {
        Garment(localKey: UUID().uuidString.lowercased(),
                id: nil,
                layer: nil,
                layers: value.layers,
                style_type: value.styleType,
                fit: value.fit,
                color_name: value.colorName,
                color_hex: value.colorHex,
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
                layers: [value.layer],
                style_type: value.styleType,
                fit: value.fit,
                color_name: value.colorName,
                color_hex: value.colorHex,
                bbox: nil,
                cutout_image_path: nil,
                preview_image_path: nil,
                thumb_image_path: nil,
                cutout_status: nil,
                slot_id: nil)
    }

    /// VLM 色名先按 ColorEngine 归一：预设色/同义词直接落标准 Hex，归不了保留原词并给最近预设色兜底。
    static func normalizeColor(_ garment: inout Garment) {
        let name = (garment.color_name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = ColorEngine.palette[name] {
            garment.color_name = name
            garment.color_hex = hex
            return
        }
        let validHex = (garment.color_hex ?? "").range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil
        if validHex && !name.isEmpty {
            garment.color_name = name
            return
        }
        if let preset = ColorEngine.presetName(name) {
            garment.color_name = preset
            garment.color_hex = ColorEngine.palette[preset]
            return
        }
        let near = ColorEngine.nearest(hex: validHex ? (garment.color_hex ?? "#808080") : "#808080")
        garment.color_name = name.isEmpty ? near.name : name
        garment.color_hex = ColorEngine.palette[near.name]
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

    /// 菜单两项文案（B9：随页面去向变，真机可读）。
    struct MenuTitles: Equatable {
        let camera: String
        let library: String
    }

    /// 纯函数：菜单文案只由去向决定，`DestinationTests` 直接断言，不依赖界面。
    static func menuTitles(for destination: IngestDestination) -> MenuTitles {
        switch destination {
        case .look:
            return MenuTitles(camera: "拍照存灵感", library: "从相册选灵感")
        case .wardrobe:
            return MenuTitles(camera: "拍单品", library: "从相册选单品")
        }
    }

    /// 验收模式的菜单文案（沿用现状：只给「测试图片 N」）。
    static func acceptanceTitles(count: Int = 3) -> [String] {
        guard count > 0 else { return [] }
        return (1...count).map { "测试图片 \($0)" }
    }

    var body: some View {
        Menu {
            #if DEBUG && targetEnvironment(simulator)
            if AcceptanceFixture.scenario != nil {
                ForEach(Array(Self.acceptanceTitles().enumerated()), id: \.offset) { row in
                    Button(row.element) {
                        process([], image: nil, fixtureImages: AcceptanceFixture.photos(row.offset + 1))
                    }
                }
            } else {
                sourceActions
            }
            #else
            sourceActions
            #endif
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
            // 去向提示的退化形态（手势被吞/减少动态效果）：加号底部的小箭头指向目标标签。
            .overlay(alignment: .bottom) {
                if let destination = book.addingDestination {
                    Image(systemName: destination == 0 ? "chevron.left" : "chevron.right")
                        .font(.system(size: 8, weight: .light))
                        .foregroundStyle(Color.ink)
                        .offset(y: 6)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel("添加照片")
        .accessibilityIdentifier("add-photos-menu")
        // 取加号位置给底栏连线用（B9 第 3 点）。
        .anchorPreference(key: AddPhotosAnchorKey.self, value: .bounds) { [.plus: $0] }
        // SwiftUI 的 Menu 没有展开/收起回调：点 label 时同步置位，由 Catalog 的定时任务清零。
        .simultaneousGesture(TapGesture().onEnded { book.flashAddingDestination() })
        .disabled(busy || book.ingest.preparing)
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

    @ViewBuilder private var sourceActions: some View {
        let titles = Self.menuTitles(for: book.addDestination)
        let identifier = book.addDestination == .look ? "add-photos-menu-inspiration" : "add-photos-menu-wardrobe"
        Button(titles.camera) {
            Task {
                guard UIImagePickerController.isSourceTypeAvailable(.camera),
                      await AVCaptureDevice.requestAccess(for: .video) else {
                    book.notify("未开启相机权限")
                    return
                }
                camera = true
            }
        }
        .accessibilityIdentifier(identifier)
        Button(titles.library) { library = true }
            .accessibilityIdentifier(identifier)
    }

    func process(_ picks: [PhotosPickerItem], image: UIImage?, fixtureImages: [Data] = []) {
        busy = true
        book.beginIngest()
        Task {
            await book.ingest.prepare(picks, camera: image, fixtureImages: fixtureImages)
            busy = false
        }
    }
}

@MainActor
struct UploadSheet: View {
    private enum Confirmation {
        case discard, retry, split
    }

    @EnvironmentObject var book: Catalog
    @EnvironmentObject var ingest: Ingest
    @State private var dragging = false
    @State private var confirmation: Confirmation?
    @State private var zoomPhoto: ZoomPhoto?

    private var showingConfirmation: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .discard: return "放弃未保存内容？"
        case .retry: return ingest.recognitionProblem
        case .split: return "拆多件"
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
        NavigationStack {
            VStack(spacing: 8) {
                header
                ScrollView {
                    LazyVStack(spacing: 16) {
                        if let image = ingest.image, ingest.mode == "quick" {
                            Button {
                                if let original = ingest.prepared.first {
                                    zoomPhoto = ZoomPhoto(paths: [book.media.relativePath(for: original.originalURL),
                                                                 book.media.relativePath(for: original.previewURL)],
                                                          label: "识别结果原图")
                                }
                            } label: {
                                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                            }
                            .accessibilityLabel("识别结果图片")
                        }
                        ForEach(ingest.drafts) { draft in
                            draftView(binding(for: draft))
                            Divider()
                        }
                    }
                }
                .scrollDisabled(dragging)
                .disabled(ingest.preparing)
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
                    .disabled(ingest.saving || ingest.preparing)
                }
            }
            .confirmationDialog(confirmationTitle,
                                isPresented: showingConfirmation,
                                titleVisibility: confirmation == .split && ingest.mode != "multi" ? .hidden : .visible,
                                presenting: confirmation) { action in
                switch action {
                case .discard:
                    Button("放弃", role: .destructive) { close() }
                case .retry:
                    // 失败即给两个出口（B9 第 2 点）：重新识别，或放弃识别进手动表单。
                    Button("重新识别") { Task { await ingest.retryRecognition() } }
                    Button("放弃识别", role: .destructive) { ingest.abandonRecognition() }
                case .split:
                    Button(ingest.mode == "multi" ? "关闭" : "拆多件", role: .destructive) {
                        Task { await ingest.toggleSplit() }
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
    }

    var header: some View {
        VStack(spacing: 6) {
            Text(ingest.savesToWardrobe ? "存进衣橱" : "存进灵感库")
                .font(Magazine.serif(12)).tracking(1.4)
                .foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("ingest-destination")
            if ingest.preparing { ProgressView().accessibilityIdentifier("recognizing") }
            if ingest.splitHint {
                HStack(spacing: 10) {
                    Text("这像是多件平铺合照，要拆多件存进衣橱吗？").note()
                    Button("拆多件") { Task { await ingest.acceptSplitHint() } }
                        .accessibilityIdentifier("ingest-split-action")
                    Button { ingest.dismissSplitHint() } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .light))
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("忽略提示")
                }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("ingest-split-hint")
            }
            if !ingest.drafts.isEmpty && (ingest.mode != "look" || ingest.prepared.count == 1) {
                Toggle("拆多件", isOn: Binding(get: { ingest.mode == "multi" }, set: { _ in confirmation = .split }))
                    .target()
                    .disabled(ingest.preparing || ingest.saving || (ingest.mode != "multi" && ingest.prepared.count > 1))
            }
            if !ingest.notice.isEmpty {
                HStack(spacing: 8) {
                    Text(ingest.notice).note()
                    if ingest.splitRecognitionFailed {
                        Button("重试识别") { Task { await ingest.retrySplitRecognition() } }
                            .disabled(ingest.preparing)
                    } else if ingest.mode != "look" && !ingest.drafts.isEmpty {
                        Button { Task { await ingest.save() } } label: { Text("重试").target() }
                    }
                }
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
