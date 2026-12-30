import SwiftUI

/// 删除确认清单（规格 B3）：全屏杂志风，两个入口共用组件、行模型不同。
/// - 多选入口：1 行 = 1 个已选衣橱单品（原图 56pt + 名称 + 色/版型/层 + 勾选圈，默认全选）。
/// - 拍合照入口：1 行 = 1 个识别件（合照裁切缩略图 + 识别信息 + 候选 chips；唯一最高分默认勾选，
///   并列最高分全部列出默认不勾，无候选行灰字「衣橱里没找到这件」且不可移出）。
/// - 相似款提示两入口相同：对当前被勾选的单品，若衣橱另有相似款则整行醒目色边 + `还有相似款`
///   可展开列出相似单品；顶部提示条 `其中 N 件有相似款，确认是同一件再删`。
@MainActor
struct DeleteConfirmSheet: View {
    @EnvironmentObject var book: Catalog

    let rows: [DeleteConfirmRow]
    let source: TrashSource
    let thumbnails: [String: UIImage]
    /// 打开清单时的衣橱快照：删除后到弹层收起动画期间仍按快照渲染，避免行内容闪成「已不在衣橱」。
    let snapshotItems: [WardrobeItem]
    let onCancel: () -> Void
    let onDeleted: (DeleteSubmitOutcome) -> Void

    @State private var selection: DeleteSelectionModel
    @State private var expanded = Set<String>()
    @State private var failure = ""
    @State private var busy = false

    init(rows: [DeleteConfirmRow],
         source: TrashSource = .app,
         thumbnails: [String: UIImage] = [:],
         items: [WardrobeItem] = [],
         onCancel: @escaping () -> Void,
         onDeleted: @escaping (DeleteSubmitOutcome) -> Void) {
        self.rows = rows
        self.source = source
        self.thumbnails = thumbnails
        self.snapshotItems = items
        self.onCancel = onCancel
        self.onDeleted = onDeleted
        _selection = State(initialValue: DeleteSelectionModel(rows: rows))
    }

    var body: some View {
        let similar = similarMap
        return VStack(spacing: 0) {
            header(similarCount: similar.count)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        rowView(row, similarMap: similar)
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("delete-confirm-list")
            }
            footer
        }
        .paperPage()
        .interactiveDismissDisabled()
        .disabled(busy)
    }

    // MARK: - 派生数据

    /// 只用打开清单时的衣橱快照（读取失败已在 Closet/PhotoDeleteFlow 的 throws 读取处拦截，不再在这里静默回落空衣橱）。
    private var items: [WardrobeItem] { snapshotItems }

    private var byId: [String: WardrobeItem] {
        Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// 当前勾选单品 → 衣橱里的相似款（仅保留非空项）。一次 body 只算一次。
    private var similarMap: [String: [WardrobeItem]] {
        let all = items
        var result = [String: [WardrobeItem]]()
        for id in selection.selectedIds {
            let list = DeleteSimilarity.similarItems(to: id, in: all)
            if !list.isEmpty { result[id] = list }
        }
        return result
    }

    // MARK: - 头部

    private func header(similarCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AppLanguage.text("即将移出衣橱"))
                .font(Magazine.serif(26)).tracking(1.0).foregroundStyle(Color.ink)
                .accessibilityIdentifier("delete-confirm-title")
            Text((rows.first?.piece?.sourceCount ?? 0) > rows.count
                 ? AppLanguage.text("可能有漏件 · 移出后 30 天内可在「最近删除」找回")
                 : AppLanguage.text("移出后 30 天内可在「最近删除」找回"))
                .font(Magazine.sans(11)).tracking(0.6).foregroundStyle(Color.captionInk)
            if similarCount > 0 {
                Text(AppLanguage.text("其中 %@ 件有相似款，确认是同一件再删", String(similarCount)))
                    .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(deleteAccent)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(deleteAccent.opacity(0.08))
                    .overlay(Rectangle().strokeBorder(deleteAccent.opacity(0.35), lineWidth: 0.8))
                    .accessibilityIdentifier("delete-confirm-similar-hint")
            }
            Hairline()
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    // MARK: - 行

    private func rowView(_ row: DeleteConfirmRow, similarMap: [String: [WardrobeItem]]) -> some View {
        let selectedId = selection.selectedItem(for: row)
        let similar = selectedId.flatMap { similarMap[$0] } ?? []
        return VStack(alignment: .leading, spacing: 8) {
            if row.kind == .multiSelect {
                multiRow(row, selectedId: selectedId, similar: similar)
            } else {
                photoRow(row, selectedId: selectedId, similar: similar)
            }
            if !similar.isEmpty && expanded.contains(row.id) {
                similarList(similar)
            }
        }
        .padding(10)
        .background(Color.card)
        .overlay(Rectangle().strokeBorder(similar.isEmpty ? Color.hairline : deleteAccent,
                                          lineWidth: similar.isEmpty ? 0.8 : 1.5))
    }

    /// 多选入口行：衣橱原图（originalImagePath，56pt）+ 名称 + 色/版型/层 + 勾选圈。
    private func multiRow(_ row: DeleteConfirmRow, selectedId: String?, similar: [WardrobeItem]) -> some View {
        let item = row.itemId.flatMap { byId[$0] }
        let selected = selectedId != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                if let item {
                    Photo(paths: [item.originalImagePath, item.previewImagePath],
                          ratio: 0.75,
                          identifier: "delete-confirm-photo-\(item.id)")
                        .frame(width: 56)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("delete-confirm-photo-\(item.id)")
                        .modifier(OriginalPathValue(path: item.originalImagePath))
                } else {
                    Rectangle().fill(Color.canvas).frame(width: 56, height: 70).hairlineFrame()
                }
                Button {
                    selection.toggle(rowID: row.id, itemID: row.itemId ?? "")
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.map { AppLanguage.garmentTitle(color: $0.colorName, style: $0.styleType) } ?? AppLanguage.text("已不在衣橱"))
                                .font(Magazine.serif(13)).tracking(0.4).foregroundStyle(Color.ink)
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let item {
                                Text("\(AppLanguage.text(item.colorName)) · \(Self.layersLabel(item.layers))")
                                    .font(Magazine.sans(10)).tracking(0.5).foregroundStyle(Color.captionInk)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19, weight: .light))
                            .foregroundStyle(deleteAccent)
                            .frame(width: 36, height: 44)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("delete-confirm-row-\(row.id)")
                .accessibilityLabel(multiRowLabel(item))
                .accessibilityValue(selected ? AppLanguage.text("已勾选") : AppLanguage.text("未勾选"))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(item == nil)
            }
            if let selectedId, !similar.isEmpty {
                similarBadge(rowID: row.id, itemID: selectedId)
                    .padding(.leading, 66)
            }
        }
    }

    /// 拍合照入口行：左边合照裁切缩略图 + 识别信息；下边是衣橱候选 chips（1 个识别件 = 1 行）。
    private func photoRow(_ row: DeleteConfirmRow, selectedId: String?, similar: [WardrobeItem]) -> some View {
        let piece = row.piece
        let selected = selectedId != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if let image = thumbnails[row.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipped()
                        .hairlineFrame()
                        .accessibilityLabel(AppLanguage.text("合照裁切"))
                        .accessibilityIdentifier("delete-confirm-piece-thumb-\(row.id)")
                        .acceptancePixels(image)
                } else {
                    Rectangle().fill(Color.canvas)
                        .frame(width: 56, height: 56)
                        .hairlineFrame()
                        .overlay(Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(Color.captionInk))
                }
                Button {
                    selection.toggleRow(row)
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(piece.map(Self.pieceTitle) ?? AppLanguage.text("识别件"))
                                .font(Magazine.serif(13)).tracking(0.4).foregroundStyle(Color.ink)
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let piece {
                                Text("\(AppLanguage.text(piece.colorName.isEmpty ? "颜色待确认" : piece.colorName)) · \(Self.layersLabel(piece.layers))")
                                    .font(Magazine.sans(10)).tracking(0.5).foregroundStyle(Color.captionInk)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19, weight: .light))
                            .foregroundStyle(row.hasCandidates ? deleteAccent : Color.ink.opacity(0.2))
                            .frame(width: 36, height: 44)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("delete-confirm-row-\(row.id)")
                .accessibilityLabel(photoRowLabel(row))
                .accessibilityValue(selected ? AppLanguage.text("已勾选") : AppLanguage.text("未勾选"))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(!row.hasCandidates)
            }
            if let selectedId, !similar.isEmpty {
                similarBadge(rowID: row.id, itemID: selectedId)
                    .padding(.leading, 66)
            }
            if row.candidateIds.isEmpty {
                Text(AppLanguage.text(DeleteListNotice.noCandidate))
                    .font(Magazine.sans(11)).tracking(0.5).foregroundStyle(Color.captionInk)
                    .accessibilityIdentifier("delete-confirm-missing-\(row.id)")
            } else {
                if selectedId == nil {
                    if row.isLowConfidence {
                        Text(row.isTied ? AppLanguage.text("并列异色候选，请确认后点选") : AppLanguage.text("异色候选，请确认后点选"))
                            .font(Magazine.sans(10)).tracking(0.5).foregroundStyle(deleteAccent.opacity(0.85))
                            .accessibilityIdentifier("delete-confirm-low-confidence-\(row.id)")
                    } else if row.isTied {
                        Text(AppLanguage.text("并列候选，点选一件"))
                            .font(Magazine.sans(10)).tracking(0.5).foregroundStyle(deleteAccent.opacity(0.85))
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(row.candidateIds, id: \.self) { itemId in
                            chipView(rowID: row.id, itemId: itemId, selected: selectedId == itemId)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    /// 候选 chip：衣橱原图缩略图 + 名称（整块可点）；点选即勾选该件，再点取消；并列时点另一个即改选。
    private func chipView(rowID: String, itemId: String, selected: Bool) -> some View {
        Group {
            if let item = byId[itemId] {
                Button {
                    selection.toggle(rowID: rowID, itemID: itemId)
                } label: {
                    HStack(spacing: 6) {
                        Photo(paths: [item.originalImagePath, item.previewImagePath],
                              ratio: 1,
                              identifier: "delete-confirm-chip-photo-\(item.id)")
                            .frame(width: 30)
                        Text(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType))
                            .font(Magazine.sans(10.5)).tracking(0.4).foregroundStyle(Color.ink)
                            .lineLimit(1).minimumScaleFactor(0.75)
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .medium)).foregroundStyle(Color.ink)
                        }
                    }
                    .padding(.leading, 5)
                    .padding(.trailing, 8)
                    .padding(.vertical, 4)
                    .frame(minHeight: 44)
                    .background(selected ? Color.ink.opacity(0.06) : Color.paper)
                    .overlay(Rectangle().strokeBorder(selected ? Color.ink : Color.hairline,
                                                      lineWidth: selected ? 1.2 : 0.8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("delete-confirm-chip-\(item.id)")
                .accessibilityLabel(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType))
                .accessibilityValue(selected ? AppLanguage.text("已勾选") : AppLanguage.text("未勾选"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: - 相似款

    private func similarBadge(rowID: String, itemID: String) -> some View {
        let open = expanded.contains(rowID)
        return Button {
            if open { expanded.remove(rowID) } else { expanded.insert(rowID) }
        } label: {
            HStack(spacing: 3) {
                Text(AppLanguage.text("还有相似款")).font(Magazine.sans(10)).tracking(0.5).foregroundStyle(deleteAccent)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .regular)).foregroundStyle(deleteAccent)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .overlay(Rectangle().strokeBorder(deleteAccent.opacity(0.45), lineWidth: 0.8))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("similar-badge-\(itemID)")
        .accessibilityLabel(AppLanguage.text("还有相似款"))
        .accessibilityValue(open ? AppLanguage.text("已展开") : AppLanguage.text("已收起"))
    }

    private func similarList(_ similar: [WardrobeItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLanguage.text("衣橱里还有：%@", similar.map { AppLanguage.garmentTitle(color: $0.colorName, style: $0.styleType) }.joined(separator: AppLanguage.text("、"))))
                .font(Magazine.sans(10.5)).tracking(0.5).foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("similar-list")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(similar, id: \.id) { item in
                        VStack(spacing: 3) {
                            Photo(paths: [item.previewImagePath, item.originalImagePath],
                                  ratio: 0.75,
                                  identifier: "similar-photo-\(item.id)")
                                .frame(width: 40)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("similar-photo-\(item.id)")
                            Text(AppLanguage.garmentTitle(color: item.colorName, style: item.styleType)).font(Magazine.sans(9)).tracking(0.2)
                                .foregroundStyle(Color.captionInk).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(width: 56)
                    }
                }
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
    }

    // MARK: - 底部操作栏

    private var footer: some View {
        VStack(spacing: 6) {
            if !failure.isEmpty {
                Text(failure)
                    .font(Magazine.sans(11)).tracking(0.5).foregroundStyle(deleteAccent)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Hairline()
            HStack(spacing: 10) {
                Button {
                    selection.toggleAll()
                } label: {
                    Text(selection.allActionableSelected ? AppLanguage.text("取消全选") : AppLanguage.text("全选"))
                        .font(Magazine.sans(11)).tracking(1.0).foregroundStyle(Color.ink)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("delete-confirm-select-all")
                .disabled(!selection.hasActionableRows || busy)
                .opacity(selection.hasActionableRows ? 1 : 0.35)

                Button {
                    onCancel()
                } label: {
                    Text(AppLanguage.text("取消"))
                        .font(Magazine.sans(11)).tracking(1.0).foregroundStyle(Color.ink)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("delete-confirm-cancel")
                .disabled(busy)

                Spacer(minLength: 0)

                if selection.count == 0 {
                    Text(AppLanguage.text("至少留一件"))
                        .font(Magazine.sans(10)).tracking(0.5).foregroundStyle(deleteAccent)
                        .accessibilityIdentifier("delete-confirm-minimum")
                }
                Button {
                    submit()
                } label: {
                    Group {
                        if busy { ProgressView().tint(Color.paper).accessibilityLabel(AppLanguage.text("移出 %@ 件", String(selection.count))) }
                        else { Text(AppLanguage.text("移出 %@ 件", String(selection.count))) }
                    }
                        .font(Magazine.sans(12)).tracking(1.2)
                        .foregroundStyle(Color.paper)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(selection.count == 0 ? deleteAccent.opacity(0.35) : deleteAccent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("delete-confirm-submit")
                .disabled(selection.count == 0 || busy)
            }
            .padding(.bottom, 6)
        }
    }

    /// 提交：按**实际移出件数**计数（`deleteItems` 忽略缺失 id 并返回实际数），
    /// 移出件数≠勾选数时提示复核（不谎报 N 件）；读失败/冲突等抛出时显示错误、不关闭弹层。
    private func submit() {
        let ids = selection.selectedIds
        guard !ids.isEmpty, !busy else { return }
        busy = true
        failure = ""
        book.afterFeedback { commit(ids) }
    }

    private func commit(_ ids: [String]) {
        do {
            let removed = try book.deleteItems(ids, source: source.rawValue)
            busy = false
            onDeleted(DeleteSubmitOutcome(removed: removed, checked: ids.count))
        } catch {
            busy = false
            // Catalog 已在失败时 reload 同步衣橱/回收站；把 message(error)（如 conflict「该单品已在最近删除里」）显示在底部。
            failure = message(error)
        }
    }

    // MARK: - 文案

    private func multiRowLabel(_ item: WardrobeItem?) -> String {
        guard let item else { return AppLanguage.text("已不在衣橱") }
        return [AppLanguage.garmentTitle(color: item.colorName, style: item.styleType), AppLanguage.text(item.colorName), Self.layersLabel(item.layers)].joined(separator: AppLanguage.text("，"))
    }

    private static func pieceTitle(_ piece: RecognizedPiece) -> String {
        let style = piece.photoDisplayStyle ?? piece.styleType
        return AppLanguage.garmentTitle(color: piece.colorName, style: style.isEmpty ? AppLanguage.text("款式待确认") : style)
    }

    private func photoRowLabel(_ row: DeleteConfirmRow) -> String {
        guard let piece = row.piece else { return AppLanguage.text("识别件") }
        var parts = [Self.pieceTitle(piece), piece.colorName, Self.layersLabel(piece.layers)]
        if row.candidateIds.isEmpty { parts.append(AppLanguage.text(DeleteListNotice.noCandidate)) }
        return parts.joined(separator: AppLanguage.text("，"))
    }

    private static func layersLabel(_ list: [String]) -> String {
        let labels = list.map { AppLanguage.text(labelFor($0)) }
        return labels.isEmpty ? AppLanguage.text("未分层") : labels.joined(separator: "/")
    }
}

/// 验收模式给行原图容器挂上 `originalImagePath`（`value`），供 U4 断言「原图与 originalImagePath 对应」；
/// 非验收构建不增加任何无障碍噪音。
private struct OriginalPathValue: ViewModifier {
    let path: String

    @ViewBuilder
    func body(content: Content) -> some View {
        #if DEBUG && targetEnvironment(simulator)
        content.accessibilityValue(path)
        #else
        content
        #endif
    }
}

private let deleteAccent = Color(hex: "#B83A3A")
