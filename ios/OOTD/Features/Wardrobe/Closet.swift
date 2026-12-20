import SwiftUI

private let closetSpread = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

@MainActor
struct Closet: View {
    @EnvironmentObject var book: Catalog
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
                    ForEach(["全部", "出游", "添置", "断舍离"], id: \.self) { name in
                        Button {
                            book.closetSegment = name
                            book.closetSelection.removeAll()
                            book.closetSelecting = false
                            failure = ""
                        } label: {
                            VStack(spacing: 6) {
                                Text(name).font(Magazine.serif(12.5)).tracking(1.2)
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
            case "添置": Shopping()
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
                failure = "最近删除暂时打不开"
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
                                       book.notify(outcome.toastText)
                                   })
                    .environmentObject(book)
            case .photo:
                PhotoDeleteFlow(onDeleted: { outcome in
                    cover = nil
                    finish()
                    book.notify(outcome.toastText)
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

    /// 顶部表头：普通态是大标题「衣橱」+ 更多菜单 + 齿轮；
    /// 选择态整体替换为「取消 / 已选 N 件 / 右侧留白」选择条（N=0 不显示已选文案），
    /// 下方仍显示大标题「衣橱」与分段栏，菜单与齿轮隐藏。
    @ViewBuilder private var header: some View {
        if book.closetSelecting {
            VStack(spacing: 8) {
                ZStack {
                    HStack {
                        Button {
                            book.closetSelecting = false
                            book.closetSelection.removeAll()
                            failure = ""
                        } label: {
                            Text("取消")
                                .font(Magazine.sans(11)).tracking(1.4)
                                .foregroundStyle(Color.ink)
                                .target()
                        }
                        .accessibilityIdentifier("closet-select-cancel")
                        Spacer()
                    }
                    if !book.closetSelection.isEmpty {
                        Text("已选 \(book.closetSelection.count) 件")
                            .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                    }
                }
                Text("衣橱").font(Magazine.serif(34)).tracking(1.2).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("衣橱").font(Magazine.serif(34)).tracking(1.2).foregroundStyle(Color.ink)
                Spacer(minLength: 4)
                Menu {
                    // 「选择」只在「全部」分段提供；固定进入选择态并清空已选（不做 toggle）。
                    if book.closetSegment == "全部" {
                        Button("选择") {
                            book.closetSelecting = true
                            book.closetSelection.removeAll()
                        }
                    }
                    Button("拍照批量删除") { failure = ""; cover = .photo }
                    Button("最近删除") { book.closetRoute = [TrashView.route] }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel("更多")
                .accessibilityIdentifier("closet-more-menu")
                Button { settings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel("设置")
                .accessibilityIdentifier("closet-settings-gear")
            }
        }
    }

    // MARK: - 全部页

    @ViewBuilder var allItems: some View {
        HStack(spacing: 0) {
            category(nil)
            ForEach([ClothingGroup.top, .outer, .bottom, .accessories], id: \.self) { category($0) }
        }
        if book.clothes.isEmpty {
            if book.loaded.contains(1) {
                Text("暂无单品").font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
            } else {
                ProgressView()
            }
        }
        if !failure.isEmpty {
            Text(failure).font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
        }
        ScrollView {
            LazyVGrid(columns: closetSpread, spacing: 16) {
                ForEach(book.clothes, id: \.id) { item in
                    if let id = item.id, filter?.includes(item) ?? true {
                        Button { tap(item, id) } label: {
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
                                    Text("抠图中…").font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("closet-card")
                    }
                }
            }
        }.refreshable { await book.refreshWardrobe() }
    }

    func category(_ group: ClothingGroup?) -> some View {
        let on = filter == group
        return Button { filter = group; if group != nil { book.closetSelecting = false; book.closetSelection.removeAll() } } label: {
            VStack(spacing: 5) {
                Text(group?.title ?? "全部")
                    .font(Magazine.sans(12)).tracking(0.8)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(on ? Color.ink : Color.ink.opacity(0.28))
                Rectangle()
                    .fill(on ? Color.ink : Color.clear)
                    .frame(width: 16, height: 1)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    func tap(_ item: Garment, _ id: String) {
        failure = ""
        if book.closetSelecting {
            if book.closetSelection.contains(id) { book.closetSelection.remove(id) }
            else if book.closetSelection.count < 200 { book.closetSelection.insert(id) }
            else { failure = "最多选择 200 件" }
        } else {
            editor = EditTarget(item: item)
        }
    }

    var tools: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 0) {
                Text("\(book.closetSelection.count) 件")
                    .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                    .padding(.leading, 16)
                Spacer()
                ForEach(["功能层", "颜色", "版型"], id: \.self) { key in
                    Button { editor = EditTarget(item: .blank, section: key) } label: {
                        Text(key).font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.ink).target()
                    }
                }
                // 拍合照删多件：多选操作栏里、红色垃圾桶左边的相机图标（规格 B3；与顶部文字入口同一动作）。
                Button { failure = ""; cover = .photo } label: {
                    Image(systemName: "camera")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("拍照批量删除")
                .accessibilityIdentifier("closet-photo-delete-toolbar")
                // 红色垃圾桶：不再用系统 confirmationDialog，改为打开确认清单页（DeleteConfirmSheet）。
                Button(role: .destructive) { openDeleteConfirm() } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Color.red)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("删除所选单品")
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
            failure = DeleteListNotice.readFailure
            return
        }
        let rows = DeleteConfirmBuilder.multiSelect(ids: Array(book.closetSelection), items: items)
        guard !rows.isEmpty else {
            failure = DeleteListNotice.noSelectionMatch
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
    @State private var failure = ""
    var body: some View {
        let colorRequired = section.isEmpty || section == "颜色"
        let valid = item.valid(section: section) && (!colorRequired || item.hasColor(in: book.options.palette))
        return Editor(title: section, valid: valid, save: save) {
            if let id = item.id {
                Photo(paths: item.paths, ratio: 1.2, identifier: "item-detail-photo")
                if !related.isEmpty {
                    Text("可搭灵感").frame(maxWidth: .infinity, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack {
                            ForEach(related) { link in
                                Button { dismiss(); book.open(link.id) } label: {
                                    Photo(paths: [link.preview_image_path, link.thumb_image_path]).frame(width: 104)
                                        .overlay(alignment: .bottomLeading) {
                                            Text(link.badge).font(.caption).padding(5).background(Color.paper)
                                        }
                                }
                            }
                        }
                    }
                }
                if !failure.isEmpty {
                    Retry(text: failure) { load(id) }
                }
            }
            Fields(item: $item, section: section)
            DeleteButton(title: "移出衣橱", confirmation: "确认移出") {
                guard let id = item.id else { return }
                let removed = try book.deleteItem(id)
                // ② 实际移出 0 件（已被别处移走/已不在衣橱）不得报「已移出」成功：给准确提示并关闭过期编辑页。
                if let notice = DeleteListNotice.singleDeleteFailure(removed: removed) {
                    book.reload()
                    finish()
                    dismiss()
                    book.notify(notice)
                    return
                }
                finish()
                dismiss()
                book.notify("已移出衣橱")
            }
        }.task { if let id = item.id { load(id) } }
    }

    func load(_ id: String) {
        if let fresh = book.item(id) { item = fresh }
        related = book.relatedLooks(itemId: id)
        failure = ""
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
            Text(item.style_type ?? "")
                .font(Magazine.serif(13)).tracking(0.4).lineLimit(1)
                .foregroundStyle(Color.ink)
            HStack(spacing: 5) {
                if let hex = item.color_hex {
                    Circle().fill(Color(hex: hex)).frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 0.5))
                }
                Text(item.color_name ?? "").tracking(0.8)
                Text(item.fit ?? "").tracking(0.8)
            }
            .font(Magazine.sans(10))
            .foregroundStyle(Color.captionInk)
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
