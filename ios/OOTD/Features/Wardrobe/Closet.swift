import SwiftUI

/// 每栏按最宽标题预留空间，整行不够时交给横向滚动。
private struct CategoryRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = (sizes.map(\.width).max() ?? 0) * CGFloat(subviews.count)
        return CGSize(width: max(width, proposal.width ?? 0), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = bounds.width / CGFloat(subviews.count)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(index) * width, y: bounds.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

private let closetSpread = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

@MainActor
struct Closet: View {
    @EnvironmentObject var book: Catalog
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var categoryFontSize: CGFloat = 12
    @Binding var settings: Bool
    @State private var filter: ClothingGroup?
    @State private var editor: EditTarget?
    @State private var failure = ""
    @State private var cover: FullScreen?

    struct EditTarget: Identifiable {
        let id = UUID()
        var item: Garment
        var section = ""
    }

    /// 确认清单弹层载荷：多选入口把已选单品与衣橱快照一次算好，避免删除后行数据变化。
    struct ConfirmState: Identifiable {
        let id = UUID()
        let rows: [DeleteConfirmRow]
        let items: [WardrobeItem]
        let source: TrashSource
    }

    /// 两个全屏入口共用一个 `fullScreenCover(item:)`（多选确认清单 / 拍合照删多件），
    /// 避免同一视图挂多个 fullScreenCover 时的呈现竞争。
    enum FullScreen: Identifiable {
        case confirm(ConfirmState)
        case photo

        var id: String {
            switch self {
            case .confirm(let state): return state.id.uuidString
            case .photo: return "photo-delete"
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(["全部", "出游", "暂缺", "断舍离"], id: \.self) { name in
                        Button {
                            book.closetSegment = name
                            book.closetSelection.removeAll()
                            book.closetSelecting = false
                            failure = ""
                        } label: {
                            VStack(spacing: 6) {
                                Text(AppLanguage.text(name)).font(Magazine.serif(12.5)).tracking(1.2)
                                    .foregroundStyle(book.closetSegment == name ? Color.ink : Color.ink.opacity(0.28))
                                    .lineLimit(1).minimumScaleFactor(0.9)
                                Rectangle()
                                    .fill(book.closetSegment == name ? Color.ink : Color.clear)
                                    .frame(width: 18, height: 1)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Hairline()
            }
            switch book.closetSegment {
            case "出游": TripView()
            case "暂缺": Shopping()
            case "断舍离": DeclutterView { editor = EditTarget(item: $0) }
            default: allItems
            }
        }
        // 多选操作底栏：与 Album 的常规双 Tab 底栏互斥（isBatchEditing 时全局底栏收起），
        // 这样这条 inset 就是唯一的底部安全区占用者，不会被双 Tab 底栏盖住。
        .safeAreaInset(edge: .bottom, spacing: 0) { if book.isBatchEditing { tools } }
        .paperPage()
        .task {
            // P1 第 2 轮：回收站查询/清理改为 throws；失败不能静默当空，衣橱页给可见提示（进入最近删除页会再试并展示错误态）。
            do {
                _ = try book.purgeExpiredTrashIfNeeded()
            } catch {
                failure = AppLanguage.text("最近删除暂时打不开")
            }
        }
        .sheet(item: $editor) { target in
            ItemEditor(item: target.item, section: target.section, ids: Array(book.closetSelection)) { finish() }
        }
        .fullScreenCover(item: $cover) { destination in
            switch destination {
            case .confirm(let state):
                DeleteConfirmSheet(rows: state.rows,
                                   source: state.source,
                                   items: state.items,
                                   onCancel: { cover = nil },
                                   onDeleted: { outcome in
                                       cover = nil
                                       finish()
                                       book.notify(outcome.localizedToast)
                                   })
                    .environmentObject(book)
            case .photo:
                PhotoDeleteFlow(onDeleted: { outcome in
                    cover = nil
                    finish()
                    book.notify(outcome.localizedToast)
                }, onFallbackToMultiSelect: {
                    // 识别失败「返回多选」：关闭拍合照流程，保留/进入衣橱多选态（不清已选集合）。
                    cover = nil
                    failure = ""
                    book.closetSelecting = true
                })
                .environmentObject(book)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(AppLanguage.text("衣橱")).font(Magazine.serif(34)).tracking(1.2).lineLimit(1)
                .minimumScaleFactor(0.3)
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                .foregroundStyle(Color.ink)
            Spacer(minLength: 4)
            if book.closetSelecting {
                if !book.closetSelection.isEmpty {
                    Text(AppLanguage.text("已选 %@ 件", String(book.closetSelection.count)))
                        .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                }
                Button {
                    book.closetSelecting = false
                    book.closetSelection.removeAll()
                    failure = ""
                } label: {
                    Text(AppLanguage.text("取消"))
                        .font(Magazine.sans(11)).tracking(1.4)
                        .foregroundStyle(Color.ink)
                        .target()
                }
                .accessibilityIdentifier("closet-select-cancel")
            } else {
                Menu {
                    // 「选择」只在「全部」分段提供；固定进入选择态并清空已选（不做 toggle）。
                    if book.closetSegment == "全部" {
                        Button(AppLanguage.text("选择")) {
                            book.closetSelecting = true
                            book.closetSelection.removeAll()
                        }
                    }
                    Button(AppLanguage.text("拍照批量删除")) { failure = ""; cover = .photo }
                    Button(AppLanguage.text("最近删除")) { book.closetRoute = [TrashView.route] }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel(AppLanguage.text("更多"))
                .accessibilityIdentifier("closet-more-menu")
                Button { settings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel(AppLanguage.text("设置"))
                .accessibilityIdentifier("closet-settings-gear")
            }
        }
    }

    // MARK: - 全部页

    @ViewBuilder private var categories: some View {
        category(nil)
        ForEach([ClothingGroup.top, .outer, .bottom, .accessories], id: \.self) { category($0) }
    }

    @ViewBuilder var allItems: some View {
        ViewThatFits(in: .horizontal) {
            CategoryRow { categories }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) { categories }
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        let visible = book.clothes.filter { !book.removing.contains($0.selfKey) }
        let filtered = visible.filter { filter?.includes($0) ?? true }
        if filtered.isEmpty {
            if book.loaded.contains(1) {
                Text(AppLanguage.text("暂无单品")).font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
            } else {
                ProgressView()
            }
        }
        if !failure.isEmpty {
            Text(failure).font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
        }
        ScrollView {
            LazyVGrid(columns: closetSpread, spacing: 16) {
                ForEach(filtered, id: \.id) { item in
                    if let id = item.id {
                        let card = Button { tap(item, id) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Photo(paths: item.paths)
                                    .overlay(alignment: .topTrailing) {
                                        if book.closetSelecting {
                                            Image(systemName: book.closetSelection.contains(id) ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 15, weight: .light))
                                                .foregroundStyle(Color.ink)
                                                .padding(6)
                                                .background(Circle().fill(Color.paper))
                                                .padding(6)
                                        }
                                    }
                                GarmentLabel(item: item)
                                if item.cutout_status == "pending" {
                                    Text(AppLanguage.text("抠图中…")).font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("closet-card")
                        #if DEBUG && targetEnvironment(simulator)
                        if AcceptanceFixture.backupEvidenceID != nil {
                            card.accessibilityValue(id)
                        } else {
                            card
                        }
                        #else
                        card
                        #endif
                    }
                }
            }.clearsTabBar()
        }.refreshable { await book.refreshWardrobe() }
    }

    func category(_ group: ClothingGroup?) -> some View {
        let on = filter == group
        return Button { filter = group } label: {
            VStack(spacing: 5) {
                Text(AppLanguage.text(group?.title ?? "全部"))
                    .font(Magazine.sans(categoryFontSize)).tracking(0.8)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(on ? Color.ink : Color.ink.opacity(0.28))
                Rectangle()
                    .fill(on ? Color.ink : Color.clear)
                    .frame(width: 16, height: 1)
            }
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    func tap(_ item: Garment, _ id: String) {
        failure = ""
        if book.closetSelecting {
            if book.closetSelection.contains(id) { book.closetSelection.remove(id) }
            else if book.closetSelection.count < 200 { book.closetSelection.insert(id) }
            else { failure = AppLanguage.text("最多选择 200 件") }
        } else {
            editor = EditTarget(item: item)
        }
    }

    var tools: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 0) {
                Text(AppLanguage.text("%@ 件", String(book.closetSelection.count)))
                    .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                    .padding(.leading, 16)
                Spacer()
                // 红色垃圾桶：不再用系统 confirmationDialog，改为打开确认清单页（DeleteConfirmSheet）。
                Button(role: .destructive) { openDeleteConfirm() } label: {
                    Text(AppLanguage.text("移出衣橱"))
                        .font(Magazine.sans(12))
                        .foregroundStyle(Color.red)
                        .frame(minWidth: 104, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(AppLanguage.text("移出衣橱"))
                .padding(.trailing, 6)
            }
            .padding(.bottom, 6)
        }.background(Color.paper)
    }

    /// 多选入口 → 确认清单：1 行 = 1 个已选衣橱单品（默认全选）。
    /// ② 读取失败（错误提示）与无匹配（所选都已不在衣橱 → 空清单提示）分开，不混。
    func openDeleteConfirm() {
        failure = ""
        let items: [WardrobeItem]
        do {
            items = try book.deleteCandidates()
        } catch {
            failure = AppLanguage.text(DeleteListNotice.readFailure)
            return
        }
        let rows = DeleteConfirmBuilder.multiSelect(ids: Array(book.closetSelection), items: items)
        guard !rows.isEmpty else {
            failure = AppLanguage.text(DeleteListNotice.noSelectionMatch)
            return
        }
        cover = .confirm(ConfirmState(rows: rows, items: items, source: .app))
    }

    func finish() {
        book.closetSelecting = false
        book.closetSelection.removeAll()
        failure = ""
    }
}

@MainActor
struct ItemEditor: View {
    @EnvironmentObject var book: Catalog
    @Environment(\.dismiss) var dismiss
    @State var item: Garment
    let section: String
    let ids: [String]
    let finish: () -> Void
    @State private var related = [RelatedLook]()
    @State private var confirmingDiscard = false
    @State private var discardLookID: String?
    private var isDirty: Bool { item != (originalItem ?? item) }
    @State private var originalItem: Garment?
    var body: some View {
        let colorRequired = section.isEmpty || section == "颜色"
        let valid = item.valid(section: section) && (!colorRequired || item.hasColor(in: book.options.palette))
        return Editor(title: section, valid: valid, isDirty: isDirty, save: save) {
            if item.id != nil {
                Photo(paths: item.paths, ratio: 1.2, identifier: "item-detail-photo")
                if !related.isEmpty {
                    Text(AppLanguage.text("可搭灵感")).frame(maxWidth: .infinity, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack {
                            ForEach(related) { link in
                                Button {
                                    if isDirty { discardLookID = link.id; confirmingDiscard = true }
                                    else { dismiss(); book.open(link.id) }
                                } label: {
                                    Photo(paths: [link.preview_image_path, link.thumb_image_path]).frame(width: 104)
                                        .overlay(alignment: .bottomLeading) {
                                            Text(AppLanguage.text(link.badge)).font(.caption).padding(5).background(Color.paper)
                                        }
                                }
                            }
                        }
                    }
                }
            }
            Fields(item: $item, section: section)
            VStack(spacing: 2) {
                DeleteButton(title: AppLanguage.text("移出衣橱"), confirmation: AppLanguage.text("确认移出")) {
                guard let id = item.id else { return }
                guard withAnimation(feedbackAnimation(), { book.removing.insert(id).inserted }) else { return }
                finish()
                dismiss()
                book.afterFeedback {
                    do {
                        let removed = try book.deleteItem(id)
                        book.removing.remove(id)
                        if let notice = DeleteListNotice.singleDeleteFailure(removed: removed) {
                            book.notify(AppLanguage.text(notice), failure: true)
                        } else {
                            book.notify(AppLanguage.text("已移出衣橱"))
                        }
                    } catch {
                        _ = withAnimation(feedbackAnimation()) { book.removing.remove(id) }
                        book.notify(AppLanguage.text("undo.remove"), failure: true)
                    }
                }
                }
                Text(AppLanguage.text("30 天内可在「最近删除」找回"))
                    .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
            }
        }
        .confirmationDialog(AppLanguage.text("放弃未保存内容？"), isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button(AppLanguage.text("放弃"), role: .destructive) {
                if let link = related.first(where: { $0.id == discardLookID }) { dismiss(); book.open(link.id) }
                discardLookID = nil
            }
            Button(AppLanguage.text("取消"), role: .cancel) {}
        }
        .task {
            if let id = item.id { load(id) }
            originalItem = item
        }
    }

    func load(_ id: String) {
        if let fresh = book.item(id) { item = fresh; originalItem = fresh }
        related = book.relatedLooks(itemId: id)
    }

    func save() async throws {
        if let id = item.id {
            try book.updateItem(id, garment: item)
        } else {
            try book.batchUpdate(ids: ids, section: section, garment: item)
        }
        finish()
    }
}

struct GarmentLabel: View {
    let item: Garment
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLanguage.text(item.style_type ?? ""))
                .font(Magazine.serif(13)).tracking(0.4).lineLimit(1)
                .foregroundStyle(Color.ink)
            HStack(spacing: 5) {
                if let hex = item.color_hex {
                    Circle().fill(Color(hex: hex)).frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 0.5))
                }
                Text(AppLanguage.text(item.color_name ?? "")).tracking(0.8)
            }
            .font(Magazine.sans(10))
            .foregroundStyle(Color.captionInk)
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
