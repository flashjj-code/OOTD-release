import SwiftUI

extension View {
    func target() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
    func paperPage() -> some View {
        padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.paper.ignoresSafeArea())
    }
    func note() -> some View { font(.caption).foregroundStyle(Color.captionInk) }
}

struct Retry: View {
    var text = ""
    let action: () -> Void
    var body: some View {
        HStack {
            if !text.isEmpty { Text(text) }
            Button(action: action) { Text("重试").target() }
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
                            Text(labelFor(key)).font(Magazine.serif(13.5)).tracking(1.1)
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
                .accessibilityLabel("放大图片")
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
        let aspect = naturalSize ? image.map { $0.size.width / max(1, $0.size.height) } ?? ratio : ratio
        return Color.canvas.aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .accessibilityLabel("照片")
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
            .task(id: paths + [String(book.imageRetry)]) {
                image = nil
                failed = false
                let result = await book.image(paths: paths,
                                              scale: displayScale > 0 ? displayScale : nil)
                if !Task.isCancelled {
                    image = result
                    failed = result == nil
                }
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
    @Binding var settings: Bool
    @State private var deleteConfirmation = false
    @State private var deleteFailure = ""
    var body: some View {
        VStack(spacing: 12) {
            header
            SeasonBar()
            if book.looks.isEmpty {
                if book.loaded.contains(0) { Text("本季暂无灵感").note() } else { ProgressView() }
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
                                        Text(row.counts.libraryCaption)
                                            .font(Magazine.sans(10.5)).tracking(1.1)
                                            .foregroundStyle(Color.captionInk)
                                            .lineLimit(1).minimumScaleFactor(0.7)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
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
                }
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
                        Text("删除").frame(maxWidth: .infinity, minHeight: 48)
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
        .confirmationDialog("确认删除 \(book.lookSelection.count) 张灵感？", isPresented: $deleteConfirmation, titleVisibility: .visible) {
            Button("删除 \(book.lookSelection.count) 张灵感", role: .destructive) {
                var failed = 0
                for id in Array(book.lookSelection) {
                    do { try book.deleteLook(id); book.lookSelection.remove(id) }
                    catch { failed += 1 }
                }
                if failed > 0 { deleteFailure = "删除失败，请重试" }
                else { deleteFailure = ""; book.lookSelecting = false }
            }
            Button("取消", role: .cancel) {}
        }
        .paperPage()
    }

    /// 顶部表头：普通态是大标题「灵感库」+ 更多菜单 + 齿轮；
    /// 选择态整体替换为「取消 / 已选 N 张 / 右侧留白」选择条（N=0 不显示已选文案），
    /// 下方仍显示大标题「灵感库」，菜单与齿轮隐藏。
    @ViewBuilder private var header: some View {
        if book.lookSelecting {
            VStack(spacing: 8) {
                ZStack {
                    HStack {
                        Button {
                            book.lookSelecting = false
                            book.lookSelection.removeAll()
                            deleteFailure = ""
                        } label: {
                            Text("取消")
                                .font(Magazine.sans(11))
                                .foregroundStyle(Color.ink)
                                .target()
                        }
                        .accessibilityIdentifier("look-select-cancel")
                        Spacer()
                    }
                    if !book.lookSelection.isEmpty {
                        Text("已选 \(book.lookSelection.count) 张")
                            .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                    }
                }
                Text("灵感库").font(Magazine.serif(34)).tracking(1.2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(spacing: 2) {
                Text("灵感库").font(Magazine.serif(34)).tracking(1.2)
                Spacer()
                Menu {
                    Button("选择") {
                        deleteFailure = ""
                        book.lookSelecting = true
                        book.lookSelection.removeAll()
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel("更多")
                .accessibilityIdentifier("look-more-menu")
                Button { settings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 17, weight: .light)).target()
                }
                .accessibilityLabel("设置")
                .accessibilityIdentifier("look-settings-gear")
            }
        }
    }
}

@MainActor
struct Shopping: View {
    @EnvironmentObject var book: Catalog
    @State private var expanded: Int?
    var body: some View {
        VStack(spacing: 16) {
            SeasonBar()
            if let rows = book.needs {
                ScrollView {
                    if rows.isEmpty { EmptyView() }
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index]
                        Button {
                            expanded = expanded == index ? nil : index
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Sketch(style: row.style_type, layer: row.layer).frame(width: 64, height: 72)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(row.color_name + row.style_type)
                                        .font(Magazine.serif(13)).foregroundStyle(Color.ink)
                                    Text("\(labelFor(row.layer)) @ \(row.lookCount)套灵感")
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
                            }
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if expanded == index { Covers(ids: row.lookIds).padding(.vertical, 10) }
                        Hairline()
                    }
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
