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
    let onDeleted: (Int) -> Void

    @State private var phase: Phase
    @State private var prepared: PreparedPhoto?
    @State private var rawData: Data?
    @State private var rows = [DeleteConfirmRow]()
    @State private var snapshotItems = [WardrobeItem]()
    @State private var thumbnails = [String: UIImage]()
    @State private var library = false
    @State private var selection = [PhotosPickerItem]()
    @State private var camera = false
    @State private var captured: UIImage?
    @State private var didAutoStart = false

    init(onDeleted: @escaping (Int) -> Void) {
        self.onDeleted = onDeleted
        _phase = State(initialValue: Self.autoStarts ? .recognizing : .source)
    }

    private static var autoStarts: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return AcceptanceFixture.scenario != nil
        #else
        return false
        #endif
    }

    var body: some View {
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
                                   onDeleted: { count in finish(count) })
            }
        }
        .photosPicker(isPresented: $library, selection: $selection, maxSelectionCount: 1, matching: .images)
        .onChange(of: selection) { loadSelection() }
        .fullScreenCover(isPresented: $camera, onDismiss: {
            if let image = captured {
                captured = nil
                Task { await start(with: image) }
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

    private var sourceView: some View {
        VStack(alignment: .leading, spacing: 14) {
            topBar(closeEnabled: true)
            Text("选一张多件平铺合照，识别后逐件确认移出；移出的单品 30 天内可在「最近删除」找回")
                .font(Magazine.sans(11)).tracking(0.6).foregroundStyle(Color.captionInk)
            Spacer()
            Button {
                Task { await openCamera() }
            } label: {
                Text("拍照")
                    .font(Magazine.sans(12)).tracking(1.6).foregroundStyle(Color.paper)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.ink)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo-delete-camera")

            Button {
                library = true
            } label: {
                Text("从相册选择")
                    .font(Magazine.sans(12)).tracking(1.6).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .overlay(Rectangle().strokeBorder(Color.hairlineStrong, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo-delete-library")

            Button("取消") { dismiss() }
                .font(Magazine.sans(11)).tracking(1.2).foregroundStyle(Color.captionInk)
                .frame(minWidth: 44, minHeight: 44)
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
                Text("识别合照中…")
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
                Text(reason.isEmpty ? "识别失败" : reason)
                    .font(Magazine.serif(15)).tracking(0.6).foregroundStyle(Color.ink)
                    .accessibilityIdentifier("photo-delete-failure")
                Text("可以重新识别，或取消后用「多选」手动移出")
                    .font(Magazine.sans(11)).tracking(0.6).foregroundStyle(Color.captionInk)
                Button {
                    Task { await retry() }
                } label: {
                    Text("重新识别")
                        .font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.paper)
                        .frame(minWidth: 160, minHeight: 44)
                        .background(Color.ink)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo-delete-retry")
                Button("取消") { dismiss() }
                    .font(Magazine.sans(11)).tracking(1.2).foregroundStyle(Color.ink)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("photo-delete-cancel")
            }
            .frame(maxWidth: .infinity)
            Spacer()
        }
        .paperPage()
    }

    private func topBar(closeEnabled: Bool) -> some View {
        HStack {
            Text("拍合照删多件")
                .font(Magazine.serif(26)).tracking(1.0).foregroundStyle(Color.ink)
            Spacer()
            Button("关闭") { dismiss() }
                .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.ink)
                .frame(minWidth: 44, minHeight: 44)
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
            phase = .failed("识别失败")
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

    private func loadSelection() {
        guard let pick = selection.first else { return }
        selection = []
        phase = .recognizing
        Task {
            guard let file = try? await pick.loadTransferable(type: PickedPhoto.self) else {
                phase = .failed("识别失败")
                return
            }
            let url = file.url
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let data = try Data(contentsOf: url)
                await start(with: data)
            } catch {
                phase = .failed("识别失败")
            }
        }
    }

    private func openCamera() async {
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              await AVCaptureDevice.requestAccess(for: .video) else {
            phase = .failed("未开启相机权限")
            return
        }
        camera = true
    }

    private func start(with data: Data) async {
        phase = .recognizing
        rawData = data
        do {
            let photo = try ImagePipeline.prepare(data: data, store: book.media)
            prepared = photo
            await recognize(using: photo)
        } catch {
            phase = .failed("识别失败")
        }
    }

    private func start(with image: UIImage) async {
        phase = .recognizing
        rawData = nil
        do {
            let photo = try ImagePipeline.prepare(image: image, store: book.media)
            prepared = photo
            await recognize(using: photo)
        } catch {
            phase = .failed("识别失败")
        }
    }

    private func retry() async {
        if let rawData {
            await start(with: rawData)
        } else if let prepared {
            await recognize(using: prepared)
        } else {
            phase = .source
        }
    }

    private func recognize(using photo: PreparedPhoto) async {
        phase = .recognizing
        guard let service = visionService() else {
            phase = .failed("识图未开启，请在设置里开启识图")
            return
        }
        guard let data = try? ImagePipeline.downsampledJPEG(url: photo.previewURL, edge: 1024, quality: 0.8) else {
            phase = .failed("识别失败")
            return
        }
        let result = await service.recognizeMulti(imageData: data)
        guard let result, !result.isEmpty else {
            phase = .failed("识别失败")
            return
        }
        let items = book.store.wardrobeItems()
        let newRows = DeleteConfirmBuilder.photo(pieces: result, items: items)
        var thumbs = [String: UIImage]()
        for (index, piece) in result.enumerated() {
            guard let cropped = try? ImagePipeline.crop(originalURL: photo.originalURL,
                                                         bbox: CropBox.clamp(piece.bbox)) else { continue }
            if let image = UIImage(contentsOfFile: cropped.thumbURL.path) {
                thumbs["piece-\(index)"] = image
            }
            try? FileManager.default.removeItem(at: cropped.originalURL)
            try? FileManager.default.removeItem(at: cropped.previewURL)
            try? FileManager.default.removeItem(at: cropped.thumbURL)
        }
        rows = newRows
        snapshotItems = items
        thumbnails = thumbs
        phase = .confirming
    }

    /// 验收模式复用 `FixtureVision` 注入；生产走 `VisionFactory`（与 Ingest 同源，读最新设置与 Keychain）。
    private func visionService() -> VisionService? {
        if let override = book.ingest.serviceOverride { return override }
        return VisionFactory.make(settings: book.settings, keychain: book.keychain)
    }

    // MARK: - 收尾

    private func finish(_ count: Int) {
        cleanup()
        onDeleted(count)
    }

    /// 清理本次识别用的临时三档与裁切临时文件，避免孤儿文件。
    private func cleanup() {
        if let prepared {
            let paths = [prepared.originalURL, prepared.previewURL, prepared.thumbURL]
                .map { book.media.relativePath(for: $0) }
            book.media.removeFiles(paths)
            self.prepared = nil
        }
        rawData = nil
        rows = []
        snapshotItems = []
        thumbnails = [:]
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
