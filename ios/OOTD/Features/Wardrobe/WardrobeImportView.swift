import SwiftUI

@MainActor
struct WardrobeImportView: View {
    let model: WardrobeImport
    @EnvironmentObject private var ingest: Ingest
    @EnvironmentObject private var book: Catalog
    @State private var editing: ImportPhoto?
    @State private var opening: ImportPhoto?
    @State private var zoom: ZoomPhoto?
    @State private var discard = false
    @State private var reminder = false
    @State private var open = Set<String>()
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }
    @ScaledMetric private var textSize: CGFloat = 15

    var body: some View {
        VStack(spacing:0) {
            let title = Text("存进衣橱").font(Magazine.sizedSerif(textSize))
                .accessibilityIdentifier("import-title")
            let close = Button("关闭") { discard = true }.target().disabled(model.saving)
                .accessibilityIdentifier("ingest-close")
            if large {
                HStack {
                    close
                    Spacer()
                    title
                }.fixedSize(horizontal:false,vertical:true)
            } else {
                title.frame(maxWidth:.infinity,minHeight:48).overlay(alignment:.leading) { close }
                progress
            }
            Hairline()
            ScrollView {
                LazyVStack(spacing:0) {
                    if large { progress }
                    ForEach(Array(model.photos.enumerated()),id:\.element.id) { i,photo in
                        photoRow(photo,i)
                        Hairline()
                    }
                }
                .padding(.horizontal,16)
            }
            .accessibilityIdentifier("import-list")
            // 抵消 paperPage 的外边距，给系统开关留出绘制空间，内容仍内缩 16 点。
            .padding(.horizontal,-16)
            .disabled(model.saving)
            Hairline()
            let count = model.validCount
            Button { requestSave() } label: {
                Text(count == 0 ? "放进衣橱" : "放进衣橱 \(count) 件").batchAction()
            }.disabled(model.busy || count == 0)
                .opacity(model.busy || count == 0 ? 0.35 : 1)
                .padding(.vertical,8).accessibilityIdentifier("ingest-save")
        }.paperPage().buttonStyle(.plain).foregroundStyle(Color.ink)
            .overlay(alignment:.top) {
                if !book.toast.isEmpty {
                    Text(book.toast).font(.caption).foregroundStyle(Color.paper)
                        .padding(12).background(Color.ink).allowsHitTesting(false)
                }
            }
            .interactiveDismissDisabled()
            .onChange(of: opening?.phase) { _, phase in
                if phase == .pending { editing = opening; opening = nil }
                else if phase == .failed { opening = nil }
            }
            .fullScreenCover(item:$editing) { photo in
                SplitBoxes(photo:photo) { model.confirm(photo) }
            }
            .fullScreenCover(item:$zoom) { PreviewZoomPhoto(payload:$0).environmentObject(book) }
            .confirmationDialog("放弃未保存内容？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃",role:.destructive) { close() }
                Button("取消",role:.cancel) {}
            }
            .confirmationDialog(model.reminder,isPresented:$reminder,titleVisibility:.visible) {
                if let first = model.pending.first {
                    Button("去拆分") { editing = first }
                }
                Button("先存其余 \(model.validCount) 件") { save() }
                Button("取消",role:.cancel) {}
            }
    }

    @ViewBuilder private var progress: some View {
        let layout = large ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout())
        if model.counting || !model.queued.isEmpty || !model.pending.isEmpty {
            layout {
                if model.counting {
                    Text("正在数件数 \(model.progress)/\(model.photos.count)")
                } else if !model.queued.isEmpty {
                    Text("识别中 \(model.completed + 1)/\(model.completed + model.queued.count)")
                }
                if !large { Spacer() }
                if !model.counting && !model.pending.isEmpty {
                    Text("\(model.pending.count) 张待拆分").accessibilityIdentifier("pending-count")
                }
            }.font(.caption).frame(minHeight:34)
        }
        if ingest.prepareFailures > 0 { Text("部分图片载入失败").note() }
        if !model.notice.isEmpty {
            layout {
                Text(model.notice).note()
                Button("重试") { requestSave() }.target().disabled(model.busy)
            }
        }
    }

    private func close() {
        model.cancel()
        book.showingIngest = false
    }

    private func requestSave() {
        if model.reminder.isEmpty { save() }
        else { reminder = true }
    }

    private func save() {
        Task { @MainActor in
            await model.save(ingest)
            book.reload()
        }
    }

    private func photoRow(_ photo:ImportPhoto,_ index:Int) -> some View {
        VStack(alignment:.leading,spacing:6) {
            let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:12))
            layout {
                Button {
                    zoom = ZoomPhoto(paths:[book.media.relativePath(for:photo.source.originalURL)], label:"识别结果原图")
                } label: {
                    BatchImage(image:photo.image).frame(width:104,height:88)
                }.accessibilityLabel("放大照片 \(index+1)").accessibilityIdentifier("import-photo-\(index)")
                status(photo,index)
            }
            Toggle("一图多件",isOn:Binding(get:{ photo.split },set:{ value in
                if value != photo.split {
                    open.remove(photo.source.id)
                    if opening === photo { opening = nil }
                    model.toggle(photo)
                }
            })).tint(Color.ink).font(.subheadline).frame(minHeight:44)
                .disabled(photo.phase == .waiting || photo.phase == .counting)
                .accessibilityIdentifier("import-toggle-\(index)")
            if photo.split && photo.phase == .ready {
                ForEach(photo.boxes,id:\.selfKey) { piece in
                    let key = piece.selfKey
                    Button {
                        fold(key)
                    } label: {
                        let pieceLayout = large ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout(spacing:10))
                        pieceLayout {
                            BatchImage(image:photo.image,crop:piece.bbox).frame(width:44,height:52)
                            summary(piece)
                            if !large { Spacer() }
                            arrow(key)
                        }.contentShape(Rectangle())
                    }.accessibilityIdentifier("import-piece-\(key)")
                    if photo.failedKeys.contains(key) {
                        HStack {
                            Text("识别失败").foregroundStyle(Color.removal)
                            Spacer()
                            Button("自己填") { open.insert(key) }.target()
                            Button("重试") { model.retryPiece(photo,key:key) }.target()
                        }
                    }
                    if open.contains(key) { editor(photo,piece,key) }
                    Hairline()
                }
            } else if !photo.split, let piece = photo.one, open.contains(photo.source.id) {
                editor(photo,piece,photo.source.id)
            }
        }.padding(.top,14).padding(.bottom,6)
    }

    @ViewBuilder private func status(_ photo:ImportPhoto,_ index:Int) -> some View {
        switch photo.phase {
        case .waiting: Text("等待").note()
        case .counting: Text("正在数件数").note()
        case .queued: Text("等待识别").note()
        case .recognizing: Text("识别中").note()
        case .failed:
            VStack(alignment:.leading) {
                Text("识别失败").foregroundStyle(Color.removal)
                if !photo.split {
                    Button("自己填") {
                        if photo.one == nil {
                            var g = Garment.blank
                            g.localKey = UUID().uuidString
                            photo.one = g
                            photo.manualSingle = true
                        }
                        fold(photo.source.id)
                    }.target()
                }
            }
            if !large { Spacer() }
            Button("拆分") {
                model.editSplit(photo)
                if photo.image != nil { editing = photo }
                else { opening = photo }
            }.target().padding(.horizontal,4).lineBox().accessibilityIdentifier("import-split-\(index)")
            Button("重试") {
                open.remove(photo.source.id)
                model.retry(photo)
            }.target().padding(.horizontal,8).lineBox().accessibilityIdentifier("import-retry-\(index)")
        case .ready, .pending:
            if photo.split {
                VStack(alignment:.leading,spacing:4) {
                    if photo.phase == .pending {
                        if photo.boxes.isEmpty {
                            Text(photo.expected == 0 ? "识别失败" : "还没有框").foregroundStyle(Color.removal)
                        } else { Text(SplitLayout.title(expected:photo.remaining,boxes:photo.boxes.count)).font(Magazine.sizedSerif(textSize)) }
                    } else {
                        Text("\(photo.boxes.count) 件").font(Magazine.sizedSerif(textSize))
                        if photo.missing { Text("可能有漏件").font(.caption).foregroundStyle(Color.removal) }
                    }
                }
                if !large { Spacer(minLength:0) }
                Button(photo.phase == .ready ? "重新拆分" : "拆分") { editing = photo }
                    .font(.subheadline).target().padding(.horizontal,8).lineBox().accessibilityIdentifier("import-split-\(index)")
            } else if let item = photo.one {
                VStack(alignment:.leading,spacing:4) {
                    summary(item)
                    if photo.checkCount {
                        Text("可能有漏件，可打开一图多件").font(.caption).foregroundStyle(Color.removal)
                            .accessibilityIdentifier("import-count-warning-\(index)")
                    }
                }
                if !large { Spacer(minLength:0) }
                Button { fold(photo.source.id) } label: { arrow(photo.source.id).target() }
                    .accessibilityLabel("修改").accessibilityIdentifier("import-edit-\(index)")
            }
        }
    }

    private func summary(_ value:Garment) -> some View {
        let missing = [Garment.filled(value.style_type) ? "" : "款式",
                       Garment.filled(value.color_name) ? "" : "颜色",
                       (value.layers ?? []).isEmpty ? "分层" : ""].filter { !$0.isEmpty }
        return VStack(alignment:.leading,spacing:4) {
            Text(value.title.isEmpty ? "没认出来" : value.title).font(Magazine.sizedSerif(textSize))
            if missing.isEmpty { Text((value.layers ?? []).map { labelFor($0) }.joined(separator:"、")).note() }
            else { Text("请补全"+missing.joined(separator:"、")).font(.caption).foregroundStyle(Color.removal) }
            if value.needsLayerConfirmation == true { Text("请确认分层").note() }
        }
    }

    private func arrow(_ key:String) -> some View {
        Image(systemName:open.contains(key) ? "chevron.down":"chevron.right")
            .font(.caption).foregroundStyle(Color.captionInk)
    }

    private func fold(_ key:String) {
        if !open.insert(key).inserted { open.remove(key) }
    }

    private func editor(_ photo:ImportPhoto,_ piece:Garment,_ key:String) -> some View {
        let split = photo.split
        let binding = Binding<Garment>(get:{
            if split { return photo.boxes.first(where:{ $0.selfKey == key }) ?? piece }
            return photo.one ?? piece
        },set:{ updated in
            if !split { photo.one = updated }
            else { photo.updateBox(updated,key:key) }
        })
        return VStack(alignment:.leading) {
            Fields(item:binding, showLayerHint:false)
            DeleteButton(title:split ? "移除这件":"移除这张",confirmation:"确认移除") {
                if split {
                    guard let index = photo.boxes.firstIndex(where:{ $0.selfKey == key }) else { return }
                    model.remove(photo,at:index)
                } else { model.remove(photo) }
                if model.photos.isEmpty { close() }
            }
        }
    }
}

@MainActor
private struct SplitBoxes: View {
    let photo: ImportPhoto
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var titleSize: CGFloat = 15
    @State private var selected = 0
    @State private var dragging = false

    var body: some View {
        VStack(spacing:0) {
            Text("拆分").font(Magazine.sizedSerif(titleSize)).frame(maxWidth:.infinity,minHeight:48)
                .overlay(alignment:.leading) { Button("返回") { dismiss() }.target() }
            if let image = photo.image {
                GeometryReader { g in
                    let fit = CropBox.fittedImage(image.size,in:g.size)
                    ZStack(alignment:.topLeading) {
                        Image(uiImage:image).resizable().scaledToFit()
                            .frame(width:g.size.width,height:g.size.height)
                        let frames = photo.boxes.map { CropBox.rect($0.bbox ?? [],in:fit) }
                        ForEach(SplitLayout.order(frames,selected:selected),id:\.self) { i in
                            overlay(i,fit,frames)
                        }
                    }.coordinateSpace(name:"cropCanvas")
                }.padding(.horizontal,10).padding(.vertical,22)
            }
            if let hint = SplitLayout.hint(expected:photo.remaining, boxes:photo.boxes.count) {
                Text(hint).note().accessibilityIdentifier("split-hint")
            }
            HStack {
                Button("添加框") {
                    let dy = Double(photo.boxes.count)*0.02
                    photo.boxes.append(ImportPhoto.piece(box:CGRect(x:0.1,y:0.1+dy,width:0.7,height:0.6)))
                    selected = photo.boxes.count-1
                    invalidate()
                }.target().disabled(photo.boxes.count >= 12 || photo.image == nil)
                Spacer()
                Button("移除框") {
                    guard photo.boxes.indices.contains(selected) else { return }
                    photo.removeBox(at:selected)
                    selected = max(0,selected-1)
                    invalidate()
                }.target().foregroundStyle(Color.removal).disabled(photo.boxes.isEmpty)
            }
            Hairline()
            Button {
                dismiss()
                confirm()
            } label: {
                Text(photo.boxes.isEmpty ? "先添加框" : "确认 \(photo.boxes.count) 件，拆分").batchAction()
            }.disabled(!SplitLayout.canConfirm(photo.boxes.count)).opacity(SplitLayout.canConfirm(photo.boxes.count) ? 1:0.35)
                .padding(.vertical,8).accessibilityIdentifier("import-confirm-boxes")
        }.paperPage().buttonStyle(.plain).foregroundStyle(Color.ink).interactiveDismissDisabled()
    }

    private func invalidate() {
        photo.phase = .pending
        photo.splitReady = false
    }

    @ViewBuilder private func overlay(_ i:Int,_ fit:CGRect,_ frames:[CGRect]) -> some View {
        if photo.boxes.indices.contains(i) {
            let piece = photo.boxes[i]
            let frame = CropBox.rect(piece.bbox ?? [],in:fit)
            if i == selected {
                let binding = Binding<Garment>(get:{
                    guard photo.boxes.indices.contains(i) else { return piece }
                    return photo.boxes[i]
                },set:{ value in
                    guard photo.boxes.indices.contains(i), value.bbox != photo.boxes[i].bbox else { return }
                    photo.boxes[i] = value
                    photo.dirty.insert(value.selfKey)
                    invalidate()
                })
                CropOverlayView(piece:binding,dragging:$dragging,imageRect:fit, selectedNumber:i+1, onBodyTap:{ point in
                    selected = SplitLayout.next(frames,selected:i,point:point,moved:false)
                })
                    .id(piece.selfKey)
            } else {
                Button { selected = i } label: {
                    Rectangle().strokeBorder(.white,lineWidth:2).shadow(radius:1)
                        .frame(width:frame.width,height:frame.height)
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }.position(x:frame.midX,y:frame.midY).accessibilityLabel("选择第 \(i+1) 件")
            }
        }
    }
}
