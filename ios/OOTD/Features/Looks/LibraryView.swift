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
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 2) {
                Text("灵感库").font(Magazine.serif(34)).tracking(1.2)
                Spacer()
                Button { settings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 17, weight: .light)).target()
                }
            }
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
                                NavigationLink(value: row.id) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Photo(paths: [row.preview_image_path, row.thumb_image_path], naturalSize: true,
                                              identifier: "look-cover")
                                        Text(row.counts.caption)
                                            .font(Magazine.sans(10.5)).tracking(1.1)
                                            .foregroundStyle(Color.captionInk)
                                            .lineLimit(1).minimumScaleFactor(0.7)
                                            .frame(maxWidth: .infinity, alignment: .leading)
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
        }.paperPage()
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
                    if rows.isEmpty { Text("暂无缺失").note().padding(.top, 12) }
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
                                    Text("\(labelFor(row.layer)) · \(row.lookCount) 套")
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
