import SwiftUI

extension View {
    func target() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
    /// 带细线框的小按钮标签，框内任意位置可点。
    func boxTarget(_ inset: CGFloat = 8) -> some View {
        target().padding(.horizontal, inset).lineBox().contentShape(Rectangle())
    }
    func paperPage() -> some View {
        padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.paper.ignoresSafeArea())
    }
    func note() -> some View { font(.caption).foregroundStyle(Color.captionInk) }
    /// 首层页面的滚动内容末尾让出底栏高度。多选操作栏自带留白，出现时不再补。
    func clearsTabBar() -> some View { modifier(TabBarClearance()) }
}

private struct TabBarClearance: ViewModifier {
    @EnvironmentObject var book: Catalog
    func body(content: Content) -> some View {
        content.padding(.bottom, book.hasBatchBar ? 0 : book.tabBarHeight)
    }
}

struct Retry: View {
    var text = ""
    let action: () -> Void
    var body: some View {
        HStack {
            if !text.isEmpty { Text(text) }
            Button(action: action) { Text(AppLanguage.text("重试")).target() }
        }.foregroundStyle(Color.captionInk)
    }
}

struct SeasonBar: View {
    @EnvironmentObject var book: Catalog
    var body: some View { SeasonChoice(value: book.season) { book.choose($0) } }
}

struct SeasonChoice: View {
    let value: String
    let select: (String) -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(seasons, id: \.self) { key in
                    let on = value == key
                    Button { select(key) } label: {
                        VStack(spacing: 6) {
                            Text(AppLanguage.text(labelFor(key))).font(Magazine.serif(13.5)).tracking(1.1)
                                .foregroundStyle(Color.ink.opacity(on ? 1 : 0.28))
                            Rectangle().fill(on ? Color.ink : Color.clear).frame(width: 16, height: 1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Hairline()
        }
    }
}

struct Photo: View {
    @EnvironmentObject var book: Catalog
    @Environment(\.displayScale) private var displayScale
    let paths: [String]
    var ratio: CGFloat = 0.75
    var maxPixelEdge: Int? = nil
    var naturalSize = false
    var zoomable = false
    var zoomPaths: [String] = []
    var identifier = "photo"
    @State private var image: UIImage?
    @State private var failed = false
    @State private var zoomPhoto: ZoomPhoto?

    var body: some View {
        if zoomable {
            Button {
                zoomPhoto = ZoomPhoto(paths: zoomPaths.isEmpty ? paths : zoomPaths)
            } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLanguage.text("放大图片"))
                .accessibilityIdentifier(identifier)
                .acceptancePixels(image)
                .fullScreenCover(item: $zoomPhoto) { payload in
                    PreviewZoomPhoto(payload: payload)
                        .environmentObject(book)
                }
        } else {
            content
        }
    }

    private var content: some View {
        let paths = book.updatedPaths(self.paths)
        let aspect = naturalSize ? image.map { $0.size.width / max(1, $0.size.height) } ?? ratio : ratio
        return Color.canvas.aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .accessibilityLabel(AppLanguage.text("照片"))
                        .accessibilityIdentifier(identifier + "-loaded")
                        .acceptancePixels(image)
                } else if failed {
                    Image(systemName: "photo").foregroundStyle(Color.captionInk)
                } else {
                    ProgressView()
                }
            }
            .clipShape(Rectangle())
            .hairlineFrame()
            .task(id: paths.map(book.imageKey) + [String(maxPixelEdge ?? 0)]) {
                failed = false
                let scale = displayScale > 0 ? displayScale : UIScreen.main.scale
                let edge = maxPixelEdge.map { max(1,Int(CGFloat($0) / scale)) } ?? 800
                let result = await book.image(paths:paths, edge:edge, scale:scale)
                guard !Task.isCancelled else { return }
                image = result
                failed = result == nil
            }
    }
}

struct Covers: View {
    @EnvironmentObject var book: Catalog
    let ids: [String]
    var close: () -> Void = {}
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))]) {
            ForEach(ids, id: \.self) { id in
                if let thumb = book.lookThumb(id) {
                    Button { close(); book.open(id) } label: {
                        Photo(paths: [thumb])
                    }
                }
            }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var book: Catalog
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var settings: Bool
    @State private var deleteConfirmation = false
    @State private var deleting = false
    @State private var deleteFailure = ""
    var body: some View {
        VStack(spacing: 12) {
            header
            SeasonBar()
            if book.looks.isEmpty {
                if book.loaded.contains(0) { Text(AppLanguage.text("本季暂无灵感")).note() } else { ProgressView() }
            }
            ScrollView {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<2, id: \.self) { column in
                        let rows = book.looks.enumerated().compactMap { $0.offset % 2 == column ? $0.element : nil }
                        LazyVStack(spacing: 18) {
                            ForEach(rows) { row in
                                Button {
                                    if book.lookSelecting {
                                        if book.lookSelection.contains(row.id) { book.lookSelection.remove(row.id) }
                                        else { book.lookSelection.insert(row.id) }
                                    } else { book.open(row.id) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Photo(paths: [row.preview_image_path, row.thumb_image_path], naturalSize: true,
                                              identifier: "look-cover")
                                        Text(libraryText(row.counts))
                                            .font(Magazine.sans(10.5)).tracking(1.1)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityLabel(row.counts.displayCaption)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .contentShape(Rectangle())
                                    .overlay(alignment: .topTrailing) {
                                        if book.lookSelecting {
                                            Image(systemName: book.lookSelection.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(Color.ink).padding(8)
                                        }
                                    }
                                }.buttonStyle(.plain)
                                    .accessibilityIdentifier("look-card")
                            }
                        }.frame(maxWidth: .infinity)
                    }
                }.clearsTabBar()
            }
            .refreshable {
                await book.refreshLooks()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if book.lookSelecting {
                VStack(spacing: 4) {
                    Button(role: .destructive) {
                        deleteFailure = ""
                        deleteConfirmation = true
                    } label: {
                        Group {
                            if deleting { ProgressView().accessibilityLabel(AppLanguage.text("vo.deleting")) }
                            else { Text(AppLanguage.text("删除")) }
                        }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                    }
                    .disabled(book.lookSelection.isEmpty)
                    .accessibilityIdentifier("look-batch-delete")
                    .opacity(book.lookSelection.isEmpty ? 0.35 : 1)
                    .padding(.horizontal, 16)
                    .background(Color.paper)
                    if !deleteFailure.isEmpty {
                        Text(deleteFailure).font(Magazine.sans(11)).foregroundStyle(Color.red)
                    }
                }
            }
        }
        .disabled(deleting)
        .confirmationDialog(AppLanguage.text("确认删除 %@ 张灵感？", String(book.lookSelection.count)), isPresented: $deleteConfirmation, titleVisibility: .visible) {
            Button(AppLanguage.text("删除 %@ 张灵感", String(book.lookSelection.count)), role: .destructive) {
                let ids = Array(book.lookSelection)
                deleting = true
                book.afterFeedback {
                    defer { deleting = false }
                    let failed = book.deleteLooks(ids)
                    if failed > 0 { deleteFailure = AppLanguage.text("删除失败，请重试") }
                    else { deleteFailure = ""; book.lookSelecting = false }
                }
            }
            Button(AppLanguage.text("取消"), role: .cancel) {}
        } message: {
            Text(AppLanguage.text("删除后不能恢复"))
        }
        .paperPage()
    }

    private var header: some View {
        HStack(spacing: 2) {
            Text(AppLanguage.text("灵感库")).font(Magazine.serif(34)).tracking(1.2).lineLimit(1)
                .minimumScaleFactor(0.3)
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            Spacer()
            if book.lookSelecting {
                if !book.lookSelection.isEmpty {
                    Text(AppLanguage.text("已选 %@ 张", String(book.lookSelection.count)))
                        .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                }
                Button {
                    book.lookSelecting = false
                    book.lookSelection.removeAll()
                    deleteFailure = ""
                } label: {
                    Text(AppLanguage.text("取消"))
                        .font(Magazine.sans(11))
                        .foregroundStyle(Color.ink)
                        .target()
                }
                .accessibilityIdentifier("look-select-cancel")
            } else {
                Menu {
                    Button(AppLanguage.text("选择")) {
                        deleteFailure = ""
                        book.lookSelecting = true
                        book.lookSelection.removeAll()
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel(AppLanguage.text("更多"))
                .accessibilityIdentifier("look-more-menu")
                Button { settings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel(AppLanguage.text("设置"))
                .accessibilityIdentifier("look-settings-gear")
            }
        }
    }
}

@MainActor
struct Shopping: View {
    @EnvironmentObject var book: Catalog
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded: Int?
    // AX2 的横条刚超过插图下沿，AX3 起横条贴近行底。
    private var endPadding: CGFloat {
        if typeSize == .accessibility2 { return 2 }
        return typeSize >= .accessibility3 ? 6.5 : 0
    }

    var body: some View {
        VStack(spacing: 16) {
            SeasonBar()
            if let rows = book.needs {
                if book.looks.isEmpty && book.loaded.contains(0) {
                    Text(AppLanguage.text("本季暂无灵感")).note()
                } else if rows.isEmpty {
                    Text(AppLanguage.text("本季没有暂缺")).note()
                }
                ScrollView {
                    VStack {
                        ForEach(rows.indices, id: \.self) { index in
                            let row = rows[index]
                            Button {
                                expanded = expanded == index ? nil : index
                            } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Sketch(style: row.style_type, layer: row.layer).frame(width: 64, height: 72)
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(AppLanguage.garmentTitle(color: row.color_name, style: row.style_type))
                                            .font(Magazine.serif(13)).foregroundStyle(Color.ink)
                                        Text(AppLanguage.text("%@ @ %@套灵感", AppLanguage.text(labelFor(row.layer)), String(row.lookCount)))
                                            .font(Magazine.sans(10)).tracking(0.8).foregroundStyle(Color.captionInk)
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Rectangle().fill(Color.hairline)
                                                Rectangle().fill(Color.ink)
                                                    .frame(width: geo.size.width * barWidth(row.lookCount, rows[0].lookCount))
                                            }
                                        }.frame(height: 1.5)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: expanded == index ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .light)).foregroundStyle(Color.captionInk)
                                }
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if expanded == index { Covers(ids: row.lookIds).padding(.vertical, 10) }
                            Hairline()
                        }
                    }
                    .padding(.bottom, endPadding)
                    .clearsTabBar()
                }.id(book.revision)
            } else {
                Spacer()
            }
        }
        .task(id: book.season + "#" + String(book.revision)) {
            book.scanNeeds()
        }
        .onChange(of: book.revision) {
            expanded = nil
        }
    }

    func barWidth(_ count: Int, _ top: Int) -> CGFloat {
        min(1, max(0, CGFloat(count) / CGFloat(max(1, top))))
    }
}

private func libraryText(_ counts: Look.Counts) -> AttributedString {
    var text = AttributedString()
    for (count, name) in [(counts.hit, AppLanguage.text("已有")), (counts.alt, AppLanguage.text("相近")), (counts.miss, AppLanguage.text("暂缺"))] where count > 0 {
        if !text.characters.isEmpty { text += AttributedString("\u{00a0}· ") }
        var part = AttributedString("\(count)\u{00a0}" + name.map { String($0) }.joined(separator: "\u{2060}"))
        part.foregroundColor = name == AppLanguage.text("暂缺") ? Color.captionInk : Color.ink
        text += part
    }
    return text
}
