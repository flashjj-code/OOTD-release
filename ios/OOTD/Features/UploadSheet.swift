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
    }

    let store: LocalStore
    let media: MediaStore
    let keychain: KeychainStore
    let settingsProvider: @MainActor () -> LocalSettings
    var onSaved: (@MainActor (Int, Bool) -> Void)?

    @Published var preparing = false
    @Published var saving = false
    @Published var mode = ""
    @Published var drafts = [Draft]()
    @Published var image: UIImage?
    @Published var choose = false
    @Published var notice = ""
    @Published var failures = 0
    /// 识别链路的失败态：非空代表识图失败可「重新识别」，连续失败可「放弃识别」。
    @Published var recognitionProblem = ""
    @Published var recognitionAttempts = 0
    @Published private(set) var splitRecognitionFailed = false

    private(set) var prepared = [PreparedPhoto]()

    /// 测试注入：生产默认走 VisionFactory；单测用 mock 覆盖云端识图结果。
    var serviceOverride: VisionService?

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

    func prepare(_ picks: [PhotosPickerItem], camera: UIImage?, fixtureImages: [Data] = []) async {
        guard !preparing, drafts.isEmpty else { return }
        preparing = true
        notice = ""
        failures = 0
        recognitionProblem = ""
        recognitionAttempts = 0
        if makeService() == nil {
            recognitionProblem = "识图未开启，请在设置里开启识图"
        }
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
        let kind = await classify(result)
        preparing = false
        if kind == .unknown {
            if recognitionProblem.isEmpty {
                recognitionAttempts += 1
                recognitionProblem = "识别失败"
            }
            choose = true
        } else {
            recognitionProblem = ""
            await start(looks: kind == .look)
        }
    }

    /// 自动分类失败后：再试一次识别；两次都失败可放弃识别回到入口，也可以手动选去向。
    func retryRecognition() async {
        guard !preparing, !prepared.isEmpty, drafts.isEmpty else { return }
        choose = false
        preparing = true
        let kind = await classify(prepared)
        preparing = false
        if kind == .unknown {
            recognitionAttempts += 1
            recognitionProblem = "识别失败"
            choose = true
        } else {
            recognitionProblem = ""
            await start(looks: kind == .look)
        }
    }

    func abandonRecognition() {
        reset()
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

    func start(looks: Bool) async {
        guard !preparing, drafts.isEmpty, !prepared.isEmpty else { return }
        choose = false
        preparing = true
        defer { preparing = false }
        notice = ""
        recognitionProblem = ""
        let settings = settingsProvider()
        let service = makeService()
        if looks {
            mode = "look"
        } else if prepared.count == 1 {
            mode = "quick"
        } else {
            mode = "single"
        }
        guard let service else {
            recognitionProblem = "识图未开启，请在设置里开启识图"
            var rows = [Draft]()
            for (position, photo) in prepared.enumerated() {
                var draft = Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
                if looks { draft.slots = [Self.blankSlot()] }
                rows.append(draft)
            }
            if mode == "quick",
               let data = try? ImagePipeline.downsampledJPEG(url: prepared[0].previewURL, edge: 1200, quality: 0.82) {
                image = UIImage(data: data)
            }
            drafts = rows
            return
        }
        var rows = [Draft]()
        for (position, photo) in prepared.enumerated() {
            var draft = Draft(id: photo.id, prepared: photo, position: position, season: settings.season)
            let data = try? ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 1024, quality: 0.8)
            switch mode {
            case "look":
                if let data, let look = await service.recognizeLook(imageData: data) {
                    draft.slots = look.slots.map { slot in
                        Garment(localKey: UUID().uuidString.lowercased(),
                                id: nil,
                                layer: slot.layer,
                                layers: [slot.layer],
                                style_type: slot.styleType,
                                fit: slot.fit,
                                color_name: slot.colorName,
                                color_hex: slot.colorHex,
                                bbox: nil,
                                cutout_image_path: nil,
                                preview_image_path: nil,
                                thumb_image_path: nil,
                                cutout_status: nil,
                                slot_id: nil)
                    }
                    if let season = look.season, seasons.contains(season) { draft.season = season }
                } else {
                    draft.slots = [Self.blankSlot()]
                }
            case "quick", "single":
                if let data, let garment = await service.recognizeSingle(imageData: data) {
                    draft.item = Self.garment(garment)
                }
            default:
                break
            }
            rows.append(draft)
        }
        if mode == "quick", let data = try? ImagePipeline.downsampledJPEG(url: prepared[0].previewURL, edge: 1200, quality: 0.82) {
            image = UIImage(data: data)
        }
        drafts = rows
    }

    func toggleSplit() async {
        guard !preparing, mode == "quick" || mode == "single" || mode == "multi" else { return }
        let service = makeService()
        guard let service else {
            notice = "识图未开启，请在设置里开启识图"
            return
        }
        preparing = true
        defer { preparing = false }
        notice = ""
        splitRecognitionFailed = false
        if mode == "multi" {
            mode = prepared.count == 1 ? "quick" : "single"
            image = nil
            await recognize(mode, service: service)
        } else if prepared.count == 1 {
            mode = "multi"
            await recognize(mode, service: service)
        }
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
        splitRecognitionFailed = false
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
        choose = false
        notice = ""
        failures = 0
        recognitionProblem = ""
        recognitionAttempts = 0
        splitRecognitionFailed = false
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

    var body: some View {
        Menu {
            #if DEBUG && targetEnvironment(simulator)
            if AcceptanceFixture.scenario != nil {
                ForEach(1...3, id: \.self) { count in
                    Button("测试图片 \(count)") {
                        process([], image: nil, fixtureImages: AcceptanceFixture.photos(count))
                    }
                }
            } else {
                sourceActions
            }
            #else
            sourceActions
            #endif
        } label: {
            if busy {
                ProgressView().target()
            } else {
                Image(systemName: "plus").font(.system(size: 15, weight: .light)).foregroundStyle(Color.ink)
                    .frame(width: 34, height: 34)
                    .overlay(Circle().strokeBorder(Color.hairlineStrong, lineWidth: 1))
                    .target()
            }
        }
        .accessibilityLabel("添加照片")
        .accessibilityIdentifier("add-photos-menu")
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
        Button("拍照") {
            Task {
                guard UIImagePickerController.isSourceTypeAvailable(.camera),
                      await AVCaptureDevice.requestAccess(for: .video) else {
                    book.notify("未开启相机权限")
                    return
                }
                camera = true
            }
        }
        Button("相册") { library = true }
    }

    func process(_ picks: [PhotosPickerItem], image: UIImage?, fixtureImages: [Data] = []) {
        busy = true
        book.showingIngest = true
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
                        Text(ingest.mode == "look" ? "存为灵感" : "放进衣橱")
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
                    Button("重新识别") { Task { await ingest.retryRecognition() } }
                    if ingest.recognitionAttempts >= 2 {
                        Button("放弃识别", role: .destructive) {
                            ingest.abandonRecognition()
                            book.showingIngest = false
                        }
                    }
                case .split:
                    Button(ingest.mode == "multi" ? "关闭" : "拆多件", role: .destructive) {
                        Task { await ingest.toggleSplit() }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .fullScreenCover(item: $zoomPhoto) { payload in
                PreviewZoomPhoto(payload: payload)
                    .environmentObject(book)
            }
        }
        .interactiveDismissDisabled()
    }

    var header: some View {
        VStack {
            if ingest.preparing { ProgressView().accessibilityIdentifier("recognizing") }
            if ingest.mode != "look" && !ingest.drafts.isEmpty {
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
                if ingest.choose && ingest.recognitionAttempts > 0 {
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
            if ingest.choose {
                HStack {
                    Button("存为灵感") { Task { await ingest.start(looks: true) } }
                    Button("放进衣橱") { Task { await ingest.start(looks: false) } }
                    Button("取消") { close() }
                        .accessibilityIdentifier("ingest-destination-cancel")
                }
                .disabled(ingest.preparing)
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
