import SwiftUI

/// 最近删除（规格 B3）：只含衣橱单品，保留 30 天，到期后下次打开自动清理。
/// 由衣橱「全部」页右上角 `最近删除` 入口压入 `book.closetRoute`（Album 按 `TrashView.route` 分派），
/// 与现有详情页一致：不显示加号/底栏，左上角「返回」。
@MainActor
struct TrashView: View {
    /// 衣橱 NavigationStack 里最近删除页的路由值。
    static let route = "trash"

    private let spread = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
    @EnvironmentObject var book: Catalog
    @Environment(\.dismiss) private var dismiss
    /// 回收站列表加载状态机（纯逻辑可单测）：查询/清理异常显示「暂时打不开」而不是空态；
    /// ③ 清理失败后的 revision 刷新不会清掉错误态/用陈旧列表覆盖，只有成功重试才恢复。
    @State private var model = TrashListModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("最近删除")
                    .font(Magazine.serif(34)).tracking(1.2).foregroundStyle(Color.ink)
                    .accessibilityIdentifier("trash-title")
                Text("保留 30 天，到期后下次打开自动清理")
                    .font(Magazine.sans(11)).tracking(0.6).foregroundStyle(Color.captionInk)
                Text("仅含衣橱单品；不随备份导出，导入备份会清空")
                    .font(Magazine.sans(10)).tracking(0.5).foregroundStyle(Color.captionInk)
                Hairline().padding(.top, 2)
                if !model.loaded && !model.loadFailed {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                        .accessibilityIdentifier("trash-loading")
                } else if model.loadFailed {
                    VStack(spacing: 10) {
                        Text("最近删除暂时打不开，请重试")
                            .font(Magazine.serif(14)).tracking(0.8).foregroundStyle(Color.captionInk)
                            .accessibilityIdentifier("trash-error")
                        Button { load() } label: { Text("重试").target() }
                            .font(Magazine.sans(11)).tracking(1.0).foregroundStyle(Color.ink)
                            .accessibilityIdentifier("trash-retry")
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 40)
                } else if model.items.isEmpty {
                    Text("回收站是空的")
                        .font(Magazine.serif(14)).tracking(0.8).foregroundStyle(Color.captionInk)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                        .accessibilityIdentifier("trash-empty")
                } else {
                    LazyVGrid(columns: spread, spacing: 16) {
                        ForEach(model.items) { item in
                            TrashCard(item: item)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .paperPage()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("返回")
            }
        }
        // 首次进入：清理到期项并读取列表（即使零清理也会 reload 刷新衣橱角标，④/③）；
        // 之后任何 reload（找回/彻删/跨到期失败/重试/外部变更）都通过 revision 变化重新读列表。
        // 注意不能把 revision 作为 task id：purge 成功会自增 revision，作为 task id 会自激循环。
        .task { load() }
        .onChange(of: book.revision) { refreshItems() }
    }

    /// 进页/重试：先幂等清理到期项（`Catalog` 即使零清理也会 reload 刷新角标、成功后清除不可用状态），再读列表；
    /// 清理失败保持 `TrashListModel` 错误态（不显示空态/陈旧列表），由用户点重试。
    private func load() {
        model.load(purge: { _ = try book.purgeExpiredTrashIfNeeded() },
                   read: { try book.trashItems() })
    }

    /// revision 变化触发的自动刷新：回收站不可用（清理失败后）时保留错误态，不拿陈旧列表清掉错误；
    /// 只有成功重试（`load` 的 purge 成功清除 `trashUnavailable`）后才恢复列表。
    private func refreshItems() {
        model.refresh(unavailable: book.trashUnavailable,
                      read: { try book.trashItems() })
    }
}

/// 最近删除卡片：原图缩略（`originalImagePath` 优先，回退 preview/thumb）+ 款式名 + 还剩 N 天 / 今天到期 + 找回 / 彻底删除。
/// `彻底删除` 需再点一次 `确认彻底删除？`（规格 B3 的两步确认；不弹系统 dialog）。
@MainActor
private struct TrashCard: View {
    @EnvironmentObject var book: Catalog
    let item: TrashedItem
    @State private var armed = false
    @State private var busy = false

    private var daysText: String {
        let days = item.daysLeft(now: Date())
        return days == 0 ? "今天到期" : "还剩 \(days) 天"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Photo(paths: [item.originalImagePath, item.previewImagePath, item.thumbImagePath],
                  ratio: 0.75,
                  identifier: "trash-photo-\(item.id)")
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("trash-photo-\(item.id)")
            Text(item.title)
                .font(Magazine.serif(13)).tracking(0.4).foregroundStyle(Color.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(daysText)
                .font(Magazine.sans(10)).tracking(0.8).foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("trash-days-\(item.id)")
            HStack(spacing: 8) {
                Button {
                    restore()
                } label: {
                    Text("找回")
                        .font(Magazine.sans(10.5)).tracking(1.0).foregroundStyle(Color.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .overlay(Rectangle().strokeBorder(Color.hairlineStrong, lineWidth: 0.8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trash-restore-\(item.id)")
                .disabled(busy)

                Button {
                    purge()
                } label: {
                    Text(armed ? "确认彻底删除？" : "彻底删除")
                        .font(Magazine.sans(10.5)).tracking(0.6).foregroundStyle(trashAccent)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .overlay(Rectangle().strokeBorder(trashAccent.opacity(0.45), lineWidth: 0.8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trash-purge-\(item.id)")
                .disabled(busy)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trash-item")
    }

    private func restore() {
        guard !busy else { return }
        busy = true
        do {
            try book.restoreTrashItem(item.id)
            busy = false
            book.notify("已找回")
        } catch let failure as AppFailure {
            busy = false
            switch failure {
            case .exists: book.notify("该单品已存在")
            case .notFound: book.notify("已过期找不到了")
            default: book.notify(failure.message)
            }
        } catch {
            busy = false
            book.notify(message(error))
        }
    }

    private func purge() {
        guard !busy else { return }
        guard armed else {
            armed = true
            return
        }
        busy = true
        do {
            try book.purgeTrashItem(item.id)
            busy = false
            armed = false
            book.notify("已彻底删除")
        } catch let failure as AppFailure {
            busy = false
            armed = false
            switch failure {
            case .notFound: book.notify("已过期找不到了")
            default: book.notify(failure.message)
            }
        } catch {
            busy = false
            armed = false
            book.notify(message(error))
        }
    }
}

private let trashAccent = Color(hex: "#B83A3A")
