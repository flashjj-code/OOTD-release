import SwiftUI
import CoreText

@MainActor
struct TripView: View {
    @EnvironmentObject var book: Catalog
    private var nights: Int { book.tripNights }
    private enum Action {
        case generate, replace, refresh, edit([String], toast: Bool)
    }
    @State private var failed: Action?
    @State private var generation: Task<Void, Never>?
    @State private var expanded: String?
    @State private var tendency: TripTendency = .minimal
    @State private var themeColors = [String]()
    @State private var flash: Task<Void, Never>?
    @State private var shortage = ""
    @State private var hasLooks = false
    @State private var scrollVersion = 0
    private var busy: Bool { generation != nil }
    private var selection: TripSelection { book.tripSelection }
    private var packTitle: String {
        if failed != nil && book.tripPlan != nil { return "重试" }
        return book.tripPlan == nil ? "打包" : "换一批"
    }
    private var hint: String {
        if flash != nil { return "最多选 3 色" }
        if failed != nil { return "生成失败" }
        if selection.exhausted { return "没有更多方案" }
        if needsThemeColor { return "选一个色系后重算" }
        if tendency != .theme || book.tripPlan?.themeEmpty == true || selection.ids.count >= maxLooks { return "" }
        return shortage
    }
    /// 是否已经出过结果：切换倾向/色系时据此决定是否自动按新参数重算。
    @State private var resultShown = false
    /// 正展开说明的策略，同一时间只开一条。
    @State private var help: TripTendency?
    /// 「挑选灵感」sheet 的上下文快照。
    @State private var picker: TripPickContext?

    private static let helpTexts: [TripTendency: String] = [
        .minimal: "让每件衣服多搭几套，用更少的单品凑出够穿的搭配，行李更轻松。",
        .versatile: "优先搭配更多风格、不同单品，尽量少重样，让出游的每一天都有新变化。",
    ]

    private var season: String { book.settings.tripSeason }
    private var maxLooks: Int { nights + 1 }
    @State private var themeOptions = [ThemeColorOption]()
    /// 主题色已选中但还没选色系：打包禁用并提示「选一个色系后重算」。
    private var needsThemeColor: Bool { tendency == .theme && themeColors.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            optionRow("季节") { seasonBar }
            optionRow("策略") { tendencyBar }
            if let text = help.flatMap({ Self.helpTexts[$0] }) {
                Text(text).font(Magazine.sans(11)).lineSpacing(4.5).foregroundStyle(Color.captionInk)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityIdentifier("trip-help-text")
            }
            if tendency == .theme && !themeOptions.isEmpty { themeColorBar }
            optionRow("几晚") { nightsBar }
            Text(hint).font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 22)
                .accessibilityIdentifier("trip-hint")
            if let plan = book.tripPlan {
                ideasBar(plan).disabled(busy)
                if plan.looks.isEmpty {
                    Spacer()
                    if plan.tendency == .theme && plan.themeEmpty {
                        Text(themeEmptyText(plan))
                            .font(Magazine.sans(11.5)).tracking(0.6).foregroundStyle(Color.captionInk)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("trip-theme-empty")
                    } else if selection.removed.isEmpty {
                        Text("本季暂无可搭灵感").note()
                    }
                    Spacer()
                } else {
                    resultScroll(plan)
                }
            } else {
                Spacer()
                if failed != nil { Retry { pack() } }
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .modifier(HelpDismissTap(active: help != nil) { help = nil })
        .onAppear {
            themeOptions = book.tripThemeOptions
            hasLooks = !book.store.looks(season: season).isEmpty
            if let plan = book.tripPlan, !resultShown {
                resultShown = true
                book.tripNights = plan.nights
                tendency = plan.tendency
                themeColors = plan.themeColors
                book.tripSelection.ids = plan.looks.map(\.id)
                book.tripSelection.shown.formUnion(plan.looks.map(\.id))
            }
            if book.tripRevision != book.revision { refresh() }
        }
        .onDisappear {
            if busy { book.tripRevision = -1 }
            cancelWork()
        }
        .task(id: [season, String(nights), tendency.rawValue, String(book.revision)] + themeColors) {
            await updateHint()
        }
        .onChange(of: book.revision) { if book.tripRevision != book.revision { refresh() } }
        .sheet(item: $picker) { context in
            TripPickSheet(looks: context.looks, maxCount: context.maxCount, initial: context.initial) { ids in
                applyPick(ids)
            }
            .environmentObject(book)
        }
    }

    // MARK: - 倾向与主题色

    private func optionRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            Text(title).font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                .frame(width: 52, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func optionLabel(_ title: String, on: Bool) -> some View {
        Text(title).font(Magazine.sans(13, .semibold)).hidden().accessibilityHidden(true)
            .overlay {
                Text(title).font(Magazine.sans(13, on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.ink : Color.captionInk)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(on ? Color.ink : .clear).frame(width: 16, height: 1).offset(y: 7)
            }.fixedSize()
    }

    private static let seasonInsets: [(left: CGFloat, right: CGFloat)] = seasons.map { key in
        let margins = [UIFont.Weight.regular, .semibold].map { weight -> (CGFloat, CGFloat) in
            let label = NSAttributedString(string: labelFor(key), attributes: [.font: UIFont.systemFont(ofSize: 15, weight: weight)])
            let line = CTLineCreateWithAttributedString(label)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return (ink.minX, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - ink.maxX)
        }
        return ((margins[0].0 + margins[1].0) / 2, (margins[0].1 + margins[1].1) / 2)
    }

    private var seasonBar: some View {
        HStack(spacing: 0) {
            ForEach(seasons.indices, id: \.self) { index in
                let key = seasons[index]
                let on = season == key
                let gap = index == 0 ? -15 : 10 - Self.seasonInsets[index - 1].right
                Button { changeSeason(key) } label: {
                    optionLabel(labelFor(key), on: on)
                        .padding(.horizontal, 15).frame(height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(labelFor(key))
                .accessibilityAddTraits(on ? .isSelected : [])
                .padding(.leading, gap - Self.seasonInsets[index].left)
            }
        }
    }

    private var nightsBar: some View {
        HStack(spacing: 14) {
            stepper("minus", off: nights <= 1) { changeNights(-1) }
            Text("\(nights) 晚").font(Magazine.serif(22)).foregroundStyle(Color.ink).lineLimit(1)
            stepper("plus", off: nights >= 14) { changeNights(1) }
            Spacer(minLength: 0)
            Button { pack() } label: {
                Group {
                    if busy { ProgressView().tint(Color.paper) }
                    else { Text(packTitle).font(Magazine.sans(12)).tracking(2).foregroundStyle(Color.paper) }
                }.frame(width: 82, height: 44).background(Color.ink).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("trip-pack")
            .accessibilityLabel(busy ? "生成中" : packTitle)
            .disabled(needsThemeColor || busy || selection.exhausted)
            .opacity(needsThemeColor || selection.exhausted ? 0.35 : 1)
        }.frame(minHeight: 48)
    }

    /// B6：极简、多面、主题色，前两个带问号说明。
    private var tendencyBar: some View {
        let wardrobeEmpty = themeOptions.isEmpty
        return HStack(spacing: 14) {
            ForEach(TripTendency.allCases, id: \.self) { value in
                let on = tendency == value
                let off = value == .theme && wardrobeEmpty
                HStack(spacing: 0) {
                    Button { chooseTendency(value) } label: {
                        // 问号紧跟文字，点击范围向左借满 44。
                        optionLabel(value.title, on: on)
                            .padding(.leading, 14).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, -14)
                    .disabled(off)
                    .opacity(off ? 0.35 : 1)
                    .accessibilityLabel(value.title)
                    .accessibilityIdentifier("trip-tendency-" + value.rawValue)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    if Self.helpTexts[value] != nil {
                        Button { help = help == value ? nil : value } label: {
                            Image(systemName: "questionmark.circle").font(.system(size: 14, weight: .light))
                                .foregroundStyle(Color.captionInk)
                                .padding(.leading, 4).frame(width: 44, height: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(value.title + "说明")
                        .accessibilityIdentifier("trip-help-" + value.rawValue)
                    }
                }
            }
        }
    }

    /// B6：主题色色系圆点行；只列衣橱里实际有衣服的色系（`group` 原值，界面去 `custom:` 前缀）。
    private var themeColorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(themeOptions) { option in
                    let on = themeColors.contains(option.group)
                    Button { chooseThemeColor(option.group) } label: {
                        Circle().fill(Color(hex: option.colorHex))
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(Color.hairlineStrong, lineWidth: 0.5))
                            .target()
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(on ? Color.ink : .clear).frame(width: 16, height: 1).padding(.bottom, 2)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.displayName)
                    .accessibilityIdentifier("trip-theme-color-" + option.group)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }.padding(.leading, -6)
    }

    // MARK: - 结果区

    private func ideasBar(_ plan: PackingPlan) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { stats(plan).fixedSize(); Spacer(minLength: 0); pickButton.fixedSize() }
            VStack(alignment: .trailing, spacing: 0) {
                stats(plan).frame(maxWidth: .infinity, alignment: .leading)
                pickButton
            }
        }.frame(minHeight: 44)
    }

    private func stats(_ plan: PackingPlan) -> some View {
        HStack(spacing: 8) {
            Text("可搭灵感").font(Magazine.serif(14)).foregroundStyle(Color.captionInk)
            Text("\(plan.summary.itemCount) 件 / \(plan.summary.lookCount) 套")
                .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                .accessibilityIdentifier("trip-stats")
            if !book.tripHistory.isEmpty {
                Button { undo() } label: { Text("撤回").font(Magazine.sans(12)).foregroundStyle(Color.ink).target() }
                    .accessibilityIdentifier("trip-undo")
            }
        }
    }

    @ViewBuilder private var pickButton: some View {
        if hasLooks {
            Button { openPicker() } label: {
                Text("自选搭配").font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .overlay(Rectangle().strokeBorder(Color.ink, lineWidth: 1)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("trip-pick-looks")
        }
    }

    /// 所选色系的衣服存在，但本季灵感里没有该色。
    private func themeEmptyText(_ plan: PackingPlan) -> String {
        let name = plan.themeColors.map { ThemeColorOption.displayName(for: $0) }.joined(separator: "、")
        return "本季灵感里没有\(name)，换个色系或选极简"
    }

    private func resultScroll(_ plan: PackingPlan) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    covers(plan.looks).padding(.top, 12).id("trip-top")
                    TripBoard(items: plan.items.map(\.item))
                    ForEach(ClothingGroup.allCases, id: \.self) { group in
                        let rows = plan.items.filter { $0.group == group }
                        if !rows.isEmpty {
                            Text(group.title).font(Magazine.serif(14)).tracking(2.0).padding(.top, 4)
                            ForEach(rows) { entry in
                                row(entry, plan)
                                Hairline()
                            }
                        }
                    }
                }.padding(.bottom, 4).clearsTabBar()
            }.onChange(of: scrollVersion) { proxy.scrollTo("trip-top", anchor: .top) }
        }
    }

    // MARK: - 数据流

    private func updateHint() async {
        shortage = ""
        guard tendency == .theme, !themeColors.isEmpty else { return }
        do {
            let looks = try book.store.aiLooks().filter { $0.season == season }
            let covers = looks.map(\.cover), slots = looks.flatMap { $0.slots.map(\.engine) }
            let items = try book.store.aiItems().map(\.engine)
            let colors = themeColors, target = maxLooks
            let message = await Task.detached {
                PackingEngine.themeHint(covers: covers, slots: slots, items: items, colors: colors, target: target)
            }.value
            if !Task.isCancelled { shortage = message }
        } catch { if !Task.isCancelled { shortage = "加载失败" } }
    }

    private func cancelWork() {
        generation?.cancel()
        generation = nil
        flash?.cancel()
        flash = nil
    }

    private func refresh() {
        cancelWork()
        book.tripHistory.removeAll()
        book.tripRevision = book.revision
        do {
            let valid = Set(try book.store.aiLooks().filter { $0.season == season }.map(\.id))
            hasLooks = !valid.isEmpty
            let options = TripTendencyScoring.themeColorOptions(items: try book.store.aiItems().map(\.engine))
            themeOptions = options
            themeColors.removeAll { color in !options.contains { $0.group == color } }
            if options.isEmpty { tendency = .minimal }
            book.tripSelection.prune(valid)
            failed = nil
            if needsThemeColor { book.tripPlan = nil }
            else if book.tripPlan != nil { run(.refresh) }
        } catch { failed = book.tripPlan == nil ? .generate : .refresh }
    }

    private func changeSeason(_ value: String) {
        guard value != season else { return }
        var settings = book.settings
        settings.tripSeason = value
        book.updateSettings(settings)
        book.tripRevision = book.revision
        book.tripSelection = TripSelection()
        book.tripPlan = nil
        hasLooks = false
        applyParams()
    }

    private func changeNights(_ delta: Int) {
        book.tripNights = min(14, max(1, nights + delta))
        book.tripPlan = nil
        resultShown = false
        if selection.pinned.count > maxLooks { book.tripSelection.pinned = [] }
        applyParams()
    }

    private func chooseTendency(_ value: TripTendency) {
        guard tendency != value else { return }
        tendency = value
        applyParams()
    }

    private func chooseThemeColor(_ group: String) {
        if themeColors.contains(group) { themeColors.removeAll { $0 == group } }
        else if themeColors.count < 3 { themeColors.append(group) }
        else {
            flash?.cancel()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIAccessibility.post(notification: .announcement, argument: "最多选 3 色")
            flash = Task {
                try? await Task.sleep(for: .milliseconds(2500))
                if !Task.isCancelled { flash = nil }
            }
            return
        }
        applyParams()
    }

    private func applyParams() {
        cancelWork()
        help = nil
        failed = nil
        book.tripHistory.removeAll()
        book.tripSelection = TripSelection(ids: book.tripPlan?.looks.map(\.id) ?? [], pinned: selection.pinned)
        if needsThemeColor {
            book.tripPlan = nil
            book.tripSelection.ids = []
        } else if resultShown { run(.generate) }
    }

    private func openPicker() {
        picker = TripPickContext(looks: book.tripLooks(), initial: Set(selection.ids), maxCount: maxLooks)
    }

    private func applyPick(_ ids: [String]) {
        guard !ids.isEmpty, ids.count <= maxLooks else { return }
        run(.edit(selection.ids.filter(ids.contains) + ids.filter { !selection.ids.contains($0) }, toast: true))
    }

    private func undo() {
        guard !busy, let (prior, plan) = book.tripHistory.popLast() else { return }
        failed = nil
        book.tripSelection = prior
        book.tripPlan = plan
        expanded = nil
    }

    private func pack() {
        run(failed ?? (book.tripPlan == nil ? .generate : .replace))
    }

    private func run(_ action: Action) {
        guard !busy, !needsThemeColor else { return }
        flash?.cancel()
        flash = nil
        failed = nil
        let prior = selection, revision = book.revision
        let ordered: [String]?
        switch action {
        case .edit(let ids, _): ordered = ids
        case .refresh: ordered = prior.ids
        default: ordered = nil
        }
        generation = Task { @MainActor in
            defer { if !Task.isCancelled { generation = nil } }
            do {
                let plan = try await book.planTrip(season: season, nights: nights, tendency: tendency,
                                                   themeColors: themeColors, selection: prior, ordered: ordered)
                guard !Task.isCancelled, revision == book.revision else { return }
                let ids = plan.looks.map(\.id)
                var next = prior
                var remember = false
                switch action {
                case .replace:
                    guard ids.count > prior.ids.count || !Set(ids).isSubset(of: prior.shown) else {
                        book.tripSelection.exhausted = true
                        return
                    }
                    remember = true
                case .edit(_, let toast):
                    next.select(ids)
                    remember = ids != prior.ids
                    if toast {
                        var text = "已按 \(ids.count) 套灵感重算"
                        if !plan.skippedLookIds.isEmpty {
                            text += "\n有 \(plan.skippedLookIds.count) 套衣橱里一件都没有，已跳过"
                        }
                        book.notify(text)
                    }
                case .generate, .refresh: break
                }
                if remember, let old = book.tripPlan { book.tripHistory.append((prior, old)) }
                next.ids = ids
                next.pinned.removeAll { !ids.contains($0) }
                next.shown.formUnion(ids)
                next.exhausted = false
                book.tripSelection = next
                book.tripPlan = plan
                hasLooks = !book.store.looks(season: season).isEmpty
                expanded = nil
                resultShown = true
                if ordered == nil { scrollVersion += 1 }
            } catch {
                if !Task.isCancelled { failed = action }
            }
        }
    }

    // MARK: - 子视图

    /// 透明底 1pt 细线圆形步进按钮；nights 到 1 / 14 边界时对应按钮禁用并降透明度。
    func stepper(_ icon: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .light))
                .foregroundStyle(Color.ink)
                .frame(width: 31, height: 31)
                .overlay(Circle().strokeBorder(Color.hairlineStrong, lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6.5)
        .disabled(off)
        .accessibilityIdentifier("trip-nights-\(icon)")
        .opacity(off ? 0.35 : 1)
    }

    private func covers(_ outfits: [PackingPlan.Outfit]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(outfits) { outfit in
                    ZStack(alignment: .topTrailing) {
                        Button { book.open(outfit.id) } label: {
                            Photo(paths: [outfit.preview_image_path, outfit.thumb_image_path])
                        }.buttonStyle(.plain)
                        Button {
                            run(.edit(selection.ids.filter { $0 != outfit.id }, toast: false))
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Color.ink)
                                .frame(width: 24, height: 24).background(Circle().fill(Color.paper))
                                .padding(6).frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(busy)
                            .accessibilityLabel("移出这套")
                            .accessibilityIdentifier("trip-remove-" + outfit.id)
                    }.containerRelativeFrame(.horizontal, count: 5, span: 2, spacing: 8)
                }
            }
        }
    }

    /// 精简单品行：无勾选圆点、无 chevron，整行点击展开。
    @ViewBuilder func row(_ entry: PackingPlan.Entry, _ plan: PackingPlan) -> some View {
        Button { expanded = expanded == entry.id ? nil : entry.id } label: {
            HStack(spacing: 12) {
                Photo(paths: entry.item.paths, ratio: 1).frame(width: 56)
                VStack(alignment: .leading) {
                    Text(entry.item.title)
                        .font(Magazine.serif(12.5)).tracking(0.4).lineLimit(1)
                        .foregroundStyle(Color.ink)
                }
                Spacer(minLength: 8)
                Text("\(entry.lookCount) 套")
                    .font(Magazine.sans(10)).tracking(0.8).foregroundStyle(Color.captionInk)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        if expanded == entry.id {
            ForEach(plan.looks.filter { entry.lookIds.contains($0.id) }) { look in
                HStack(spacing: 10) {
                    Button { book.open(look.id) } label: {
                        Photo(paths: [look.preview_image_path, look.thumb_image_path]).frame(width: 96)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(plan.items.filter { look.itemIds.contains($0.id) && $0.id != entry.id }) { piece in
                                Photo(paths: piece.item.paths, ratio: 1).frame(width: 72)
                            }
                        }
                    }
                }.padding(.vertical, 6)
            }
        }
    }
}

/// 「挑选灵感」sheet 的上下文：打开时快照本季灵感与初始勾选。
private struct TripPickContext: Identifiable {
    let id = UUID()
    let looks: [Look]
    let initial: Set<String>
    let maxCount: Int
}

/// B5：「挑选灵感」sheet。已选 N 套 · 最多算 M 套；双列网格 + 封面右下勾选圈；
/// 全选 / 清空 / 按选择重算（0 套或超出 M 时禁用并提示）。
@MainActor
private struct TripPickSheet: View {
    @Environment(\.dismiss) private var dismiss
    let looks: [Look]
    let maxCount: Int
    let submit: ([String]) -> Void
    @State private var draft: [String]

    init(looks: [Look], maxCount: Int, initial: Set<String>, submit: @escaping ([String]) -> Void) {
        self.looks = looks
        self.maxCount = maxCount
        self.submit = submit
        _draft = State(initialValue: looks.map(\.id).filter(initial.contains))
    }

    private var exceeded: Bool { draft.count > maxCount }
    private var canSubmit: Bool { !draft.isEmpty && !exceeded }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("挑选灵感").font(Magazine.serif(24)).tracking(1.2).foregroundStyle(Color.ink)
                Spacer()
                Button { dismiss() } label: {
                    Text("取消").font(Magazine.sans(12)).tracking(1.2).foregroundStyle(Color.captionInk).target()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trip-pick-close")
            }
            Text("已选 \(draft.count) 套 · 最多算 \(maxCount) 套")
                .font(Magazine.sans(11.5)).tracking(0.8)
                .foregroundStyle(exceeded ? Color.ink.opacity(0.28) : Color.captionInk)
                .accessibilityIdentifier("trip-pick-subtitle")
            if draft.isEmpty || exceeded {
                Text(exceeded ? "最多选 \(maxCount) 套" : "至少选一套")
                    .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                    .accessibilityIdentifier("trip-pick-hint")
            }
            if looks.isEmpty {
                Text("本季暂无灵感").note().frame(maxWidth: .infinity, minHeight: 120).padding(.top, 12)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                              spacing: 14) {
                        ForEach(looks) { look in
                            let on = draft.contains(look.id)
                            Button { toggle(look.id) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Photo(paths: [look.preview_image_path, look.thumb_image_path])
                                        .overlay(alignment: .bottomTrailing) {
                                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 17, weight: .light))
                                                .foregroundStyle(Color.ink)
                                                .padding(6)
                                                .background(Circle().fill(Color.paper))
                                                .padding(6)
                                        }
                                    Text(look.counts.caption)
                                        .font(Magazine.sans(10.5)).tracking(1.1)
                                        .foregroundStyle(Color.captionInk)
                                        .lineLimit(1).minimumScaleFactor(0.7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("trip-pick-look-" + look.id)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
            Hairline()
            HStack(spacing: 14) {
                Button { draft = looks.map(\.id) } label: {
                    Text("全选").font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink).target()
                }
                .buttonStyle(.plain)
                .disabled(looks.isEmpty)
                Button { draft = [] } label: {
                    Text("清空").font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink).target()
                }
                .buttonStyle(.plain)
                .disabled(draft.isEmpty)
                Spacer(minLength: 8)
                Button { submit(draft); dismiss() } label: {
                    Text("按选择重算").font(Magazine.sans(12)).tracking(2.0).foregroundStyle(Color.paper)
                        .padding(.horizontal, 22).padding(.vertical, 12)
                        .background(Color.ink)
                        .target()
                }
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.35)
                .accessibilityIdentifier("trip-pick-submit")
            }
        }
        .padding(.vertical, 14)
        .paperPage()
    }

    private func toggle(_ id: String) {
        if draft.contains(id) { draft.removeAll { $0 == id } } else { draft.append(id) }
    }
}

@MainActor
private struct TripBoard: View {
    @EnvironmentObject var book: Catalog
    let items: [Garment]
    @State private var images = [String: UIImage]()
    /// 预览和导出共用这一次排版结果。
    @State private var layout: FlatlayLayout?
    @State private var busy = true
    @State private var outcome: FlatlayExporter.SaveResult?
    @State private var displayed = [Garment]()
    @State private var saving = false
    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let layout {
                    FlatlayCanvas(layout: layout, images: images)
                } else {
                    VStack(spacing: 8) {
                        if busy { ProgressView() }
                    }.frame(maxWidth: .infinity, minHeight: 286)
                }
            }
            HStack(spacing: 10) {
                Text("\(items.count) 件").font(Magazine.sans(10)).tracking(1.0)
                    .foregroundStyle(Color.captionInk)
                Spacer(minLength: 0)
                if outcome == .denied {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.system(size: 9, weight: .light))
                        Text("相册").font(Magazine.sans(10)).tracking(1.0)
                    }.foregroundStyle(Color.captionInk)
                }
                Button { Task { await save() } } label: {
                    Text(outcome == nil ? "存入相册" : "重试")
                        .font(Magazine.sans(10)).tracking(1.4).foregroundStyle(Color.ink)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .lineBox()
                        // 细线框仍高 26.5，上下多出的只扩大点击范围。
                        .target()
                }.disabled(busy || saving || displayed != items)
            }.padding(.horizontal, 14).frame(height: 40)
        }
        .background(Color.card)
        .overlay { Rectangle().strokeBorder(Color.hairline).allowsHitTesting(false) }
        .task(id: items) {
            busy = true
            await load()
            if !Task.isCancelled { busy = false }
        }
    }

    func load() async {
        let loaded = await FlatlayExporter.preload(items, catalog: book)
        guard !Task.isCancelled else { return }
        displayed = items
        images = loaded
        layout = FlatlayExporter.layout(items, images)
        outcome = images.count == items.count ? nil : .failed
    }

    @MainActor func save() async {
        guard !saving, displayed == items else { return }
        saving = true
        defer { saving = false }
        if images.count != items.count {
            let loaded = await FlatlayExporter.preload(items, catalog: book)
            guard displayed == items else { return }
            guard loaded.count == items.count else { outcome = .failed; return }
            images = loaded
            layout = FlatlayExporter.layout(items, loaded)
        }
        guard let layout, let png = FlatlayExporter.render(layout, images) else { outcome = .failed; return }
        let result = await FlatlayExporter.save(png)
        guard displayed == items else { return }
        outcome = result
        if outcome == .saved {
            outcome = nil
            book.notify("已存入相册")
        }
    }
}
