import SwiftUI

private let closetSpread = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

@MainActor
struct Closet: View {
    @EnvironmentObject var book: Catalog
    @State private var filter: ClothingGroup?
    @State private var editor: EditTarget?
    @State private var deleting = false
    @State private var failure = ""

    struct EditTarget: Identifiable {
        let id = UUID()
        var item: Garment
        var section = ""
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("衣橱").font(Magazine.serif(34)).tracking(1.2).foregroundStyle(Color.ink)
                Spacer()
                if book.closetSegment == "全部" {
                    Button { book.closetSelecting.toggle(); book.closetSelection.removeAll() } label: {
                        Text(book.closetSelecting ? "取消" : "多选")
                            .font(Magazine.sans(11)).tracking(1.4).foregroundStyle(Color.ink)
                            .target()
                    }
                }
            }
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
        .sheet(item: $editor) { target in
            ItemEditor(item: target.item, section: target.section, ids: Array(book.closetSelection)) { finish() }
        }
    }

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
        return Button { filter = group } label: {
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
                // 显式垃圾桶删除入口：红色、44×44 热区，点一下仍走二次确认。
                Button(role: .destructive) { deleting = true } label: {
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
        .confirmationDialog("删除所选 \(book.closetSelection.count) 件单品？", isPresented: $deleting, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                let ids = Array(book.closetSelection)
                do {
                    try book.deleteItems(ids)
                    finish()
                    book.notify("已移出衣橱")
                } catch {
                    failure = message(error)
                }
            }
            Button("取消", role: .cancel) {}
        }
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
            if let id = item.id {
                DeleteButton(title: "移出衣橱", confirmation: "确认移出") {
                    try book.deleteItem(id)
                    finish()
                    dismiss()
                    book.notify("已移出衣橱")
                }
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
