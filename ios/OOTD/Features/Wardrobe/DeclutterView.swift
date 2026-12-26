import SwiftUI

private let declutterSpread = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

@MainActor
struct DeclutterView: View {
    @EnvironmentObject var book: Catalog
    let edit: (Garment) -> Void
    private enum LoadState { case loading, ready(DeclutterResult), failed }
    @State private var state = LoadState.loading
    @State private var expanded = false

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                if case .ready(let result) = state {
                    VStack(spacing: 0) {
                        if result.items.isEmpty {
                            Text(result.coldStart ? "灵感满 5 套后开启" : "暂无断舍离单品")
                                .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                                .frame(maxWidth: .infinity, minHeight: max(44, viewport.size.height - Album.barHeight
                                    - (result.kept.isEmpty ? 0 : 44)))
                        } else {
                            cards(result.items, kept: false)
                        }
                        if !result.kept.isEmpty {
                            Button { expanded.toggle() } label: {
                                HStack {
                                    Text("已保留 \(result.kept.count) 件")
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                }.font(Magazine.sans(11)).foregroundStyle(Color.captionInk).target()
                            }.accessibilityIdentifier("declutter-kept")
                            if expanded { cards(result.kept, kept: true) }
                        }
                    }.clearsTabBar()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollBounceBehavior(.always)
            .overlay {
                switch state {
                case .loading: ProgressView()
                case .failed:
                    VStack(spacing: 0) {
                        Text("加载失败").tracking(0.8).foregroundStyle(Color.captionInk)
                        Button { Task { await retry() } } label: { Text("重试").foregroundStyle(Color.ink).target() }
                            .accessibilityIdentifier("declutter-retry")
                    }.font(Magazine.sans(11)).padding(.bottom, Album.barHeight)
                case .ready: EmptyView()
                }
            }
            .refreshable { await reload() }
            .task(id: book.revision) { reload() }
        }
    }

    private func cards(_ items: [Garment], kept: Bool) -> some View {
        LazyVGrid(columns: declutterSpread, spacing: 16) {
            ForEach(items, id: \.selfKey) { item in
                VStack(alignment: .leading, spacing: 0) {
                    Button { edit(item) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Photo(paths: item.paths)
                            Text(item.style_type ?? "").font(Magazine.serif(13)).tracking(0.4).lineLimit(1)
                                .foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier(kept ? "declutter-kept-card" : "declutter-card")
                    Button {
                        guard let id = item.id else { return }
                        do {
                            try book.store.setReminder(id, enabled: kept)
                            reload()
                        } catch { book.notify("保存失败") }
                    } label: {
                        Text(kept ? "恢复提醒" : "留着，不提醒").font(Magazine.sans(11))
                            .foregroundStyle(Color.captionInk).target()
                    }.buttonStyle(.plain).accessibilityIdentifier(kept ? "declutter-restore" : "declutter-keep")
                }
            }
        }
    }

    private func retry() async {
        state = .loading
        await Task.yield()
        reload()
    }

    private func reload() {
        do {
            let result = try book.declutter()
            if result.kept.isEmpty { expanded = false }
            state = .ready(result)
        } catch {
            if case .ready(let old) = state, !old.items.isEmpty || !old.kept.isEmpty { book.notify("加载失败") }
            else { state = .failed }
        }
    }
}
