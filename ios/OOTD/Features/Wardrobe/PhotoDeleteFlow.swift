import SwiftUI
import PhotosUI
import AVFoundation
import UIKit

/// 拍合照删多件（规格 B3 的 App 内入口）：
/// 选/拍一张多件平铺合照 → `recognizeMulti` 拆件 → `PhotoDeleteMatcher` 每件匹配衣橱 →
/// 确认清单（1 个识别件 = 1 行，复用 `DeleteConfirmSheet`）→ 移出（`source: "photo"`）→ 最近删除。
/// - 识别中禁用关闭；识别失败给「重新识别 / 取消」。
/// - 验收模式（`--ootd-ui-acceptance multi-delete`）自动取夹具合照（`group_02.jpg` = `delete_01`），
///   识别走 `book.ingest.serviceOverride`（P3 的 `FixtureVision` 返回 3 件）。
@MainActor
struct PhotoDeleteFlow: View {
    enum Phase: Equatable {
        case source
        case recognizing
        case failed(String)
        case confirming
    }

    @EnvironmentObject var book: Catalog
    @Environment(\.dismiss) private var dismiss
    let onDeleted: (DeleteSubmitOutcome) -> Void
    /// 识别失败/不可用时「返回多选」：关闭拍合照流程并由衣橱进入普通多选（不阻断，保留原有多选选择）。
    let onFallbackToMultiSelect: () -> Void

    @State private var phase: Phase
    /// 临时文件账本：重试复用 prepared，取消/成功/失败退出清理旧图（④）。
    @State private var scratch = PhotoDeleteScratch()
    @State private var rows = [DeleteConfirmRow]()
    @State private var snapshotItems = [WardrobeItem]()
    @State private var thumbnails = [String: UIImage]()
    @State private var library = false
    @State private var selection = [PhotosPickerItem]()
    @State private var camera = false
    @State private var cameraFailure: PhotoDeleteCameraGate.Decision?
    @State private var visionSettings = false
    @State private var captured: UIImage?
    @State private var didAutoStart = false
    @State private var work: Task<Void, Never>?

    init(onDeleted: @escaping (DeleteSubmitOutcome) -> Void,
         onFallbackToMultiSelect: @escaping () -> Void = {}) {
        self.onDeleted = onDeleted
        self.onFallbackToMultiSelect = onFallbackToMultiSelect
        _phase = State(initialValue: Self.autoStarts ? .recognizing : .source)
    }

    private static var autoStarts: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return AcceptanceFixture.scenario != nil
        #else
        return false
        #endif
    }

    // 正式默认智谱与新清单夹具使用手选流程；自选服务、未启用和旧兼容夹具沿用原入口。
    private enum Route {
        case manual(VisionService)
        case legacy(VisionService?)
    }
    @State private var route: Route?

    private func initialRoute() -> Route {
        let service = visionService()
        #if DEBUG && targetEnvironment(simulator)
        if ["batch-delete", "batch-anchor", "batch-more-anchor", "batch-scroll"].contains(AcceptanceFixture.scenario ?? ""), let service { return .manual(service) }
        #endif
        guard let cloud = service as? CloudVisionClient, cloud.usesPresetRouting else { return .legacy(service) }
        return .manual(cloud)
    }

    var body: some View {
        switch route {
        case .manual(let service):
            BatchDeleteView(service:service, onDeleted:onDeleted)
        case .legacy:
            legacy
        case nil:
            ProgressView().onAppear {
                guard route == nil else { return }
                route = initialRoute()
            }
        }
    }

    private var legacy: some View {
        Group {
            switch phase {
            case .source:
                sourceView
            case .recognizing:
                recognizingView
            case .failed(let reason):
                failedView(reason)
            case .confirming:
                DeleteConfirmSheet(rows: rows,
                                   source: .photo,
                                   thumbnails: thumbnails,
                                   items: snapshotItems,
                                   onCancel: { dismiss() },
                                   onDeleted: { outcome in finish(outcome) })
            }
        }
        .sheet(isPresented: $visionSettings, onDismiss: { route = initialRoute() }) {
            SettingsView(visionOnly: true).environmentObject(book)
        }
        .cameraAccessAlert($cameraFailure)
        .photosPicker(isPresented: $library, selection: $selection, maxSelectionCount: 1, matching: .images)
        .onChange(of: selection) { loadSelection() }
        .fullScreenCover(isPresented: $camera, onDismiss: {
            if let image = captured {
                captured = nil
                launch { await start(with: image) }
            }
        }) {
            DeleteCamera { image in
                captured = image
                camera = false
            }
            .ignoresSafeArea()
        }
        .task { await autoStartIfNeeded() }
        .onDisappear { cleanup() }
        .interactiveDismissDisabled(phase == .recognizing)
    }

    // MARK: - 选图来源（生产）

    private var needsSetup: Bool {
        if case .legacy(nil) = route { return true }
        return false
    }

    private var sourceView: some View {
        VStack(alignment: .leading, spacing: 14) {
            topBar(closeEnabled: true)
            Spacer()
            if needsSetup {
                Button { visionSettings = true } label: {
                    Text(VisionFactory.setupHint(book.settings)).underline().target()
                }
            }
            Button {
                launch { await openCamera() }
            } label: {
                Text(AppLanguage.text("拍照"))
                    .font(Magazine.sans(12)).tracking(1.6).foregroundStyle(Color.paper)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.ink)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo-delete-camera")
            .disabled(needsSetup)

            Button {
                library = true
            } label: {
                Text(AppLanguage.text("从相册选"))
                    .font(Magazine.sans(12)).tracking(1.6).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .overlay(Rectangle().strokeBorder(Color.hairlineStrong, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo-delete-library")
            .disabled(needsSetup)

            Button { dismiss() } label: { Text(AppLanguage.text("取消")).target() }
                .font(Magazine.sans(11)).tracking(1.2).foregroundStyle(Color.captionInk)
                .accessibilityIdentifier("photo-delete-cancel")
            Spacer()
        }
        .paperPage()
    }

    private var recognizingView: some View {
        VStack(alignment: .leading, spacing: 14) {
            topBar(closeEnabled: false)
            Spacer()
            VStack(spacing: 12) {
                ProgressView().accessibilityIdentifier("photo-delete-recognizing")
                Text(AppLanguage.text("识别合照中…"))
                    .font(Magazine.sans(12)).tracking(0.8).foregroundStyle(Color.captionInk)
            }
            .frame(maxWidth: .infinity)
            Spacer()
        }
        .paperPage()
    }

    private func failedView(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            topBar(closeEnabled: true)
            Spacer()
            VStack(spacing: 12) {
                Text(reason.isEmpty ? AppLanguage.text("识别失败") : reason)
                    .font(Magazine.serif(15)).tracking(0.6).foregroundStyle(Color.ink)
                    .accessibilityIdentifier("photo-delete-failure")
                Button {
                    launch { await retry() }
                } label: {
                    Text(AppLanguage.text("重新识别"))
                        .font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.paper)
                        .frame(minWidth: 160, minHeight: 44)
                        .background(Color.ink)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo-delete-retry")
                Button {
                    onFallbackToMultiSelect()
                } label: {
                    Text(AppLanguage.text("返回多选"))
                        .font(Magazine.sans(11)).tracking(1.0).foregroundStyle(Color.ink)
                        .frame(minWidth: 160, minHeight: 44)
                        .overlay(Rectangle().strokeBorder(Color.hairlineStrong, lineWidth: 0.8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo-delete-fallback")
                Button { dismiss() } label: { Text(AppLanguage.text("取消")).target() }
                    .font(Magazine.sans(11)).tracking(1.2).foregroundStyle(Color.ink)
                    .accessibilityIdentifier("photo-delete-cancel")
            }
            .frame(maxWidth: .infinity)
            Spacer()
        }
        .paperPage()
    }

    private func topBar(closeEnabled: Bool) -> some View {
        HStack {
            Text(AppLanguage.text("拍照批量删除"))
                .font(Magazine.serif(26)).tracking(1.0).foregroundStyle(Color.ink)
            Spacer()
            Button { dismiss() } label: { Text(AppLanguage.text("关闭")).target() }
                .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.ink)
                .accessibilityIdentifier("photo-delete-close")
                .disabled(!closeEnabled)
                .opacity(closeEnabled ? 1 : 0.3)
        }
    }

    // MARK: - 选图与识别

    private func autoStartIfNeeded() async {
        #if DEBUG && targetEnvironment(simulator)
        guard AcceptanceFixture.scenario != nil, !didAutoStart else { return }
        didAutoStart = true
        let data = acceptancePhotoData()
        if let data, !data.isEmpty {
            await start(with: data)
        } else {
            phase = .failed(AppLanguage.text("识别失败"))
        }
        #else
        _ = didAutoStart
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    /// U6 用的合照夹具：`multi-delete` 对应 `group_02.jpg`（= `delete_01`）。
    /// 优先直接按文件名读夹具目录（不依赖 `AcceptanceFixture.photos` 的前缀取首张顺序），
    /// 读不到再退回统一入口，保证目录缺失时也能走占位图。
    private func acceptancePhotoData() -> Data? {
        if let dir = ProcessInfo.processInfo.environment["OOTD_ACCEPTANCE_FIXTURES"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("group_02.jpg")
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
        return AcceptanceFixture.photos(1).first
    }
    #endif

    private func launch(_ operation: @escaping @MainActor () async -> Void) {
        work?.cancel()
        work = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    private func loadSelection() {
        guard let pick = selection.first else { return }
        selection = []
        phase = .recognizing
        launch {
            guard let file = try? await pick.loadTransferable(type: PickedPhoto.self) else {
                guard !Task.isCancelled else { return }
                phase = .failed(AppLanguage.text("识别失败"))
                return
            }
            let url = file.url
            defer { try? FileManager.default.removeItem(at: url) }
            guard !Task.isCancelled else { return }
            do {
                let data = try Data(contentsOf: url)
                await start(with: data)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(AppLanguage.text("识别失败"))
            }
        }
    }

    private func openCamera() async {
        // 区分「此设备没有相机」与「用户拒绝/取消相机权限」，两者给出不同提示。
        let decision = await PhotoDeleteCameraGate.evaluate(
            isCameraAvailable: UIImagePickerController.isSourceTypeAvailable(.camera),
            requestAccess: { await AVCaptureDevice.requestAccess(for: .video) })
        guard !Task.isCancelled else { return }
        if decision != .allowed {
            cameraFailure = decision
            return
        }
        camera = true
    }

    private func start(with data: Data) async {
        phase = .recognizing
        do {
            let photo = try await scratch.prepareAsync(data: data, media: book.media)
            await recognize(using: photo)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(AppLanguage.text("识别失败"))
        }
    }

    private func start(with image: UIImage) async {
        phase = .recognizing
        do {
            let photo = try await scratch.prepareAsync(image: image, media: book.media)
            await recognize(using: photo)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(AppLanguage.text("识别失败"))
        }
    }

    /// 重试：复用已 prepared（不重复落临时三档、不留旧图孤儿）；仅无 prepared 时用原图字节重新 prepare。
    private func retry() async {
        phase = .recognizing
        do {
            if let photo = try await scratch.prepareForRetryAsync(media: book.media) {
                await recognize(using: photo)
            } else {
                guard !Task.isCancelled else { return }
                phase = .source
            }
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(AppLanguage.text("识别失败"))
        }
    }

    private func recognize(using photo: PreparedPhoto) async {
        guard !Task.isCancelled, scratch.prepared?.id == photo.id else { return }
        phase = .recognizing
        guard case .legacy(let service?) = route else {
            phase = .failed(AppLanguage.text("识图未开启，请在设置里开启识图"))
            return
        }
        let data = try? await ImagePipeline.downsampledJPEGAsync(url: photo.previewURL, edge: 1024, quality: 0.8)
        guard !Task.isCancelled, scratch.prepared?.id == photo.id else { return }
        guard let data else {
            phase = .failed(AppLanguage.text("识别失败"))
            return
        }
        if service is LocalServerVisionClient {
            phase = .failed(AppLanguage.text("本机识图不支持拍照批量删除，请切换云端识图"))
            return
        }
        let cloud = service as? CloudVisionClient
        let result: [RecognizedPiece]?
        if let cloud {
            result = await cloud.recognizePhotoDelete(imageData: data)
        } else {
            result = await service.recognizeMulti(imageData: data)
        }
        guard !Task.isCancelled, scratch.prepared?.id == photo.id else { return }
        guard let result, !result.isEmpty else {
            phase = .failed(AppLanguage.text("合照识别失败%@，请重试或检查图片", String(service.lastFailureStage.displayTag)))
            return
        }
        // ② 清单读取失败与「无匹配」区分：读失败 → 错误提示（可重试），不把读失败当空衣橱 → 全部「没找到这件」。
        let items: [WardrobeItem]
        do {
            items = try book.deleteCandidates()
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(AppLanguage.text(DeleteListNotice.readFailure))
            return
        }
        let newRows: [DeleteConfirmRow]
        if let cloud, cloud.usesPresetRouting {
            let confirmed = await PhotoConfirmationRun.run(pieces: result, items: items) { piece, ids in
                guard scratch.prepared?.id == photo.id else { return nil }
                return await comparison(data, piece: piece, ids: ids, items: items)
            } confirm: { jpeg, ids, deadline in
                guard scratch.prepared?.id == photo.id else { return nil }
                return await cloud.confirmPhoto(jpeg: jpeg, ids: ids, deadline: deadline)
            }
            guard !Task.isCancelled, scratch.prepared?.id == photo.id else { return }
            newRows = PhotoConfirmation.rows(pieces: result, items: items, confirmed: confirmed)
        } else {
            newRows = DeleteConfirmBuilder.photo(pieces: result, items: items)
        }
        guard !Task.isCancelled, scratch.prepared?.id == photo.id else { return }
        // 裁切缩略图：后台批量裁切（原图只解码一次），每个临时裁切文件读完即删（成功/失败路径都不留孤儿）。
        let thumbs = await scratch.croppedThumbnailsAsync(from: photo, pieces: result, media: book.media)
        guard !Task.isCancelled, scratch.prepared?.id == photo.id else { return }
        rows = newRows
        snapshotItems = items
        thumbnails = thumbs
        phase = .confirming
    }

    private func comparison(_ data: Data, piece: RecognizedPiece, ids: [String],
                            items: [WardrobeItem]) async -> Data? {
        guard let source = UIImage(data: data)?.cgImage else { return nil }
        let query: UIImage
        if piece.bbox.isEmpty {
            query = UIImage(cgImage: source)
        } else {
            let b = piece.bbox
            guard b.count == 4, b.allSatisfy({ $0.isFinite }) else { return nil }
            let w = Double(source.width), h = Double(source.height)
            let rect = CGRect(x: b[0]*w, y: b[1]*h, width: b[2]*w, height: b[3]*h)
            guard let crop = source.cropping(to: rect) else { return nil }
            query = UIImage(cgImage: crop)
        }
        var pictures = [query]
        let root = book.media.mediaRoot.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for id in ids {
            guard !Task.isCancelled, let item = items.first(where: { $0.id == id }) else { return nil }
            let url = book.media.url(for: item.previewImagePath).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(root),
                  let jpeg = try? await ImagePipeline.downsampledJPEGAsync(url: url, edge: 1024, quality: 0.8),
                  let picture = UIImage(data: jpeg) else { return nil }
            pictures.append(picture)
        }
        guard !Task.isCancelled else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 1024), format: format)
        return renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
            for (i, picture) in pictures.enumerated() {
                let x = CGFloat(i % 2 * 512), y = CGFloat(i / 2 * 512)
                let rect = CropBox.fittedImage(picture.size, in: CGSize(width: 488, height: 462))
                picture.draw(in: rect.offsetBy(dx: x + 12, dy: y + 44))
                UIColor.gray.setStroke()
                context.cgContext.stroke(CGRect(x: x, y: y, width: 511, height: 511))
                (String(i) as NSString).draw(at: CGPoint(x: x + 12, y: y + 2),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 34), .foregroundColor: UIColor.black])
            }
        }
    }

    /// 验收模式复用 `FixtureVision` 注入；生产走 `VisionFactory`（与 Ingest 同源，读最新设置与 Keychain）。
    private func visionService() -> VisionService? {
        if let override = book.ingest.serviceOverride { return override }
        return VisionFactory.make(settings: book.settings, keychain: book.keychain)
    }

    // MARK: - 收尾

    private func finish(_ outcome: DeleteSubmitOutcome) {
        cleanup()
        onDeleted(outcome)
    }

    /// 清理本次识别用的临时三档与裁切临时文件，避免孤儿文件（成功/取消/失败退出统一走这里，幂等）。
    private func cleanup() {
        work?.cancel()
        work = nil
        scratch.discard(media: book.media)
        rows = []
        snapshotItems = []
        thumbnails = [:]
    }
}

/// 拍合照识别期间的临时文件账本：重试复用已 prepared 的三档；重新 prepare/取消/成功/失败退出时清理旧图，
/// 裁切缩略图临时文件读完即删，保证任何路径都不留孤儿临时文件（④）。
@MainActor
final class PhotoDeleteScratch {
    private(set) var prepared: PreparedPhoto?
    private(set) var rawData: Data?

    init() {}

    /// 首次选图/拍照：先清掉可能残留的旧 prepared，再 prepare 新三档。
    @discardableResult
    func prepare(data: Data, media: MediaStore) throws -> PreparedPhoto {
        discardPrepared(media: media)
        rawData = data
        let photo = try ImagePipeline.prepare(data: data, store: media)
        prepared = photo
        return photo
    }

    @discardableResult
    func prepare(image: UIImage, media: MediaStore) throws -> PreparedPhoto {
        discardPrepared(media: media)
        rawData = nil
        let photo = try ImagePipeline.prepare(image: image, store: media)
        prepared = photo
        return photo
    }

    /// 重试：优先复用已 prepared（不重复落临时文件）；仅在没有 prepared 但有原图字节时重新 prepare。
    func prepareForRetry(media: MediaStore) throws -> PreparedPhoto? {
        if let prepared { return prepared }
        guard let data = rawData else { return nil }
        return try prepare(data: data, media: media)
    }

    // MARK: - 后台版本（拍合照流程使用；同步接口保留给单测与既有调用）

    /// 首次选图/拍照的后台 prepare：解码/去边/三档编码不占主线程。
    @discardableResult
    func prepareAsync(data: Data, media: MediaStore) async throws -> PreparedPhoto {
        discardPrepared(media: media)
        rawData = data
        let photo = try await ImagePipeline.prepareAsync(data: data, store: media)
        try keepIfActive(photo, media: media)
        return photo
    }

    @discardableResult
    func prepareAsync(image: UIImage, media: MediaStore) async throws -> PreparedPhoto {
        discardPrepared(media: media)
        rawData = nil
        let photo = try await ImagePipeline.prepareAsync(image: image, store: media)
        try keepIfActive(photo, media: media)
        return photo
    }

    private func keepIfActive(_ photo: PreparedPhoto, media: MediaStore) throws {
        if Task.isCancelled {
            media.removeFiles([photo.originalURL, photo.previewURL, photo.thumbURL].map { media.relativePath(for: $0) })
            throw CancellationError()
        }
        prepared = photo
    }

    /// 重试：优先复用已 prepared（不重复落临时文件）；仅无 prepared 时后台重新 prepare。
    func prepareForRetryAsync(media: MediaStore) async throws -> PreparedPhoto? {
        if let prepared { return prepared }
        guard let data = rawData else { return nil }
        return try await prepareAsync(data: data, media: media)
    }

    /// 识别件的裁切缩略图（后台批量裁切，原图只解码一次）：裁完读内存图并立刻清理临时文件。
    func croppedThumbnailsAsync(from photo: PreparedPhoto,
                                pieces: [RecognizedPiece],
                                media: MediaStore) async -> [String: UIImage] {
        let indices = pieces.indices.filter { !pieces[$0].bbox.isEmpty }
        let bboxes = indices.map { CropBox.clamp(pieces[$0].bbox) }
        let results = await ImagePipeline.cropBatch(originalURL: photo.originalURL, bboxes: bboxes)
        var thumbs = [String: UIImage]()
        for (index, result) in zip(indices, results) {
            guard case .success(let cropped) = result else { continue }
            if let image = UIImage(contentsOfFile: cropped.thumbURL.path) {
                thumbs["piece-\(index)"] = image
            }
            for url in [cropped.originalURL, cropped.previewURL, cropped.thumbURL] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return thumbs
    }

    /// 识别件的裁切缩略图：落临时裁切文件 → 解码成内存图 → 立刻清理裁切临时文件（成功/失败都不留）。
    func croppedThumbnails(from photo: PreparedPhoto, pieces: [RecognizedPiece], media: MediaStore) -> [String: UIImage] {
        var thumbs = [String: UIImage]()
        for (index, piece) in pieces.enumerated() where !piece.bbox.isEmpty {
            guard let cropped = try? ImagePipeline.crop(originalURL: photo.originalURL,
                                                         bbox: CropBox.clamp(piece.bbox),
                                                         store: media) else { continue }
            if let image = UIImage(contentsOfFile: cropped.thumbURL.path) {
                thumbs["piece-\(index)"] = image
            }
            media.removeFiles([cropped.originalURL, cropped.previewURL, cropped.thumbURL]
                .map { media.relativePath(for: $0) })
        }
        return thumbs
    }

    /// 取消/失败退出/成功提交后：清理 prepared 三档与内存引用（幂等）。
    func discard(media: MediaStore) {
        discardPrepared(media: media)
        rawData = nil
    }

    private func discardPrepared(media: MediaStore) {
        guard let prepared else { return }
        let paths = [prepared.originalURL, prepared.previewURL, prepared.thumbURL]
            .map { media.relativePath(for: $0) }
        media.removeFiles(paths)
        self.prepared = nil
    }
}

/// 相机准入判断（可单测）：区分「此设备没有可用相机」与「用户拒绝/取消相机权限」。
enum PhotoDeleteCameraGate {
    enum Decision: Equatable {
        case allowed
        case noCamera
        case denied
    }

    static func evaluate(isCameraAvailable: Bool, requestAccess: @escaping () async -> Bool) async -> Decision {
        guard isCameraAvailable else { return .noCamera }
        return await requestAccess() ? .allowed : .denied
    }

    static func failureMessage(for decision: Decision) -> String? {
        switch decision {
        case .allowed: return nil
        case .noCamera: return AppLanguage.text("此设备没有可用的相机")
        case .denied: return AppLanguage.text("未获得相机权限，请在系统设置里允许 OOTD 使用相机")
        }
    }
}

@MainActor
func openPermissionSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
}

extension View {
    func cameraAccessAlert(_ failure: Binding<PhotoDeleteCameraGate.Decision?>) -> some View {
        let message = failure.wrappedValue.flatMap(PhotoDeleteCameraGate.failureMessage(for:))
        return alert(message ?? "", isPresented: Binding(
            get: { failure.wrappedValue != nil },
            set: { if !$0 { failure.wrappedValue = nil } }
        )) {
            if failure.wrappedValue == .denied {
                Button(AppLanguage.text("permission.openSettings")) { openPermissionSettings() }
            }
            Button(AppLanguage.text("取消"), role: .cancel) {}
        }
    }
}

/// 拍合照删多件用的相机（复用系统 UIImagePickerController；不依赖 UploadSheet 的私有 Camera）。
private struct DeleteCamera: UIViewControllerRepresentable {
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
