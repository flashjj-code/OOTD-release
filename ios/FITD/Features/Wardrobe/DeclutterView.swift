import SwiftUI

private let declutterSpread = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

@MainActor
struct DeclutterView: View {
    @EnvironmentObject var book: Catalog
    let edit: (Garment) -> Void
    private enum LoadState { case loading, ready(DeclutterResult), failed }
    @State private var state = LoadState.loading
    @State private var expanded = false
    @State private var changes = PendingChanges<Bool>()
    @State private var request = 0
    @State private var removeArmed: String?

    var body: some View {
        ScrollView {
            if case .ready(let stored) = state {
                let result = projected(stored)
                VStack(spacing: 0) {
                    if !result.items.isEmpty {
                        Text(AppLanguage.text("入库满 14 天，还没有灵感用到"))
                            .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10)
                        cards(result.items, kept: false)
                    }
                    if !result.kept.isEmpty {
                        Button { expanded.toggle() } label: {
                            HStack {
                                Text(AppLanguage.text("已保留 %@ 件", String(result.kept.count)))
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
            case .loading: ProgressView().accessibilityIdentifier("declutter-progress")
            case .failed:
                VStack(spacing: 0) {
                    Text(AppLanguage.text("加载失败")).tracking(0.8).foregroundStyle(Color.captionInk)
                    Button { Task { await retry() } } label: { Text(AppLanguage.text("重试")).foregroundStyle(Color.ink).target() }
                        .accessibilityIdentifier("declutter-retry")
                }.font(Magazine.sans(11)).padding(.bottom, book.tabBarHeight)
            case .ready(let stored):
                let result = projected(stored)
                if result.items.isEmpty && !expanded {
                    Text(result.coldStart ? AppLanguage.text("灵感满 5 套后开启") : AppLanguage.text("暂无断舍离单品"))
                        .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                        .padding(.top, result.kept.isEmpty ? 0 : 44)
                        .padding(.bottom, book.tabBarHeight)
                        .allowsHitTesting(false)
                }
            }
        }
        .refreshable { await reload() }
        .task(id: book.revision) { await reload() }
    }

    private func projected(_ result: DeclutterResult) -> DeclutterResult {
        let all = result.items + result.kept
        let kept = Set(result.kept.map(\.selfKey))
        func isKept(_ item: Garment) -> Bool { changes[item.selfKey] ?? kept.contains(item.selfKey) }
        return DeclutterResult(coldStart: result.coldStart, totalLooks: result.totalLooks,
                               minLooksRequired: result.minLooksRequired,
                               items: all.filter { !book.removing.contains($0.selfKey) && !isKept($0) },
                               kept: all.filter { !book.removing.contains($0.selfKey) && isKept($0) })
    }

    private func cards(_ items: [Garment], kept: Bool) -> some View {
        LazyVGrid(columns: declutterSpread, spacing: 16) {
            ForEach(items, id: \.selfKey) { item in
                VStack(alignment: .leading, spacing: 0) {
                    Button { edit(item) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Photo(paths: item.paths)
                            Text(AppLanguage.text(item.style_type ?? ""))
                                .font(Magazine.serif(13)).tracking(0.4).lineLimit(1)
                                .foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier(kept ? "declutter-kept-card" : "declutter-card")
                    HStack(spacing: 4) {
                        Button {
                            guard let id = item.id else { return }
                            let token = withAnimation(feedbackAnimation()) { changes.begin(id, !kept) }
                            book.afterFeedback {
                                do {
                                    try book.store.setReminder(id, enabled: kept)
                                    request += 1
                                    if case .ready(let base) = state {
                                        var items = base.items.filter { $0.id != id }
                                        var saved = base.kept.filter { $0.id != id }
                                        if kept { items.append(item) } else { saved.append(item) }
                                        state = .ready(DeclutterResult(coldStart: base.coldStart, totalLooks: base.totalLooks,
                                                                      minLooksRequired: base.minLooksRequired, items: items, kept: saved))
                                    }
                                    changes.finish(id, token)
                                    Task { await reload() }
                                } catch {
                                    if withAnimation(feedbackAnimation(), { changes.finish(id, token) }) {
                                        book.notify(AppLanguage.text("保存失败，请重试"), failure: true)
                                    }
                                }
                            }
                        } label: {
                            Text(kept ? AppLanguage.text("恢复提醒") : AppLanguage.text("留着，不提醒"))
                                .font(Magazine.sans(11)).foregroundStyle(Color.captionInk).target()
                        }.buttonStyle(.plain).accessibilityIdentifier(kept ? "declutter-restore" : "declutter-keep")
                        if !kept, let id = item.id {
                            Button {
                                if removeArmed == id {
                                    removeArmed = nil
                                    book.afterFeedback {
                                        do { try book.deleteItem(id) }
                                        catch { book.notify(AppLanguage.text("保存失败，请重试"), failure: true) }
                                    }
                                } else { removeArmed = id }
                            } label: {
                                Text(removeArmed == id ? AppLanguage.text("确认移出") : AppLanguage.text("移出"))
                                    .font(Magazine.sans(11)).foregroundStyle(Color.red).target()
                            }.buttonStyle(.plain).accessibilityIdentifier("declutter-remove")
                        }
                    }
                }
            }
        }
    }

    private func retry() async {
        state = .loading
        await Task.yield()
        await reload()
    }

    private func reload() async {
        request += 1
        let token = request
        do {
            let result = try await book.declutter()
            guard request == token, !Task.isCancelled else { return }
            if result.kept.isEmpty { expanded = false }
            state = .ready(result)
        } catch {
            guard request == token, !Task.isCancelled else { return }
            if case .ready(let old) = state, !old.items.isEmpty || !old.kept.isEmpty { book.notify(AppLanguage.text("加载失败"), failure: true) }
            else { state = .failed }
        }
    }
}
