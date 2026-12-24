import SwiftUI
import PhotosUI
import AVFoundation
import UIKit.UIGestureRecognizerSubclass

extension View {
    func batchAction(_ tint: Color = .ink) -> some View {
        font(.body.weight(.medium)).tracking(1.5).foregroundStyle(Color.paper)
            .frame(maxWidth: .infinity, minHeight: 50).background(tint).contentShape(Rectangle())
    }
}

extension Color {
    static let removal = Color(red: 0.72, green: 0.23, blue: 0.23)
}

struct BatchImage: View {
    let image: UIImage?
    var crop: [Double]? = nil
    var body: some View {
        Color.canvas.overlay {
            if let image, let cg = image.cgImage, let b = crop, b.count == 4,
               let part = cg.cropping(to: CropBox.rect(b, in: CGRect(origin: .zero, size: image.size)).integral) {
                Image(uiImage: UIImage(cgImage: part)).resizable().scaledToFit()
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else { Image(systemName:"photo").foregroundStyle(Color.captionInk) }
        }.clipped()
    }
}

struct BatchZoom: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct BatchImageViewer: View {
    let photo: BatchZoom
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    var body: some View {
        ZStack(alignment:.topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage:photo.image).resizable().scaledToFit().scaleEffect(scale)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .gesture(MagnifyGesture().onChanged { scale = min(6,max(1,$0.magnification)) })
                .accessibilityLabel("识别结果原图")
            Button("关闭") { dismiss() }.target().padding().foregroundStyle(.white)
                .accessibilityLabel("关闭大图")
        }.contentShape(Rectangle()).onTapGesture { dismiss() }
    }
}

private struct ClosetSearch: Identifiable {
    let id = UUID()
    let photo: Int
    let row: Int?
    let layer: String?
}

private struct BatchClosetPicker: View {
    let items: [WardrobeItem]
    let choose: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }
    @ScaledMetric private var titleSize: CGFloat = 15
    @State private var category: Int
    init(items: [WardrobeItem], choose: @escaping (String) -> Void, category: Int) {
        self.items = items
        self.choose = choose
        _category = State(initialValue: category)
    }
    @Environment(\.dismiss) private var dismiss
    static let groups = [("全部", [String]()), ("上装", ["mid","inner"]), ("外套",["outer"]),
                         ("下装",["bottom"]), ("鞋包配饰",["shoes","bag","accessory"])]
    var body: some View {
        VStack(spacing:8) {
            let title = Text("衣橱已有").font(Magazine.sizedSerif(titleSize))
            let back = Button("返回") { dismiss() }.target()
            if large {
                HStack {
                    back
                    Spacer()
                    title
                }
            } else {
                title.frame(maxWidth:.infinity,minHeight:44).overlay(alignment:.leading) { back }
            }
            let categories = HStack(spacing:large ? 20 : 0) {
                ForEach(Self.groups.indices,id:\.self) { i in
                    Button {
                        category = i
                    } label: {
                        Text(Self.groups[i].0).font(.subheadline).foregroundStyle(category == i ? Color.ink : Color.captionInk)
                            .frame(maxWidth:.infinity,minHeight:44)
                            .overlay(alignment:.bottom) { if category == i { Color.ink.frame(width:18,height:1) } }
                    }.accessibilityAddTraits(category == i ? .isSelected : [])
                }
            }
            if large {
                ScrollView(.horizontal,showsIndicators:false) { categories }.fixedSize(horizontal:false,vertical:true)
            } else { categories }
            let filtered = items.filter { category == 0 || !Set($0.layers).isDisjoint(with: Self.groups[category].1) }
            ScrollView {
                if filtered.isEmpty { Text("暂无单品").note() }
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:large ? 1 : 3),spacing:16) {
                    ForEach(filtered) { item in
                        Button {
                            choose(item.id)
                            dismiss()
                        } label: {
                            VStack(alignment:.leading) {
                                Photo(paths:item.paths+[item.originalImagePath])
                                Text(item.title).font(.caption)
                            }
                        }.accessibilityIdentifier("batch-found-\(item.id)")
                    }
                }
            }
        }.paperPage().buttonStyle(.plain)
    }
}

@MainActor
struct BatchDeleteView: View {
    @EnvironmentObject private var book: Catalog
    @Environment(\.dismiss) private var dismiss
    let service: VisionService
    let onDeleted: (DeleteSubmitOutcome) -> Void
    @State private var batch: PhotoDeleteBatch?
    @State private var items = [WardrobeItem]()
    @State private var photos = [UIImage?]()
    @State private var picks = [PhotosPickerItem]()
    @State private var originals: Input?
    @State private var reloading = Set<Int>()
    @State private var library = false
    @State private var camera = false
    @State private var loading = false
    @State private var search: ClosetSearch?
    @State private var zoom: BatchZoom?
    @State private var errorText = ""
    @State private var confirm = false
    @State private var leaving = false
    @State private var job: Task<Void,Never>?
    @State private var retries = [Int:Task<Void,Never>]()
    @State private var position = BatchPosition()
    @State private var motion = BatchMotion(target:nil, action:nil)
    @State private var correction: Task<Void,Never>?
    @State private var collapsed = Set<Int>()
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }
    @ScaledMetric private var titleSize: CGFloat = 26
    @ScaledMetric private var labelSize: CGFloat = 17
    private var ids: [String] { batch?.selectedIDs ?? [] }
    private var busy: Bool { loading || !reloading.isEmpty || batch?.busy == true || batch?.states.contains(.waiting) == true }

    var body: some View {
        VStack(spacing:0) {
            if !large { pageHeader }
            if let batch {
                list(batch)
                Hairline()
                Button { confirm = true } label: {
                    Text(ids.isEmpty ? "移出衣橱" : "移出 \(ids.count) 件").batchAction(.removal)
                }.disabled(busy || ids.isEmpty).opacity(busy || ids.isEmpty ? 0.35 : 1)
                    .padding(.vertical,8).accessibilityIdentifier("batch-submit")
            } else {
                if large {
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            pageHeader
                            actions
                        }
                    }
                } else {
                    Spacer()
                    actions
                    Spacer()
                }
            }
        }
        .paperPage().buttonStyle(.plain).foregroundStyle(Color.ink)
        .interactiveDismissDisabled(busy || !ids.isEmpty)
        .photosPicker(isPresented:$library,selection:$picks,maxSelectionCount:5,selectionBehavior:.ordered,matching:.images)
        .onChange(of:picks) {
            guard !picks.isEmpty else { return }
            load(.picks(picks))
            picks = []
        }
        .fullScreenCover(isPresented:$camera) {
            BatchCamera { data in
                camera = false
                if !data.isEmpty { load(.camera(data)) }
            }.ignoresSafeArea()
        }
        .fullScreenCover(item:$zoom) { BatchImageViewer(photo:$0) }
        .fullScreenCover(item:$search) { target in
            BatchClosetPicker(items:items,choose:{ id in
                batch?.chooseFromCloset(photo:target.photo,row:target.row,itemID:id)
            },category:BatchClosetPicker.groups.firstIndex { $0.1.contains(target.layer ?? "") } ?? 0)
        }
        .confirmationDialog("移出 \(ids.count) 件？",isPresented:$confirm,titleVisibility:.visible) {
            Button("移出 \(ids.count) 件",role:.destructive) { submit() }
            Button("取消",role:.cancel) {}
        } message: { Text("30 天内可在「最近删除」找回") }
        .confirmationDialog("退出批量删除？",isPresented:$leaving,titleVisibility:.visible) {
            Button("退出",role:.destructive) { stop(); dismiss() }
            Button("取消",role:.cancel) {}
        } message: { Text("衣橱不会有变化") }
        .onDisappear { if search == nil && zoom == nil && !camera { stop() } }
    }

    @ViewBuilder private var pageHeader: some View {
        let title = Text("拍照批量删除")
            .font(large ? Magazine.sizedSerif(min(titleSize,36)) : Magazine.serif(titleSize))
            .accessibilityIdentifier("batch-title")
        let close = Button("关闭") {
            if busy || !ids.isEmpty { leaving = true } else { dismiss() }
        }.target().accessibilityIdentifier("batch-close")
        if large {
            HStack(spacing:8) {
                title
                Spacer(minLength:0)
                close.fixedSize()
            }
            subtitle
        } else {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    title
                    subtitle
                }
                Spacer()
                close
            }.frame(minHeight:60)
        }
        if !errorText.isEmpty { Text(errorText).note() }
    }

    @ViewBuilder private var subtitle: some View {
        if let batch {
            let total = batch.busy ? batch.total : max(1, reloading.count)
            let current = batch.busy ? min(batch.completed + 1, total) : 1
            Text(busy ? "识别中 \(current)/\(total)" : "点选要移出衣橱的").note()
        } else if loading { ProgressView() }
    }

    private var actions: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("一次最多 5 张，选好后照片会上传识别").note()
            Button { openCamera() } label: { Text("拍照").batchAction() }
            Button { library = true } label: {
                Text("从相册选").frame(maxWidth:.infinity,minHeight:48).lineBox()
            }
            #if DEBUG && targetEnvironment(simulator)
            if ["batch-delete","batch-anchor","batch-more-anchor"].contains(AcceptanceFixture.scenario ?? "") {
                Button("测试图片 2") { load(.fixture(2)) }.target()
            } else if AcceptanceFixture.scenario == "batch-scroll" {
                Button("测试图片 5") { load(.fixture(5)) }.target()
            }
            #endif
        }.disabled(loading)
    }

    private func list(_ batch: PhotoDeleteBatch) -> some View {
        let sections = batch.states.indices.map { index in
            let count: Int
            if case .ready(let rows) = batch.states[index] { count = rows.count }
            else { count = 0 }
            return BatchSection(rows:count, manual:batch.showsManual(index), extras:batch.extra[index])
        }
        // 最多五组。纵向全部实排，避免离屏高度估算和找不到被推出视窗的行。
        return ScrollView {
            VStack(spacing:0) {
                if large { pageHeader }
                ForEach(batch.states.indices,id:\.self) { i in
                    VStack(spacing:0) {
                        if large {
                            header(batch,i)
                        } else {
                            header(batch,i).hidden().accessibilityHidden(true)
                        }
                        Button {
                            if let image = photos[i] { zoom = BatchZoom(image:image) }
                        } label: {
                            BatchImage(image:photos[i]).frame(width:heroWidth(photos[i]),height:144)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                            .accessibilityLabel("放大照片 \(i+1)")
                            .batchPart("hero-\(i)")
                        content(batch,i).padding(.bottom,32)
                    }.overlay {
                        if !large {
                            GeometryReader { section in
                                let frame = section.frame(in:.named("batch-list"))
                                header(batch,i).visualEffect { effect, geometry in
                                    effect.offset(y:max(0,min(-frame.minY,frame.height - geometry.size.height)))
                                }
                            }
                            .accessibilityElement(children:.contain)
                            .accessibilitySortPriority(1)
                        }
                    }
                    .accessibilityElement(children:.contain)
                }
            }.padding(.horizontal,16).batchPart("stack")
                .background(BatchScrollProbe(motion:motion))
        }
        .padding(.horizontal,-16)
        .coordinateSpace(name:"batch-list")
        .accessibilityIdentifier("batch-list")
        .transformPreference(BatchFrames.self) { $0.sections = sections }
        .onAppear {
            position.setVisible(true)
            scheduleCorrection()
        }
        .onDisappear {
            position.setVisible(false)
            correction?.cancel()
        }
        .onPreferenceChange(BatchFrames.self) { snapshot in
            let frames = snapshot.rects
            guard frames["stack"] != nil else { return }
            position.update(frames, sections:snapshot.sections)
            for i in batch.states.indices where !large {
                if let rect = frames["hero-\(i)"] {
                    if rect.maxY <= 48 { collapsed.insert(i) } else { collapsed.remove(i) }
                }
            }
            scheduleCorrection()
        }
    }

    private func scheduleCorrection() {
        guard position.canCorrect else { return }
        correction?.cancel()
        correction = Task { @MainActor in
            do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
            // 全屏返回时，列表出现可能早于滚动视图重新挂载。
            while !Task.isCancelled, position.canCorrect {
                if let scroll = motion.view as? UIScrollView {
                    let inset = scroll.adjustedContentInset
                    if let delta = position.consume(height:scroll.bounds.height, offsetY:scroll.contentOffset.y,
                                                    adjustedTop:inset.top, interacting:motion.interacting) {
                        let maxY = scroll.contentSize.height - scroll.bounds.height + inset.bottom
                        var offset = scroll.contentOffset
                        offset.y = max(-inset.top, min(maxY, offset.y + delta))
                        scroll.setContentOffset(offset, animated:false)
                    }
                }
                if position.canCorrect {
                    do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
                }
            }
        }
    }

    private func heroWidth(_ image: UIImage?) -> CGFloat {
        guard let image else { return 144 }
        return min(300,max(44,144*image.size.width/max(1,image.size.height)))
    }

    private func header(_ batch: PhotoDeleteBatch, _ index:Int) -> some View {
        let small = !large && collapsed.contains(index)
        let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        return layout {
            if small { BatchImage(image:photos[index]).frame(width:36,height:36).accessibilityHidden(true) }
            Text("照片 \(index+1) / \(photos.count)").font(large ? Magazine.sizedSerif(labelSize) : Magazine.serif(small ? labelSize*0.8 : labelSize))
                .accessibilityAddTraits(.isHeader)
            switch batch.states[index] {
            case .waiting: Text("等待识别").note()
            case .recognizing: Text("识别中").note()
            case .ready(let rows): Text("\(rows.count) 件").note()
            case .failed:
                Text("识别失败").font(.caption).foregroundStyle(Color.removal)
                if !large { Spacer() }
                Button("重试") {
                    retry(batch,index)
                }.target().padding(.horizontal,8).lineBox().disabled(reloading.contains(index)).accessibilityIdentifier("batch-retry-\(index)")
            }
            if !large && !isFailure(batch.states[index]) { Spacer(minLength:0) }
        }.frame(maxWidth:.infinity,minHeight:48,alignment:.leading).background(Color.paper)
            .overlay(alignment:.bottom) { if small { Hairline() } }
    }

    @ViewBuilder private func content(_ batch:PhotoDeleteBatch,_ i:Int) -> some View {
        let state = batch.states[i]
        let rows: [PhotoDeleteBatch.Row] = { if case .ready(let rows) = state { return rows }; return [] }()
        if batch.showsManual(i) {
            VStack(spacing:0) {
                ForEach(rows.indices,id:\.self) { j in
                    let row = rows[j]
                    let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)) : AnyLayout(HStackLayout(alignment:.top,spacing:10))
                    layout {
                        VStack(alignment:.leading,spacing:6) {
                            Text("照片中").note()
                            BatchImage(image:photos[i],crop:row.piece.bbox).frame(width:80,height:80)
                            Text(row.piece.colorName+row.piece.styleType).font(.caption)
                                .accessibilityIdentifier("batch-source-\(i)-\(j)")
                        }.frame(width:large ? nil : 80,alignment:.leading)
                        if !large { Rectangle().fill(Color.hairline).frame(width:1) }
                        VStack(alignment:.leading,spacing:6) {
                            Text("衣橱已有").font(.caption)
                            tiles(batch,i,j,row.candidates).padding(.trailing,-16)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.padding(.top,20).batchPart("row-\(i)-\(j)")
                }
                if !batch.extra[i].isEmpty {
                    Text("手动选择").note().frame(maxWidth:.infinity,alignment:.leading).padding(.top,16)
                    tiles(batch,i,nil,batch.extra[i]).batchPart("extra-\(i)").padding(.trailing,-16)
                }
                let manualLayout = large ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout())
                manualLayout {
                    if batch.possibleOmissions.contains(i) {
                        Text("可能有漏件").font(.caption).foregroundStyle(Color.removal)
                    }
                    if !large { Spacer() }
                    Button("手动选择 ›") { search = ClosetSearch(photo:i,row:nil,layer:nil) }
                        .target().accessibilityIdentifier("batch-manual-\(i)")
                }.batchPart("manual-\(i)")
            }
        }
    }

    private func isFailure(_ state:PhotoDeleteBatch.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func tiles(_ batch:PhotoDeleteBatch,_ i:Int,_ j:Int?,_ keys:[String]) -> some View {
        let row:PhotoDeleteBatch.Row? = {
            if let j, case .ready(let rows) = batch.states[i] { return rows[j] }
            return nil
        }()
        let candidates = keys.compactMap { key in items.first { $0.id == key } }
        let tileWidth: CGFloat = large ? 232 : 96
        // 只预量文字，固定为最长标题所需高度。横滑时再创建带图按钮。
        return VStack(spacing:4) {
            Color.clear.frame(height:80)
            ZStack {
                ForEach(candidates) { item in
                    Text(item.title).font(.caption).frame(width:tileWidth).fixedSize(horizontal:false,vertical:true)
                }
            }
        }.frame(maxWidth:.infinity).hidden().overlay(alignment:.topLeading) {
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:6) {
                    if candidates.isEmpty { Text("衣橱里没找到这件").note().frame(minHeight:80) }
                    ForEach(candidates) { item in
                        let id = item.id
                        let on = j == nil ? batch.manual[i].contains(id) : row?.selected == id
                        Button {
                            if let j { batch.select(photo:i,row:j,itemID:on ? nil : id) }
                            else { batch.toggleExtra(photo:i,itemID:id) }
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                Photo(paths:[item.cutoutImagePath,item.thumbImagePath,item.previewImagePath,item.originalImagePath].compactMap { $0 },
                                      ratio:1.2, maxPixelEdge:288)
                                    .frame(width:96,height:80)
                                    .overlay { if on { Rectangle().strokeBorder(Color.removal,lineWidth:2) } }
                                    .overlay(alignment:.topTrailing) {
                                        Image(systemName:on ? "checkmark.circle.fill":"circle")
                                            .font(.title3).foregroundStyle(Color.removal).background(Color.paper,in:Circle()).padding(4)
                                    }
                                Text(item.title).font(.caption)
                            }.frame(width:tileWidth,alignment:.leading)
                        }.accessibilityLabel(item.title).accessibilityValue(on ? "已勾选" : "未勾选")
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("batch-\(i)-\(j ?? -1)-\(id)")
                    }
                    if let j {
                        Button("更多 ›") { search = ClosetSearch(photo:i,row:j,layer:row?.piece.layers.first) }
                            .frame(minWidth:44,minHeight:80).accessibilityIdentifier("batch-more-\(i)-\(j)")
                    }
                }
            }.id(keys.first)
        }
    }

    private enum Input {
        case picks([PhotosPickerItem]), camera([Data])
        #if DEBUG && targetEnvironment(simulator)
        case fixture(Int)
        #endif
    }

    private func load(_ input:Input) {
        loading = true
        errorText = ""
        job = Task { @MainActor in
            defer { loading = false }
            do { items = try book.deleteCandidates() }
            catch { errorText = DeleteListNotice.readFailure; return }
            originals = input
            let count: Int
            switch input {
            case .picks(let selected): count = selected.count
            case .camera(let data): count = data.count
            #if DEBUG && targetEnvironment(simulator)
            case .fixture(let size): count = size
            #endif
            }
            var prepared = [Data]()
            for index in 0..<count {
                guard !Task.isCancelled else { return }
                prepared.append(await prepare(input,index) ?? Data())
            }
            guard !Task.isCancelled, let model = PhotoDeleteBatch(images:prepared,items:items,service:service) else { return }
            photos = prepared.map { UIImage(data:$0) }
            batch = model
            loading = false
            await model.run()
        }
    }

    private func prepare(_ input:Input,_ index:Int) async -> Data? {
        let bytes: Data
        switch input {
        case .picks(let selected):
            guard let data = try? await selected[index].loadTransferable(type:Data.self) else { return nil }
            bytes = data
        case .camera(let data): bytes = data[index]
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let count): bytes = AcceptanceFixture.photos(count)[index]
        #endif
        }
        guard !Task.isCancelled else { return nil }
        let scratch = PhotoDeleteScratch()
        defer { scratch.discard(media:book.media) }
        guard let photo = try? await scratch.prepareAsync(data:bytes,media:book.media) else { return nil }
        return try? await ImagePipeline.downsampledJPEGAsync(url:photo.previewURL,edge:1024,quality:0.8)
    }

    private func retry(_ model:PhotoDeleteBatch,_ index:Int) {
        guard !reloading.contains(index) else { return }
        reloading.insert(index)
        let task = Task { @MainActor in
            defer { reloading.remove(index) }
            var replacement: Data?
            if photos[index] == nil, let originals {
                replacement = await prepare(originals,index)
                if let replacement { photos[index] = UIImage(data:replacement) }
            }
            guard !Task.isCancelled, batch === model else { return }
            await model.retry(index,replacing:replacement)
        }
        retries[index] = task
    }

    private func stop() {
        correction?.cancel()
        position.cancel()
        job?.cancel()
        for task in retries.values { task.cancel() }
        retries.removeAll()
        batch = nil
    }

    private func submit() {
        guard !busy, !ids.isEmpty else { return }
        let selected = ids
        do {
            let removed = try book.deleteItems(selected,source:TrashSource.photo.rawValue)
            onDeleted(DeleteSubmitOutcome(removed:removed,checked:selected.count))
        } catch { errorText = message(error) }
    }

    private func openCamera() {
        job = Task { @MainActor in
            let decision = await PhotoDeleteCameraGate.evaluate(
                isCameraAvailable: UIImagePickerController.isSourceTypeAvailable(.camera),
                requestAccess: { await AVCaptureDevice.requestAccess(for:.video) })
            guard !Task.isCancelled else { return }
            if let failure = PhotoDeleteCameraGate.failureMessage(for:decision) { errorText = failure }
            else { camera = true }
        }
    }
}

private struct BatchCamera: UIViewControllerRepresentable {
    let finish: ([Data]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context:Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.showsCameraControls = false
        picker.delegate = context.coordinator
        context.coordinator.install(picker)
        return picker
    }
    func updateUIViewController(_ picker:UIImagePickerController,context:Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let finish: ([Data]) -> Void
        private weak var camera: UIImagePickerController?
        private var photos = [Data]()
        private let shoot = UIButton(type:.system)
        private let done = UIButton(type:.system)
        private let status = UILabel()
        init(_ finish:@escaping ([Data]) -> Void) { self.finish = finish }

        func install(_ picker: UIImagePickerController) {
            camera = picker
            let overlay = UIView(frame:picker.view.bounds)
            overlay.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            let cancel = UIButton(type:.system)
            cancel.setTitle("取消",for:.normal)
            cancel.addTarget(self,action:#selector(cancelled),for:.touchUpInside)
            done.setTitle("完成",for:.normal)
            done.addTarget(self,action:#selector(complete),for:.touchUpInside)
            shoot.accessibilityLabel = "拍照"
            shoot.addTarget(self,action:#selector(capture),for:.touchUpInside)
            shoot.setImage(UIImage(systemName:"circle.inset.filled",withConfiguration:UIImage.SymbolConfiguration(pointSize:56)),for:.normal)
            let end = UIView()
            done.translatesAutoresizingMaskIntoConstraints = false
            end.addSubview(done)
            NSLayoutConstraint.activate([done.leadingAnchor.constraint(equalTo:end.leadingAnchor),
                done.trailingAnchor.constraint(equalTo:end.trailingAnchor),
                done.topAnchor.constraint(equalTo:end.topAnchor), done.bottomAnchor.constraint(equalTo:end.bottomAnchor)])
            let controls = UIStackView(arrangedSubviews:[cancel,shoot,end])
            controls.distribution = .fillEqually
            controls.tintColor = .white
            controls.heightAnchor.constraint(greaterThanOrEqualToConstant:72).isActive = true
            for button in [cancel,done] {
                button.titleLabel?.font = .preferredFont(forTextStyle:.body)
                button.titleLabel?.adjustsFontForContentSizeCategory = true
            }
            status.font = .preferredFont(forTextStyle:.caption1)
            status.adjustsFontForContentSizeCategory = true
            status.textAlignment = .center
            status.textColor = .white
            let bar = UIStackView(arrangedSubviews:[status,controls])
            bar.axis = .vertical
            bar.backgroundColor = .black
            bar.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo:overlay.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo:overlay.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo:overlay.safeAreaLayoutGuide.bottomAnchor)
            ])
            picker.cameraOverlayView = overlay
            refresh()
        }

        private func refresh() {
            status.text = photos.count == 5 ? "最多拍 5 张" : "\(photos.count)/5"
            shoot.isEnabled = photos.count < 5
            done.isHidden = photos.isEmpty
            done.isEnabled = !photos.isEmpty
            UIAccessibility.post(notification:.announcement,argument:status.text)
        }
        @objc private func cancelled() { finish([]) }
        @objc private func complete() { finish(photos) }
        @objc private func capture() {
            guard photos.count < 5 else { return }
            shoot.isEnabled = false
            done.isEnabled = false
            camera?.takePicture()
        }
        func imagePickerController(_ picker:UIImagePickerController,
                                   didFinishPickingMediaWithInfo info:[UIImagePickerController.InfoKey:Any]) {
            if photos.count < 5, let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality:0.92) { photos.append(data) }
            refresh()
        }
        func imagePickerControllerDidCancel(_ picker:UIImagePickerController) { cancelled() }
    }
}

private struct BatchFrames: PreferenceKey {
    struct Snapshot: Equatable {
        var rects = [String:CGRect]()
        var sections = [BatchSection]()
    }
    static let defaultValue = Snapshot()
    static func reduce(value: inout Snapshot, nextValue: () -> Snapshot) {
        let next = nextValue()
        value.rects.merge(next.rects, uniquingKeysWith: { _,latest in latest })
        if !next.sections.isEmpty { value.sections = next.sections }
    }
}

private extension View {
    func batchPart(_ key: String) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key:BatchFrames.self, value:.init(rects:[key:proxy.frame(in:.named("batch-list"))]))
        }).id(key)
    }
}

/// iOS 17 没有滚动阶段回调。只观察触摸，不识别手势、不接管滚动代理。
private final class BatchMotion: UIGestureRecognizer {
    private var fingers = Set<UITouch>()
    private weak var nested: UIScrollView?

    var interacting: Bool {
        func busy(_ scroll: UIScrollView?) -> Bool {
            guard let scroll else { return false }
            return scroll.isTracking || scroll.isDragging || scroll.isDecelerating
        }
        return !fingers.isEmpty || busy(view as? UIScrollView) || busy(nested)
    }

    override func touchesBegan(_ touches:Set<UITouch>, with event:UIEvent) {
        fingers.formUnion(touches)
        var ancestor = touches.first?.view
        while let current = ancestor, current !== view {
            if let scroll = current as? UIScrollView { nested = scroll; break }
            ancestor = current.superview
        }
    }

    override func touchesEnded(_ touches:Set<UITouch>, with event:UIEvent) {
        fingers.subtract(touches)
        if fingers.isEmpty { state = .failed }
    }

    override func touchesCancelled(_ touches:Set<UITouch>, with event:UIEvent) {
        fingers.removeAll()
        state = .failed
    }

    override func reset() { fingers.removeAll(); super.reset() }
    override func canPrevent(_ otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

private struct BatchScrollProbe: UIViewRepresentable {
    let motion: BatchMotion

    final class Marker: UIView {
        var motion: BatchMotion?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let motion else { return }
            motion.view?.removeGestureRecognizer(motion)
            guard window != nil else { return }
            var parent = superview
            while let current = parent {
                if let scroll = current as? UIScrollView {
                    scroll.addGestureRecognizer(motion)
                    break
                }
                parent = current.superview
            }
        }
    }

    func makeUIView(context:Context) -> Marker {
        motion.cancelsTouchesInView = false
        motion.delaysTouchesBegan = false
        motion.delaysTouchesEnded = false
        let marker = Marker()
        marker.motion = motion
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ uiView:Marker, context:Context) {}
}
