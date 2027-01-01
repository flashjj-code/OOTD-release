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
                .accessibilityLabel(AppLanguage.text("识别结果原图"))
            Button { dismiss() } label: { Text(AppLanguage.text("关闭")).target() }.padding().foregroundStyle(.white)
                .accessibilityLabel(AppLanguage.text("关闭大图"))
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
            let title = Text(AppLanguage.text("衣橱已有")).font(Magazine.sizedSerif(titleSize))
            let back = Button { dismiss() } label: { Text(AppLanguage.text("返回")).target() }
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
                        Text(AppLanguage.text(Self.groups[i].0)).font(.subheadline).foregroundStyle(category == i ? Color.ink : Color.captionInk)
                            .frame(maxWidth:.infinity,minHeight:44)
                            .overlay(alignment:.bottom) { if category == i { Color.ink.frame(width:18,height:1) } }
                            .contentShape(Rectangle())
                    }.accessibilityAddTraits(category == i ? .isSelected : [])
                }
            }
            if large {
                ScrollView(.horizontal,showsIndicators:false) { categories }.fixedSize(horizontal:false,vertical:true)
            } else { categories }
            let filtered = items.filter { category == 0 || !Set($0.layers).isDisjoint(with: Self.groups[category].1) }
            ScrollView {
                if filtered.isEmpty { Text(AppLanguage.text("暂无单品")).note() }
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:large ? 1 : 3),spacing:16) {
                    ForEach(filtered) { item in
                        Button {
                            choose(item.id)
                            dismiss()
                        } label: {
                            VStack(alignment:.leading) {
                                Photo(paths:item.paths+[item.originalImagePath])
                                Text(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType)).font(.caption)
                            }.contentShape(Rectangle())
                        }.accessibilityIdentifier("batch-found-\(item.id)")
                    }
                }
            }
        }.paperPage().buttonStyle(.plain)
    }
}

private struct BatchDisplay: Equatable {
    let states: [PhotoDeleteBatch.State]
    let sections: [BatchSection]
    let omissions: Set<Int>

    @MainActor init(_ batch: PhotoDeleteBatch) {
        states = batch.states
        omissions = batch.possibleOmissions
        sections = batch.states.indices.map { index in
            let count: Int
            if case .ready(let rows) = batch.states[index] { count = rows.count }
            else { count = 0 }
            return BatchSection(rows:count, manual:batch.showsManual(index), extras:batch.extra[index])
        }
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
    @State private var cameraFailure: PhotoDeleteCameraGate.Decision?
    @State private var loading = false
    @State private var search: ClosetSearch?
    @State private var zoom: BatchZoom?
    @State private var errorText = ""
    @State private var confirm = false
    @State private var leaving = false
    @State private var job: Task<Void,Never>?
    @State private var retries = [Int:Task<Void,Never>]()
    @State private var displayed: BatchDisplay?
    #if DEBUG && targetEnvironment(simulator)
    @State private var frameReport = ""
    @State private var retryHoldReport = ""
    #endif
    @State private var motion = BatchMotion(target:nil, action:nil)
    @State private var collapsed = Set<Int>()
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }
    @ScaledMetric private var titleSize: CGFloat = 26
    @ScaledMetric private var labelSize: CGFloat = 17
    /// 照片之间的色块 10 高，下方再留 12。
    private static let breakHeight: CGFloat = 22
    @State private var submitting = false
    private var ids: [String] { batch?.selectedIDs ?? [] }
    private var busy: Bool { loading || !reloading.isEmpty || batch?.busy == true || batch?.states.contains(.waiting) == true }

    var body: some View {
        VStack(spacing:0) {
            if !large { pageHeader }
            if let batch {
                list(batch, displayed ?? BatchDisplay(batch))
                Hairline()
                Button { confirm = true } label: {
                    Group {
                        if submitting {
                            ProgressView().tint(Color.paper).accessibilityLabel(AppLanguage.text("移出 %@ 件", String(ids.count)))
                        } else { Text(ids.isEmpty ? AppLanguage.text("移出衣橱") : AppLanguage.text("移出 %@ 件", String(ids.count))) }
                    }.batchAction(.removal)
                }.disabled(busy || ids.isEmpty).opacity(busy || ids.isEmpty ? 0.35 : 1)
                    .padding(.vertical,8).accessibilityIdentifier("batch-submit")
                    #if DEBUG && targetEnvironment(simulator)
                    .accessibilityValue(frameReport)
                    #endif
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
        .disabled(submitting)
        .interactiveDismissDisabled(submitting || busy || !ids.isEmpty)
        .photosPicker(isPresented:$library,selection:$picks,maxSelectionCount:5,selectionBehavior:.ordered,matching:.images)
        .onChange(of:picks) {
            guard !picks.isEmpty else { return }
            load(.picks(picks))
            picks = []
        }
        .cameraAccessAlert($cameraFailure)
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
        .confirmationDialog(AppLanguage.text("移出 %@ 件？", String(ids.count)),isPresented:$confirm,titleVisibility:.visible) {
            Button(AppLanguage.text("移出 %@ 件", String(ids.count)),role:.destructive) { submit() }
            Button(AppLanguage.text("取消"),role:.cancel) {}
        } message: { Text(AppLanguage.text("30 天内可在「最近删除」找回")) }
        .confirmationDialog(AppLanguage.text("退出批量删除？"),isPresented:$leaving,titleVisibility:.visible) {
            Button(AppLanguage.text("退出"),role:.destructive) { stop(); dismiss() }
            Button(AppLanguage.text("取消"),role:.cancel) {}
        } message: { Text(AppLanguage.text("衣橱不会有变化")) }
        .onDisappear { if search == nil && zoom == nil && !camera { stop() } }
    }

    @ViewBuilder private var title: some View {
        let heading = Text(AppLanguage.text("拍照批量删除"))
            .font(large ? Magazine.sizedSerif(min(titleSize,36)) : Magazine.serif(titleSize))
            .accessibilityIdentifier("batch-title")
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["FITD_RETRY_AFTER_MEASUREMENT"] == "1" {
            heading.onTapGesture {
                if reloading.contains(0) { AcceptanceFixture.retryMeasured = true }
            }
        } else if ProcessInfo.processInfo.environment["FITD_WALK_RETRY_ON_HOLD"] == "1" {
            heading.accessibilityValue(retryHoldReport)
        } else { heading }
        #else
        heading
        #endif
    }

    @ViewBuilder private var pageHeader: some View {
        let close = Button {
            if busy || !ids.isEmpty { leaving = true } else { dismiss() }
        } label: { Text(AppLanguage.text("关闭")).target() }.accessibilityIdentifier("batch-close")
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
            let words = Text(busy ? AppLanguage.text("识别中 %@/%@", String(current), String(total)) : AppLanguage.text("点选要移出衣橱的")).note()
            if large {
                // 大字号页头随列表滚动，说明在一行和两行间变化会顶动下面的照片，始终按较长的一句占高。
                Text(AppLanguage.text("点选要移出衣橱的")).note().hidden().overlay(alignment:.topLeading) { words }
            } else { words }
        } else if loading { ProgressView() }
    }

    private var actions: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(AppLanguage.text("一次最多 5 张，选好后照片会上传识别")).note()
            Button { openCamera() } label: { Text(AppLanguage.text("拍照")).batchAction() }
            Button { library = true } label: {
                Text(AppLanguage.text("从相册选")).frame(maxWidth:.infinity,minHeight:48).lineBox().contentShape(Rectangle())
            }
            #if DEBUG && targetEnvironment(simulator)
            if ["batch-delete","batch-anchor","batch-more-anchor"].contains(AcceptanceFixture.scenario ?? "") {
                Button { load(.fixture(2)) } label: { Text(AppLanguage.text("测试图片 2")).target() }
            } else if AcceptanceFixture.scenario == "batch-scroll" {
                Button { load(.fixture(5)) } label: { Text(AppLanguage.text("测试图片 5")).target() }
            }
            #endif
        }.disabled(loading)
    }

    private func list(_ batch: PhotoDeleteBatch, _ shown: BatchDisplay) -> some View {
        let latest = BatchDisplay(batch)
        // 最多五组。纵向全部实排，避免离屏高度估算和找不到被推出视窗的行。
        return ScrollView {
            VStack(spacing:0) {
                if large { pageHeader }
                ForEach(batch.states.indices,id:\.self) { i in
                    VStack(spacing:0) {
                        if large {
                            header(batch,i,shown.states[i])
                        } else {
                            header(batch,i,shown.states[i]).hidden().accessibilityHidden(true)
                        }
                        Button {
                            if let image = photos[i] { zoom = BatchZoom(image:image) }
                        } label: {
                            BatchImage(image:photos[i]).frame(width:heroWidth(photos[i]),height:144)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                            .accessibilityLabel(AppLanguage.text("放大照片 %@", String(i+1)))
                            .batchPart("hero-\(i)", motion)
                            .background(GeometryReader { proxy in
                                Color.clear.preference(key:BatchHeroes.self, value:[i:proxy.frame(in:.named("batch-list")).maxY])
                            })
                        content(batch,i,shown).padding(.bottom,20)
                        if i < batch.states.count - 1 {
                            Rectangle().fill(Color.hairline).frame(height:10).padding(.horizontal,-16)
                                .padding(.bottom,Self.breakHeight-10).accessibilityHidden(true)
                        }
                    }.overlay {
                        if !large {
                            GeometryReader { section in
                                let frame = section.frame(in:.named("batch-list"))
                                let tail = i < batch.states.count - 1 ? Self.breakHeight : 0
                                header(batch,i,shown.states[i]).visualEffect { effect, geometry in
                                    // 吸顶标题停在分隔色块之前，不把色块盖住。
                                    effect.offset(y:max(0,min(-frame.minY,frame.height - tail - geometry.size.height)))
                                }
                            }
                            .accessibilityElement(children:.contain)
                            .accessibilitySortPriority(1)
                        }
                    }
                    .accessibilityElement(children:.contain)
                }
            }.padding(.horizontal,16)
                .background(BatchScrollProbe(motion:motion, sections:shown.sections, pinned:large ? 0 : 48))
        }
        .padding(.horizontal,-16)
        .coordinateSpace(name:"batch-list")
        .accessibilityIdentifier("batch-list")
        .onPreferenceChange(BatchHeroes.self) { heroes in
            guard !large else { return }
            let next = Set(heroes.compactMap { $0.value <= 48 ? $0.key : nil })
            if collapsed != next { collapsed = next }
        }
        .task(id:search == nil && zoom == nil ? latest : nil) { @MainActor in
            guard search == nil, zoom == nil, latest != displayed else { return }
            // 只在发布前等交互结束。新结果取消旧任务，识别任务独立运行。
            var wait = BatchWait()
            while !Task.isCancelled {
                if motion.ready || wait.expired(missing:motion.missing,at:.now) {
                    if shown.sections != latest.sections { motion.capture(shown.sections) }
                    displayed = latest
                    return
                }
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            }
        }
    }

    private func heroWidth(_ image: UIImage?) -> CGFloat {
        guard let image else { return 144 }
        return min(300,max(44,144*image.size.width/max(1,image.size.height)))
    }

    private func header(_ batch: PhotoDeleteBatch, _ index:Int, _ state:PhotoDeleteBatch.State) -> some View {
        let small = !large && collapsed.contains(index)
        let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        let again = Button { retry(batch,index) } label: { Text(AppLanguage.text("重试")).boxTarget() }
        return layout {
            if small { BatchImage(image:photos[index]).frame(width:36,height:36).accessibilityHidden(true) }
            Text(AppLanguage.text("照片 %@ / %@", String(index+1), String(photos.count))).font(large ? Magazine.sizedSerif(labelSize) : Magazine.serif(small ? labelSize*0.8 : labelSize))
                .accessibilityAddTraits(.isHeader)
            switch state {
            case .waiting: Text(AppLanguage.text("等待识别")).note()
            case .recognizing: Text(AppLanguage.text("识别中")).note()
            case .ready(let rows): Text(AppLanguage.text("%@ 件", String(rows.count))).note()
            case .failed:
                Text(AppLanguage.text("识别失败")).font(.caption).foregroundStyle(Color.removal)
                if !large { Spacer() }
                again.disabled(reloading.contains(index)).accessibilityIdentifier("batch-retry-\(index)")
            }
            // 大字号「重试」独占一行。重试途中留住这行的高度，再次失败时下面的照片不移位。
            if large, isWorking(state), batch.retried.contains(index) { again.hidden() }
            if !large && !isFailure(state) { Spacer(minLength:0) }
        }.frame(maxWidth:.infinity,minHeight:48,alignment:.leading)
            // 候选图横滑时一直铺到屏幕边，吸顶底色也要盖到同宽。
            .background { Color.paper.padding(.horizontal,-16) }
            .overlay(alignment:.bottom) { if small { Hairline(inset:-16) } }
    }

    @ViewBuilder private func content(_ batch:PhotoDeleteBatch,_ i:Int,_ shown:BatchDisplay) -> some View {
        let state = shown.states[i]
        let rows: [PhotoDeleteBatch.Row] = { if case .ready(let rows) = state { return rows }; return [] }()
        if shown.sections[i].manual {
            VStack(spacing:0) {
                ForEach(rows.indices,id:\.self) { j in
                    let row = rows[j]
                    let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)) : AnyLayout(HStackLayout(alignment:.top,spacing:10))
                    layout {
                        VStack(alignment:.leading,spacing:6) {
                            Text(AppLanguage.text("照片中")).note()
                            BatchImage(image:photos[i],crop:row.piece.bbox).frame(width:80,height:80)
                            Text(AppLanguage.garmentTitle(color: row.piece.colorName, style: row.piece.styleType)).font(.caption)
                                .accessibilityIdentifier("batch-source-\(i)-\(j)")
                        }.frame(width:large ? nil : 80,alignment:.leading)
                        if !large { Rectangle().fill(Color.hairline).frame(width:1) }
                        VStack(alignment:.leading,spacing:6) {
                            Text(AppLanguage.text("衣橱已有")).font(.caption)
                            tiles(batch,i,j,row.candidates).padding(.trailing,-16)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.padding(.top,20).batchPart("row-\(i)-\(j)", motion)
                }
                if !shown.sections[i].extras.isEmpty {
                    Text(AppLanguage.text("手动选择")).note().frame(maxWidth:.infinity,alignment:.leading).padding(.top,16)
                    tiles(batch,i,nil,shown.sections[i].extras).padding(.trailing,-16)
                }
                VStack(alignment:.leading,spacing:0) {
                    if shown.omissions.contains(i) {
                        Text(AppLanguage.text("可能有漏件")).font(.footnote).foregroundStyle(Color.removal)
                    }
                    Button { search = ClosetSearch(photo:i,row:nil,layer:nil) } label: { manualRow(i) }
                        .padding(.horizontal,-16)
                        .accessibilityLabel(AppLanguage.text("手动选择，照片里还有别的？"))
                        .accessibilityIdentifier("batch-manual-\(i)")
                        // 只认按钮本身。漏件提示插在它上方，候选图和提示都不作保位标记。
                        .batchPart("manual-\(i)", motion)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,16)
            }
        }
    }

    /// 行首放整张照片，说明这一行归上面整张照片，不归最后一件。
    private func manualRow(_ i:Int) -> some View {
        let words = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:10))
        return HStack(spacing:10) {
            if let image = photos[i] {
                Image(uiImage:image).resizable().scaledToFit()
                    .frame(width:min(100,40*image.size.width/max(1,image.size.height)),height:40)
                    .accessibilityHidden(true)
            }
            words {
                Text(AppLanguage.text("手动选择")).font(.body)
                Text(AppLanguage.text("照片里还有别的？")).font(.footnote).foregroundStyle(Color.captionInk)
            }
            Spacer(minLength:0)
            Image(systemName:"chevron.right").font(.caption).foregroundStyle(Color.captionInk)
        }.padding(.horizontal,16).frame(minHeight:56).contentShape(Rectangle())
    }

    private func isWorking(_ state:PhotoDeleteBatch.State) -> Bool {
        switch state {
        case .waiting, .recognizing: return true
        default: return false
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
                    Text(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType)).font(.caption).frame(width:tileWidth).fixedSize(horizontal:false,vertical:true)
                }
            }
        }.frame(maxWidth:.infinity).hidden().overlay(alignment:.topLeading) {
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:6) {
                    if candidates.isEmpty { Text(AppLanguage.text("衣橱里没找到这件")).note().frame(minHeight:80) }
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
                                Text(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType)).font(.caption)
                            }.frame(width:tileWidth,alignment:.leading).contentShape(Rectangle())
                        }.accessibilityLabel(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType)).accessibilityValue(on ? AppLanguage.text("已勾选") : AppLanguage.text("未勾选"))
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("batch-\(i)-\(j ?? -1)-\(id)")
                    }
                    if let j {
                        Button { search = ClosetSearch(photo:i,row:j,layer:row?.piece.layers.first) } label: {
                            Text(AppLanguage.text("更多 ›")).frame(minWidth:44,minHeight:80).contentShape(Rectangle())
                        }.accessibilityIdentifier("batch-more-\(i)-\(j)")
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
            catch { errorText = AppLanguage.text(DeleteListNotice.readFailure); return }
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
            displayed = BatchDisplay(model)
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
        #if DEBUG && targetEnvironment(simulator)
        if index == 0, ["batch-anchor","batch-more-anchor"].contains(AcceptanceFixture.scenario ?? "") {
            frameReport = ""
            retryHoldReport = ""
            motion.record { frameReport = $0 }
        }
        #endif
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
            #if DEBUG && targetEnvironment(simulator)
            // 回顶拖动会清掉第二张的静止基线。直接在模型返回时核对触发夹具的那根手指。
            if index == 0, !Task.isCancelled, batch === model,
               ProcessInfo.processInfo.environment["FITD_WALK_RETRY_ON_HOLD"] == "1",
               case .ready(let rows) = model.states[index], rows.count == 6 {
                retryHoldReport = motion.triggerStillHeld ? "ready-on-hold" : "ready-without-hold"
            }
            #endif
        }
        retries[index] = task
    }

    private func stop() {
        motion.clear()
        displayed = nil
        job?.cancel()
        for task in retries.values { task.cancel() }
        retries.removeAll()
        batch = nil
    }

    private func submit() {
        guard !busy, !submitting, !ids.isEmpty else { return }
        let selected = ids
        submitting = true
        book.afterFeedback {
            defer { submitting = false }
            do {
                let removed = try book.deleteItems(selected,source:TrashSource.photo.rawValue)
                onDeleted(DeleteSubmitOutcome(removed:removed,checked:selected.count))
            } catch { errorText = message(error) }
        }
    }

    private func openCamera() {
        job = Task { @MainActor in
            let decision = await PhotoDeleteCameraGate.evaluate(
                isCameraAvailable: UIImagePickerController.isSourceTypeAvailable(.camera),
                requestAccess: { await AVCaptureDevice.requestAccess(for:.video) })
            guard !Task.isCancelled else { return }
            if decision != .allowed { cameraFailure = decision }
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
            cancel.setTitle(AppLanguage.text("取消"),for:.normal)
            cancel.addTarget(self,action:#selector(cancelled),for:.touchUpInside)
            done.setTitle(AppLanguage.text("完成"),for:.normal)
            done.addTarget(self,action:#selector(complete),for:.touchUpInside)
            shoot.accessibilityLabel = AppLanguage.text("拍照")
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
            status.text = photos.count == 5 ? AppLanguage.text("最多拍 5 张") : "\(photos.count)/5"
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

private struct BatchHeroes: PreferenceKey {
    static let defaultValue = [Int:CGFloat]()
    static func reduce(value: inout [Int:CGFloat], nextValue: () -> [Int:CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _,latest in latest })
    }
}

private extension View {
    func batchPart(_ key: String, _ motion: BatchMotion) -> some View {
        background(BatchPart(key:key,motion:motion)).id(key)
    }
}

private struct BatchPart: UIViewRepresentable {
    let key: String
    let motion: BatchMotion
    func makeUIView(context:Context) -> UIView {
        let marker = UIView()
        marker.isUserInteractionEnabled = false
        motion.parts.setObject(marker,forKey:key as NSString)
        return marker
    }
    func updateUIView(_ uiView:UIView, context:Context) {}
}

/// iOS 17 没有滚动阶段回调。只观察触摸，不识别手势、不接管滚动代理。
private final class BatchMotion: UIGestureRecognizer {
    private var fingers = Set<UITouch>()
    private let nested = NSHashTable<UIScrollView>.weakObjects()

    let parts = NSMapTable<NSString,UIView>.strongToWeakObjects()
    private var origin: (frames:[String:CGRect], sections:[BatchSection])?

    weak var marker: UIView?

    /// 被全屏页遮住时标记不在窗口内，不算找不到滚动视图。
    var missing: Bool { marker?.window != nil && !(view is UIScrollView) }

    var ready: Bool {
        guard let scroll = view as? UIScrollView, scroll.window != nil,
              scroll.bounds.height > 0, !interacting else { return false }
        // 底部回弹时仍在减速。这里不判断下边界，避免内容变短后一直不刷新。
        let y = scroll.contentOffset.y
        guard y >= -scroll.adjustedContentInset.top - 0.5 else { return false }
        // 点状态栏回顶的系统动画不一定标记为拖动或减速。
        return abs((scroll.layer.presentation()?.bounds.minY ?? y) - y) <= 0.5
    }

    private func frames(in scroll: UIScrollView) -> [String:CGRect] {
        let bounds = scroll.bounds
        let distance = bounds.minY + scroll.adjustedContentInset.top
        var result = ["stack":CGRect(origin:CGPoint(x:0,y:-distance),size:scroll.contentSize)]
        for case let key as NSString in parts.keyEnumerator() {
            guard let part = parts.object(forKey:key), part.window != nil else { continue }
            result[key as String] = part.convert(part.bounds,to:scroll).offsetBy(dx:0,dy:-bounds.minY)
        }
        return result
    }

    func capture(_ sections: [BatchSection]) {
        guard origin == nil, let scroll = view as? UIScrollView else { return }
        origin = (frames(in:scroll),sections)
    }

    func layout(_ sections: [BatchSection], pinned: CGFloat, height: CGFloat) {
        guard let old = origin, let scroll = view as? UIScrollView, scroll.window != nil else { return }
        // 吸顶等旧布局也可能要求 layoutSubviews，不能提前消费这次快照。
        guard old.sections != sections else { return }
        origin = nil
        var position = BatchPosition()
        position.update(old.frames, sections:old.sections)
        position.update(frames(in:scroll), sections:sections)
        let inset = scroll.adjustedContentInset
        var offset = scroll.contentOffset
        guard let delta = position.consume(height:scroll.bounds.height,offsetY:offset.y,
                                           adjustedTop:inset.top,pinned:pinned) else { return }
        // 此时 contentSize 可能还是旧值，用刚排好的内容高度判断下限。
        let maxY = height - scroll.bounds.height + inset.bottom
        offset.y = max(-inset.top,min(maxY,offset.y + delta))
        UIView.performWithoutAnimation { scroll.setContentOffset(offset,animated:false) }
    }

    func clear() {
        origin = nil
        #if DEBUG && targetEnvironment(simulator)
        link?.invalidate()
        link = nil
        report = nil
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var link: CADisplayLink?
    private var report: ((String) -> Void)?
    private var baseline: CGFloat?
    private var maximum: CGFloat = 0
    private var before = 0, after = 0, movingUpdates = 0, held = 0
    private var heldSince: CFTimeInterval?
    private weak var triggerTouch: UITouch?
    var triggerStillHeld: Bool {
        guard let touch = triggerTouch, fingers.contains(touch) else { return false }
        return touch.phase != .ended && touch.phase != .cancelled
    }
    private var completed = false, wasInteracting = false

    func record(_ submit: @escaping (String) -> Void) {
        link?.invalidate()
        baseline = nil
        maximum = 0
        before = 0
        after = 0
        movingUpdates = 0
        held = 0
        heldSince = nil
        triggerTouch = nil
        completed = false
        wasInteracting = false
        AcceptanceFixture.retryHeld = false
        AcceptanceFixture.retryMeasured = false
        report = submit
        let display = CADisplayLink(target:self, selector:#selector(sample(_:)))
        display.add(to:.main,forMode:.common)
        link = display
    }

    @objc private func sample(_ display: CADisplayLink) {
        guard let scroll = view as? UIScrollView, let window = scroll.window else { return }
        let moving = interacting
        defer { wasInteracting = moving }
        // 第六行实际挂入显示树才算完成，独立于保位算法。
        if !completed, let last = parts.object(forKey:"row-0-5"), last.window === window,
           last.layer.presentation() != nil {
            completed = true
            // 上一帧就按着才算。手指可能在结果放出之后、这次采样之前才落下。
            if moving && wasInteracting { movingUpdates += 1 }
        }
        if !completed && (scroll.isDragging || scroll.isDecelerating) {
            baseline = nil
            before = 0
            maximum = 0
            heldSince = nil
            return
        }
        // 从显示树读取整行的窗口坐标，越出视窗仍取样，不使用校正量。
        guard let part = parts.object(forKey:"row-1-1"), part.window === window,
              let layer = part.layer.presentation(), let root = window.layer.presentation() else { return }
        let y = layer.convert(layer.bounds,to:root).minY
        if !completed && baseline == nil {
            guard scroll.convert(scroll.bounds,to:window).intersects(layer.convert(layer.bounds,to:root)) else { return }
            baseline = y
        }
        guard let baseline else { return }
        maximum = max(maximum,abs(y - baseline))
        if completed { after += 1 } else { before += 1 }
        if !completed {
            // 按满一秒才放出结果，held 只数结果放出后仍按着的帧。
            if !moving { heldSince = nil }
            else if AcceptanceFixture.retryHeld { held += 1 }
            else if let heldSince {
                if display.timestamp - heldSince >= 1 {
                    triggerTouch = fingers.first { $0.phase != .ended && $0.phase != .cancelled }
                    AcceptanceFixture.retryHeld = true
                }
            }
            else { heldSince = display.timestamp }
        }
        if after == 2 || after == 8 || (after > 2 && maximum > 2) {
            report?("row-1-1|\(before)|\(after)|\(Double(maximum))|\(movingUpdates)|\(held)")
        }
        if after >= 8 {
            link?.invalidate()
            link = nil
            report = nil
        }
    }
    #endif

    var interacting: Bool {
        func busy(_ scroll: UIScrollView?) -> Bool {
            guard let scroll else { return false }
            return scroll.isTracking || scroll.isDragging || scroll.isDecelerating
        }
        // 漏收抬手回调时不能一直挡住结果。
        let touching = fingers.contains { $0.phase != .ended && $0.phase != .cancelled }
        return touching || busy(view as? UIScrollView) || nested.allObjects.contains { busy($0) }
    }

    override func touchesBegan(_ touches:Set<UITouch>, with event:UIEvent) {
        fingers.formUnion(touches)
        var ancestor = touches.first?.view
        while let current = ancestor, current !== view {
            if let scroll = current as? UIScrollView { nested.add(scroll); break }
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
    let sections: [BatchSection]
    let pinned: CGFloat

    final class Marker: UIView {
        var motion: BatchMotion?
        var sections = [BatchSection]()
        var pinned: CGFloat = 0
        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil else { return }
            motion?.layout(sections,pinned:pinned,height:bounds.height)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let motion else { return }
            motion.view?.removeGestureRecognizer(motion)
            guard window != nil else { return }
            setNeedsLayout()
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
        motion.marker = marker
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ uiView:Marker, context:Context) {
        uiView.sections = sections
        uiView.pinned = pinned
        uiView.setNeedsLayout()
    }
}
