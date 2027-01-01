import SwiftUI
import UIKit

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
    @State private var duplicateTask: Task<Void, Never>?
    @State private var duplicateMatches = [String: [SamePhotoCheck.Match]]()
    @State private var excluded = Set<String>()
    @State private var duplicateCheckFailed = false
    @State private var duplicateTimedOut = false
    @State private var open = Set<String>()
    @State private var revealDuplicate: DuplicateLocation?

    private struct DuplicateLocation: Equatable {
        let photo: UUID
        let key: String
    }

    private var scanInputs: [ScanInput] {
        model.photos.map { ScanInput(id: $0.id, split: $0.split, pieces: $0.ready) }
    }

    private struct ScanInput: Equatable {
        let id: UUID
        let split: Bool
        let pieces: [Garment]
    }
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }
    @ScaledMetric private var textSize: CGFloat = 15
    @ScaledMetric private var nameSize: CGFloat = 17
    @ScaledMetric private var actionSize: CGFloat = 14

    var body: some View {
        VStack(spacing:0) {
            let title = Text(AppLanguage.text("存进衣橱")).font(Magazine.sizedSerif(textSize))
                .accessibilityIdentifier("import-title")
            let close = Button {
                duplicateTask?.cancel()
                duplicateTask = nil
                discard = true
            } label: { Text(AppLanguage.text("关闭")).target() }.disabled(model.saving)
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
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if large { progress }
                        ForEach(Array(model.photos.enumerated()), id: \.element.id) { index, photo in
                            VStack(spacing: 0) {
                                photoRow(photo, index)
                                Hairline()
                            }.id(photo.id)
                        }
                    }.padding(.horizontal, 16)
                }
                .accessibilityIdentifier("import-list")
                .padding(.horizontal, -16)
                .disabled(model.saving || duplicateTask != nil)
                .task(id: revealDuplicate) {
                    guard let target = revealDuplicate else { return }
                    scroll.scrollTo(target.photo, anchor: .top)
                    await Task.yield()
                    guard !Task.isCancelled, let hit = match(for: target.key) else { return }
                    scroll.scrollTo("duplicate-" + target.key, anchor: .top)
                    UIAccessibility.post(notification: .announcement, argument: duplicateMessage(hit))
                }
            }
            Hairline()
            let count = model.validCount - excluded.count
            Button {
                if model.photos.isEmpty { self.close() }
                else if !duplicateMatches.isEmpty { save() }
                else { requestSave() }
            } label: {
                Group {
                    if model.saving {
                        ProgressView().tint(Color.paper).accessibilityLabel(AppLanguage.text("vo.saving.look"))
                    } else if model.photos.isEmpty {
                        Text(AppLanguage.text("关闭"))
                    } else if count > 0 {
                        Text(AppLanguage.text("放进衣橱 %@ 件", String(count)))
                    } else {
                        Text(AppLanguage.text(excluded.isEmpty ? "放进衣橱" : "dup.drop"))
                    }
                }.batchAction()
            }.disabled(model.busy || duplicateTask != nil || (count == 0 && !model.photos.isEmpty && excluded.isEmpty))
                .opacity(model.busy || duplicateTask != nil ? 0.35 : 1)
                .padding(.vertical,8).accessibilityIdentifier("ingest-save")
        }.onDisappear { duplicateTask?.cancel() }
            .paperPage().buttonStyle(.plain).foregroundStyle(Color.ink)
            .overlay(alignment:.top) {
                if !book.toast.isEmpty {
                    Text(book.toast).font(.caption).foregroundStyle(Color.paper)
                        .padding(12).background(Color.ink).allowsHitTesting(false)
                }
            }
            .interactiveDismissDisabled()
            .onChange(of: scanInputs) { _, _ in
                if !model.saving { invalidateDuplicates() }
            }
            .onChange(of: opening?.phase) { _, phase in
                if phase == .pending { editing = opening; opening = nil }
                else if phase == .failed {
                    if let opening { model.cancelSplit(opening) }
                    opening = nil
                }
            }
            .fullScreenCover(item:$editing) { photo in
                SplitBoxes(photo:photo,cancel:{ model.cancelSplit(photo) }) { model.confirm(photo) }
            }
            .fullScreenCover(item:$zoom) { PreviewZoomPhoto(payload:$0).environmentObject(book) }
            .confirmationDialog(AppLanguage.text("放弃未保存内容？"),isPresented:$discard,titleVisibility:.visible) {
                Button(AppLanguage.text("放弃"),role:.destructive) { close() }
                Button(AppLanguage.text("取消"),role:.cancel) {}
            }
            .confirmationDialog(model.reminder,isPresented:$reminder,titleVisibility:.visible) {
                if let first = model.pending.first {
                    Button(AppLanguage.text("去拆分")) { invalidateDuplicates(); editing = first }
                }
                Button(AppLanguage.text("先存其余 %@ 件", String(model.validCount))) { checkOrSave() }
                Button(AppLanguage.text("取消"),role:.cancel) {}
            }
    }

    @ViewBuilder private var progress: some View {
        let layout = large ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout())
        if model.counting || !model.queued.isEmpty || !model.pending.isEmpty {
            layout {
                if model.counting {
                    Text(AppLanguage.text("正在数件数 %@/%@", String(model.progress), String(model.photos.count)))
                } else if !model.queued.isEmpty {
                    Text(AppLanguage.text("识别中 %@/%@", String(model.completed + 1), String(model.completed + model.queued.count)))
                }
                if !large { Spacer() }
                if !model.counting && !model.pending.isEmpty {
                    Text(AppLanguage.text("%@ 张待拆分", String(model.pending.count))).accessibilityIdentifier("pending-count")
                }
            }.font(.caption).frame(minHeight:34)
        }
        if duplicateMatches.count > 1 {
            let key = duplicateMatches.values.joined().contains(where: { $0.similar != nil })
                ? "dup.many.closet" : "dup.many.same"
            Text(AppLanguage.text(key, String(duplicateMatches.count))).note()
        }
        if duplicateCheckFailed {
            layout {
                Text(AppLanguage.text("dup.failed")).note()
                Button(AppLanguage.text("重试")) { checkOrSave(forceCheck: true) }
                    .disabled(duplicateTask != nil || model.busy)
            }
        }
        if ingest.prepareFailures > 0 { Text(AppLanguage.text("部分图片载入失败")).note() }
        if !model.notice.isEmpty {
            layout {
                Text(model.notice).note()
                Button { requestSave() } label: { Text(AppLanguage.text("重试")).target() }.disabled(model.busy)
            }
        }
    }

    private func close() {
        model.cancel()
        book.showingIngest = false
    }

    private func invalidateDuplicates() {
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateMatches = [:]
        excluded = []
        duplicateCheckFailed = false
        duplicateTimedOut = false
        revealDuplicate = nil
    }

    private func requestSave() {
        if model.reminder.isEmpty { checkOrSave() }
        else { reminder = true }
    }

    private func match(for key: String) -> SamePhotoCheck.Match? {
        duplicateMatches[key]?.first { match in
            match.priorKey.map { !excluded.contains($0) } ?? true
        }
    }

    private func checkOrSave(forceCheck: Bool = false) {
        guard duplicateTask == nil, !model.busy, model.validCount > 0 else { return }
        if !forceCheck && (!duplicateMatches.isEmpty || duplicateCheckFailed) {
            save()
            return
        }
        let existing = book.clothes.compactMap { item in
            item.thumb_image_path.map { book.media.url(for: $0) }
        }
        let rankedWardrobe = SimilarPhotoCheck.approvedCalibration == nil ? [] : book.store.wardrobeItems()
        var candidates = [SamePhotoCheck.Candidate]()
        var crops = [String: SamePhotoCheck.Crop]()
        for photo in model.photos {
            let saved = Set(photo.savedItemIDs.compactMap { id in
                book.item(id)?.thumb_image_path.map { book.media.url(for: $0) }
            })
            for piece in photo.ready {
                if photo.split, let bbox = piece.bbox {
                    crops[piece.selfKey] = .init(original: photo.source.originalURL, box: bbox)
                }
                candidates.append(.init(key: piece.selfKey, source: photo.id,
                                        thumbnail: photo.source.thumbURL, preview: photo.source.previewURL,
                                        excludedExisting: saved,
                                        similarReferences: SimilarPhotoCheck.references(for: piece, items: rankedWardrobe,
                                            excludedIDs: photo.savedItemIDs, media: book.media)))
            }
        }
        let inputs = scanInputs
        duplicateTask = Task {
            let result = await SamePhotoCheck.scan(candidates, crops: crops, against: existing,
                                                  beforeWork: SamePhotoCheck.acceptanceDelay)
            guard !Task.isCancelled else { return }
            guard inputs == scanInputs else { invalidateDuplicates(); return }
            duplicateTask = nil
            duplicateCheckFailed = result.failed
            duplicateTimedOut = result.timedOut
            duplicateMatches = result.matches
            excluded = []
            for photo in model.photos {
                if let first = photo.ready.first(where: { result.matches[$0.selfKey] != nil }) {
                    revealDuplicate = DuplicateLocation(photo: photo.id, key: first.selfKey)
                    return
                }
            }
            if result.matches.isEmpty && !result.failed { save() }
        }
    }

    private func save() {
        guard duplicateTask == nil else { return }
        let skipped = excluded.filter { match(for: $0) != nil }
        duplicateTask = Task { @MainActor in
            let succeeded = await model.save(ingest, excluding: skipped, duplicateTimedOut: duplicateTimedOut)
            if succeeded {
                if model.photos.isEmpty && !skipped.isEmpty { close() }
                duplicateMatches = [:]
                excluded = []
                duplicateCheckFailed = false
                duplicateTimedOut = false
            }
            duplicateTask = nil
            book.reload()
        }
    }

    private func comparisonPreview(_ thumbnail: URL) -> URL {
        guard let item = book.clothes.first(where: {
            $0.thumb_image_path.map { book.media.url(for: $0) } == thumbnail
        }), let path = item.preview_image_path, !path.isEmpty else { return thumbnail }
        return book.media.url(for: path)
    }

    private func duplicateMessage(_ match: SamePhotoCheck.Match) -> String {
        match.photoIndex.map { AppLanguage.text("dup.batch", String($0)) }
            ?? AppLanguage.text(match.similar == nil ? "dup.same.closet" : "dup.similar")
    }

    @ViewBuilder private func duplicateOptions(_ piece: Garment, photo: ImportPhoto) -> some View {
        let key = piece.selfKey
        if let match = match(for: key) {
            Text(duplicateMessage(match)).note().id("duplicate-" + key)
            if let reference = match.similar ?? match.reference.map({
                SimilarPhotoCheck.Reference(title: piece.displayTitle, preview: comparisonPreview($0))
            }) {
                DuplicateComparison(newImage: photo.image, crop: photo.split ? piece.bbox : nil,
                                    newURL: photo.source.originalURL, newTitle: piece.displayTitle, existing: reference, existingCrop: match.referenceCrop,
                                    existingLabel: match.priorKey == nil ? "衣橱已有" : "本次照片")
            }
            Picker(AppLanguage.text("dup.group.item", AppLanguage.garmentTitle(color: piece.color_name, style: piece.style_type)), selection: Binding(
                get: { !excluded.contains(key) },
                set: { keep in
                    if keep { excluded.remove(key) }
                    else { excluded.insert(key) }
                    excluded = excluded.filter { self.match(for: $0) != nil }
                }
            )) {
                Text(AppLanguage.text("dup.keep")).tag(true)
                Text(AppLanguage.text("dup.drop")).tag(false)
            }.pickerStyle(.segmented).accessibilityIdentifier("duplicate-choice-" + key)
        }
    }

    private func photoRow(_ photo:ImportPhoto,_ index:Int) -> some View {
        VStack(alignment:.leading,spacing:0) {
            let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:8))
                : AnyLayout(HStackLayout(alignment:.top,spacing:12))
            layout {
                if large {
                    thumbnail(photo,index)
                    splitAction(photo,index)
                } else {
                    thumbnail(photo,index).padding(.bottom,30)
                        .overlay(alignment:.bottom) { splitAction(photo,index).offset(y:6) }
                }
                status(photo,index).frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.bottom,6)
            if photo.split && photo.phase == .ready {
                ForEach(photo.boxes,id:\.selfKey) { piece in
                    let key = piece.selfKey
                    Hairline()
                    Button {
                        fold(key)
                    } label: {
                        let pieceLayout = large ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout(spacing:12))
                        pieceLayout {
                            BatchImage(image:photo.image,crop:piece.bbox).frame(width:44,height:52)
                            summary(piece)
                            if !large { Spacer(minLength:0) }
                            arrow(key)
                        }.padding(.vertical,7).contentShape(Rectangle())
                    }.accessibilityIdentifier("import-piece-\(key)")
                    if photo.failedKeys.contains(key) {
                        HStack {
                            Text(AppLanguage.text("识别失败")).foregroundStyle(Color.removal)
                            Spacer()
                            Button { invalidateDuplicates(); open.insert(key) } label: { Text(AppLanguage.text("自己填")).target() }
                            Button { invalidateDuplicates(); model.retryPiece(photo,key:key) } label: { Text(AppLanguage.text("重试")).target() }
                        }
                    }
                    duplicateOptions(piece, photo: photo)
                    if open.contains(key) { editor(photo,piece,key) }
                }
            } else if !photo.split, let piece = photo.one {
                duplicateOptions(piece, photo: photo)
                if open.contains(photo.source.id) { editor(photo,piece,photo.source.id) }
            }
        }.padding(.top,14)
    }

    private func thumbnail(_ photo:ImportPhoto,_ index:Int) -> some View {
        Button {
            zoom = ZoomPhoto(paths:[book.media.relativePath(for:photo.source.originalURL)], label:AppLanguage.text("识别结果原图"))
        } label: {
            BatchImage(image:photo.image).frame(width:104,height:88)
        }.accessibilityLabel(AppLanguage.text("放大照片 %@", String(index+1))).accessibilityIdentifier("import-photo-\(index)")
    }

    /// 缩略图下沿的按钮。识别和拆分途中不显示，位置由缩略图下方的留白占住。
    @ViewBuilder private func splitAction(_ photo:ImportPhoto,_ index:Int) -> some View {
        switch photo.phase {
        case .ready where photo.split:
            thumbnailButton(AppLanguage.text("重新识别"),"arrow.clockwise","import-retry-\(index)") { model.recheck(photo) }
        case .ready:
            thumbnailButton(AppLanguage.text("不准，重拆"),"square.on.square","import-split-\(index)") { openSplit(photo) }
        case .pending:
            thumbnailButton(photo.expected == 0 ? AppLanguage.text("不准，重拆") : AppLanguage.text("点击拆解"),"square.on.square","import-split-\(index)") {
                editing = photo
            }
        case .failed:
            thumbnailButton(AppLanguage.text("重新识别"),"arrow.clockwise","import-retry-\(index)") {
                open.remove(photo.source.id)
                model.retry(photo)
            }
        case .waiting, .counting, .queued, .recognizing: EmptyView()
        }
    }

    private func thumbnailButton(_ title:String,_ icon:String,_ id:String,action:@escaping () -> Void) -> some View {
        Button {
            invalidateDuplicates()
            action()
        } label: {
            let label = HStack(spacing:5) {
                Image(systemName:icon).font(.system(size:14,weight:.light)).accessibilityHidden(true)
                Text(title).font(.system(size:actionSize))
            }
            if large { label.boxTarget() }
            else {
                // 可见高 30，上下多出的 8 和 6 只扩大点击范围。
                label.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal,3)
                    .frame(width:104,height:30).overlay(OpenTopFrame().stroke(Color.hairline,lineWidth:1))
                    .padding(.top,8).padding(.bottom,6).contentShape(Rectangle())
            }
        }.accessibilityIdentifier(id)
    }

    private func openSplit(_ photo:ImportPhoto) {
        invalidateDuplicates()
        model.editSplit(photo)
        if photo.image != nil { editing = photo }
        else { opening = photo }
    }

    @ViewBuilder private func status(_ photo:ImportPhoto,_ index:Int) -> some View {
        switch photo.phase {
        case .waiting: state(AppLanguage.text("等待"))
        case .counting: state(AppLanguage.text("正在数件数"))
        case .queued: state(AppLanguage.text("等待识别"))
        case .recognizing: state(photo.split && !photo.rechecking && photo.review != nil ? AppLanguage.text("拆分中") : AppLanguage.text("识别中"))
        case .failed:
            VStack(alignment:.leading,spacing:0) {
                state(AppLanguage.text("识别失败"),Color.removal)
                HStack(spacing:20) {
                    if !photo.split {
                        Button {
                            invalidateDuplicates()
                            if photo.one == nil {
                                var g = Garment.blank
                                g.localKey = UUID().uuidString
                                photo.one = g
                                photo.manualSingle = true
                            }
                            fold(photo.source.id)
                        } label: { Text(AppLanguage.text("自己填")).target() }
                    }
                    Button { openSplit(photo) } label: { Text(AppLanguage.text("不准，重拆")).target() }
                        .accessibilityIdentifier("import-split-\(index)")
                }.font(.subheadline)
            }
        case .pending:
            state(SplitLayout.title(expected:photo.remaining, boxes:photo.boxes.count, localize: splitCopy),
                  photo.boxes.isEmpty ? Color.removal : Color.ink)
        case .ready:
            if photo.split {
                let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:8))
                    : AnyLayout(HStackLayout(alignment:.top,spacing:8))
                layout {
                    VStack(alignment:.leading,spacing:0) {
                        state(AppLanguage.text("已拆成 %@ 件", String(photo.boxes.count)))
                        if photo.missing { warning(AppLanguage.text("可能有漏件")) }
                        if photo.recheckFailed { warning(AppLanguage.text("重新识别失败，原结果已保留")) }
                    }
                    if !large { Spacer(minLength:0) }
                    Button { invalidateDuplicates(); editing = photo } label: {
                        Text(AppLanguage.text("重新拆分")).font(.subheadline).boxTarget(10)
                    }.accessibilityIdentifier("import-split-\(index)")
                }
            } else if let item = photo.one {
                VStack(alignment:.leading,spacing:4) {
                    Button { fold(photo.source.id) } label: {
                        HStack(spacing:8) {
                            summary(item)
                            Spacer(minLength:0)
                            arrow(photo.source.id)
                        }.frame(minHeight:44).contentShape(Rectangle())
                    }.accessibilityHint(AppLanguage.text("修改")).accessibilityIdentifier("import-edit-\(index)")
                    if photo.checkCount {
                        warning(AppLanguage.text("可能有漏件，可点「不准，重拆」")).accessibilityIdentifier("import-count-warning-\(index)")
                    }
                }
            }
        }
    }

    private func state(_ text:String,_ color:Color = .ink) -> some View {
        Text(text).font(Magazine.sizedSerif(nameSize)).foregroundStyle(color).frame(minHeight:44)
    }

    private func warning(_ text:String) -> some View {
        Text(text).font(.caption).foregroundStyle(Color.removal)
    }

    private func summary(_ value:Garment) -> some View {
        let missing = [Garment.filled(value.style_type) ? "" : AppLanguage.text("款式"),
                       Garment.filled(value.color_name) ? "" : AppLanguage.text("颜色"),
                       (value.layers ?? []).isEmpty ? AppLanguage.text("分层") : ""].filter { !$0.isEmpty }
        return VStack(alignment:.leading,spacing:0) {
            Text(value.title.isEmpty ? AppLanguage.text("没认出来") : AppLanguage.garmentTitle(color: value.color_name, style: value.style_type)).font(Magazine.sizedSerif(nameSize))
            if missing.isEmpty {
                Text((value.layers ?? []).map { AppLanguage.text(labelFor($0)) }.joined(separator:AppLanguage.text("、")))
                    .font(.subheadline).foregroundStyle(Color.captionInk)
            }
            else { Text(AppLanguage.text("请补全")+missing.joined(separator:AppLanguage.text("、"))).font(.caption).foregroundStyle(Color.removal) }
            if value.needsLayerConfirmation == true { LayerHint() }
        }.multilineTextAlignment(.leading)
    }

    private func arrow(_ key:String) -> some View {
        Image(systemName:open.contains(key) ? "chevron.down":"chevron.right")
            .font(.caption).foregroundStyle(Color.captionInk).frame(minWidth:16).accessibilityHidden(true)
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
            DeleteButton(title:split ? AppLanguage.text("移除这件"):AppLanguage.text("移除这张"),confirmation:AppLanguage.text("确认移除")) {
                invalidateDuplicates()
                if split {
                    guard let index = photo.boxes.firstIndex(where:{ $0.selfKey == key }) else { return }
                    model.remove(photo,at:index)
                } else { model.remove(photo) }
                if model.photos.isEmpty { close() }
            }
        }
    }
}

/// 左、右、下三边的细线，上边与缩略图相接。
private struct OpenTopFrame: Shape {
    func path(in rect:CGRect) -> Path {
        let r = rect.insetBy(dx:0.5,dy:0.5)
        return Path {
            $0.move(to:CGPoint(x:r.minX,y:rect.minY))
            $0.addLine(to:CGPoint(x:r.minX,y:r.maxY))
            $0.addLine(to:CGPoint(x:r.maxX,y:r.maxY))
            $0.addLine(to:CGPoint(x:r.maxX,y:rect.minY))
        }
    }
}

@MainActor
private struct SplitBoxes: View {
    let photo: ImportPhoto
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var titleSize: CGFloat = 15
    @State private var selected = 0
    @State private var dragging = false

    var body: some View {
        VStack(spacing:0) {
            Text(AppLanguage.text("拆分")).font(Magazine.sizedSerif(titleSize)).frame(maxWidth:.infinity,minHeight:48)
                .overlay(alignment:.leading) {
                    Button {
                        dismiss()
                        cancel()
                    } label: { Text(AppLanguage.text("返回")).target() }
                }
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
            if let hint = SplitLayout.hint(expected:photo.remaining, boxes:photo.boxes.count, localize: splitCopy) {
                Text(hint).note().accessibilityIdentifier("split-hint")
            }
            HStack {
                Button {
                    let dy = Double(photo.boxes.count)*0.02
                    photo.boxes.append(ImportPhoto.piece(box:CGRect(x:0.1,y:0.1+dy,width:0.7,height:0.6)))
                    selected = photo.boxes.count-1
                    invalidate()
                } label: { Text(AppLanguage.text("添加框")).target() }.disabled(photo.boxes.count >= 12 || photo.image == nil)
                Spacer()
                Button {
                    guard photo.boxes.indices.contains(selected) else { return }
                    photo.removeBox(at:selected)
                    selected = max(0,selected-1)
                    invalidate()
                } label: { Text(AppLanguage.text("移除框")).target() }.foregroundStyle(Color.removal).disabled(photo.boxes.isEmpty)
            }
            Hairline()
            Button {
                dismiss()
                confirm()
            } label: {
                Text(photo.boxes.isEmpty ? AppLanguage.text("先添加框") : AppLanguage.text("确认 %@ 件，拆分", String(photo.boxes.count))).batchAction()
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
                }.position(x:frame.midX,y:frame.midY).accessibilityLabel(AppLanguage.text("选择第 %@ 件", String(i+1)))
            }
        }
    }
}

private func splitCopy(_ key: String, _ count: Int?) -> String {
    if let count { return AppLanguage.text(key, String(count)) }
    return AppLanguage.text(key)
}
