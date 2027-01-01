import SwiftUI
import CoreText
import Photos

@MainActor
struct TripView: View {
    @EnvironmentObject var book: Catalog
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var tripSmallFontSize: CGFloat = 13
    private var nights: Int { book.tripNights }
    @State private var queue = TripQueue()
    @State private var pickerCovers = [String: Look]()

    private var previewIDs: [String]? { queue.preview(from: selection.ids) }
    private var preview: [Look]? {
        guard let ids = previewIDs else { return nil }
        var looks = [String: Look]()
        if let plan = book.tripPlan {
            for look in coversOf(plan) { looks[look.id] = look }
        }
        return ids.compactMap { looks[$0] ?? pickerCovers[$0] }
    }

    private func coversOf(_ plan: PackingPlan) -> [Look] {
        plan.looks.map {
            Look(id: $0.id, thumb_image_path: $0.thumb_image_path,
                 preview_image_path: $0.preview_image_path, counts: $0.counts)
        }
    }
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
        if queue.hasFailure && book.tripPlan != nil { return AppLanguage.text("重试") }
        return book.tripPlan == nil ? AppLanguage.text("打包") : AppLanguage.text("换一批")
    }
    private var hint: String {
        if flash != nil { return AppLanguage.text("最多选 3 色") }
        if queue.hasFailure { return AppLanguage.text("生成失败") }
        if selection.exhausted { return AppLanguage.text("没有更多方案") }
        if needsThemeColor { return AppLanguage.text("选一个色系后重算") }
        if tendency != .theme || book.tripPlan?.themeEmpty == true || selection.ids.count >= maxLooks { return "" }
        return shortage
    }
    /// 是否已经出过结果：切换倾向/色系时据此决定是否自动按新参数重算。
    @State private var resultShown = false
    /// 正展开说明的策略，同一时间只开一条。
    @State private var help: TripTendency?
    /// 「挑选灵感」sheet 的上下文快照。
    @State private var picker: TripPickContext?

    private var helpTexts: [TripTendency: String] { [
        .minimal: AppLanguage.text("让每件衣服多搭几套，用更少的单品凑出够穿的搭配，行李更轻松。"),
        .versatile: AppLanguage.text("优先搭配更多风格、不同单品，尽量少重样，让出游的每一天都有新变化。"),
    ] }

    private var season: String { book.settings.tripSeason }
    private var maxLooks: Int { nights + 1 }
    @State private var themeOptions = [ThemeColorOption]()
    /// 主题色已选中但还没选色系：打包禁用并提示「选一个色系后重算」。
    private var needsThemeColor: Bool { tendency == .theme && themeColors.isEmpty }

    private var controls: some View {
        Group {
            optionRow(AppLanguage.text("季节")) { fittingOptions(seasonBar) }
            optionRow(AppLanguage.text("策略")) { fittingOptions(tendencyBar) }
            if let text = help.flatMap({ helpTexts[$0] }) {
                Text(text).font(Magazine.sans(tripSmallFontSize - 2)).lineSpacing(4.5).foregroundStyle(Color.captionInk)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityIdentifier("trip-help-text")
            }
            if tendency == .theme && !themeOptions.isEmpty { themeColorBar }
            optionRow(AppLanguage.text("几晚")) { nightsBar }
            Text(hint).font(Magazine.sans(tripSmallFontSize - 2)).foregroundStyle(Color.captionInk)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).frame(minHeight: 22, alignment: .topLeading)
                .accessibilityIdentifier("trip-hint")
        }
    }

    private var tripContent: some View {
        VStack(spacing: 0) {
            controls
            if let plan = book.tripPlan {
                ideasBar(plan).disabled(busy)
                if plan.looks.isEmpty && previewIDs == nil {
                    Spacer()
                    if plan.tendency == .theme && plan.themeEmpty {
                        Text(themeEmptyText(plan))
                            .font(Magazine.sans(tripSmallFontSize - 1.5)).tracking(0.6).foregroundStyle(Color.captionInk)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("trip-theme-empty")
                    } else if selection.removed.isEmpty {
                        Text(AppLanguage.text("本季暂无可搭灵感")).note()
                    }
                    Spacer()
                } else if typeSize.isAccessibilitySize {
                    resultRows(plan)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            resultRows(plan).id("trip-top").clearsTabBar()
                        }.onChange(of: scrollVersion) { proxy.scrollTo("trip-top", anchor: .top) }
                    }
                }
            } else {
                Spacer()
                if queue.hasFailure { Retry { pack() } }
                Spacer()
            }
        }
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // 选项和清单共用同一个滚动区，移出搭配或提示变化时保留当前位置。
                ScrollViewReader { proxy in
                    ScrollView {
                        tripContent.id("trip-top").clearsTabBar()
                    }.onChange(of: scrollVersion) { proxy.scrollTo("trip-top", anchor: .top) }
                }
            } else {
                tripContent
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
                pickerCovers = Dictionary(uniqueKeysWithValues: context.looks.map { ($0.id, $0) })
                applyPick(ids)
            }
            .environmentObject(book)
        }
    }

    // MARK: - 倾向与主题色

    private func optionRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            Text(title).font(Magazine.sans(tripSmallFontSize - 2)).foregroundStyle(Color.captionInk)
                .frame(width: 52, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func fittingOptions<Content: View>(_ options: Content) -> some View {
        ViewThatFits(in: .horizontal) {
            options.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) { options }
        }
    }

    private func optionLabel(_ title: String, on: Bool) -> some View {
        Text(title).font(Magazine.sans(tripSmallFontSize, .semibold)).hidden().accessibilityHidden(true)
            .overlay {
                Text(title).font(Magazine.sans(tripSmallFontSize, on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.ink : Color.ink.opacity(0.28))
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(on ? Color.ink : .clear).frame(width: 16, height: 1).offset(y: 7)
            }.fixedSize()
    }

    private var seasonInsets: [(left: CGFloat, right: CGFloat)] { seasons.map { key in
        let margins = [UIFont.Weight.regular, .semibold].map { weight -> (CGFloat, CGFloat) in
            let label = NSAttributedString(string: AppLanguage.text(labelFor(key)), attributes: [.font: UIFont.systemFont(ofSize: 15, weight: weight)])
            let line = CTLineCreateWithAttributedString(label)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return (ink.minX, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - ink.maxX)
        }
        return ((margins[0].0 + margins[1].0) / 2, (margins[0].1 + margins[1].1) / 2)
    } }

    private var seasonBar: some View {
        let insets = seasonInsets
        return HStack(spacing: 0) {
            ForEach(seasons.indices, id: \.self) { index in
                let key = seasons[index]
                let on = season == key
                let gap = index == 0 ? -15 : 10 - insets[index - 1].right
                Button { changeSeason(key) } label: {
                    optionLabel(AppLanguage.text(labelFor(key)), on: on)
                        .padding(.horizontal, 15).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLanguage.text(labelFor(key)))
                .accessibilityAddTraits(on ? .isSelected : [])
                .padding(.leading, gap - insets[index].left)
            }
        }
    }

    private var nightsBar: some View {
        HStack(spacing: typeSize.isAccessibilitySize ? 8 : 14) {
            stepper("minus", off: nights <= 1) { changeNights(-1) }
            Text(AppLanguage.text("%@ 晚", String(nights))).font(Magazine.serif(22)).foregroundStyle(Color.ink).lineLimit(1)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.25 : 1)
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
            .accessibilityLabel(busy ? AppLanguage.text("生成中") : packTitle)
            .disabled(needsThemeColor || busy || (selection.exhausted && !queue.hasFailure))
            .opacity(needsThemeColor || (selection.exhausted && !queue.hasFailure) ? 0.35 : 1)
        }.frame(minHeight: 48)
    }

    /// B6：极简、多面、主题色，前两个带问号说明。
    private var tendencyBar: some View {
        let noThemeColors = themeOptions.isEmpty
        return HStack(spacing: 14) {
            ForEach(TripTendency.allCases, id: \.self) { value in
                let on = tendency == value
                let off = value == .theme && noThemeColors
                HStack(spacing: 0) {
                    Button { chooseTendency(value) } label: {
                        // 问号紧跟文字，点击范围向左借满 44。
                        optionLabel(AppLanguage.text(value.title), on: on)
                            .padding(.leading, 14).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, -14)
                    .disabled(off)
                    .opacity(off ? 0.35 : 1)
                    .accessibilityLabel(AppLanguage.text(value.title))
                    .accessibilityIdentifier("trip-tendency-" + value.rawValue)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    if helpTexts[value] != nil {
                        Button { help = help == value ? nil : value } label: {
                            Image(systemName: "questionmark.circle").font(.system(size: 14, weight: .light))
                                .foregroundStyle(Color.captionInk)
                                .padding(.leading, 4).frame(width: 44, height: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(AppLanguage.text("trip.strategy.help", AppLanguage.text(value.title)))
                        .accessibilityIdentifier("trip-help-" + value.rawValue)
                    }
                }
            }
        }
    }

    /// B6：主题色色系圆点行；只列衣橱里外套与下装的有效色系（`group` 原值，界面去 `custom:` 前缀）。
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
                    .accessibilityLabel(AppLanguage.text(option.displayName))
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
            Text(AppLanguage.text("可搭灵感")).font(Magazine.serif(14)).foregroundStyle(Color.captionInk)
            if previewIDs == nil {
                Text(AppLanguage.text("%@ 件 / %@ 套", String(plan.summary.itemCount), String(plan.summary.lookCount)))
                    .font(Magazine.sans(tripSmallFontSize - 2)).foregroundStyle(Color.captionInk)
                    .accessibilityIdentifier("trip-stats")
            }
        }
    }

    @ViewBuilder private var pickButton: some View {
        if hasLooks {
            Button { openPicker() } label: {
                Text(AppLanguage.text("自选搭配")).font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .overlay(Rectangle().strokeBorder(Color.ink, lineWidth: 1)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("trip-pick-looks")
        }
    }

    /// 所选色系的衣服存在，但本季灵感里没有该色。
    private func themeEmptyText(_ plan: PackingPlan) -> String {
        let name = plan.themeColors.map { AppLanguage.text(ThemeColorOption.displayName(for: $0)) }.joined(separator: AppLanguage.text("、"))
        return AppLanguage.text("本季灵感里没有%@，换个色系或选极简", AppLanguage.text(name))
    }

    private func resultRows(_ plan: PackingPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            covers(preview ?? coversOf(plan)).padding(.top, 12)
            Group {
                TripBoard(items: plan.items.map { entry in
                    book.clothes.first { $0.id == entry.id } ?? entry.item
                })
                ForEach(ClothingGroup.allCases, id: \.self) { group in
                    let rows = plan.items.filter { $0.group == group }
                    if !rows.isEmpty {
                        Text(AppLanguage.text(group.title)).font(Magazine.serif(14)).tracking(2.0).padding(.top, 4)
                        ForEach(rows) { entry in
                            row(entry, plan)
                            Hairline()
                        }
                    }
                }
            }.opacity(previewIDs == nil ? 1 : 0.35).disabled(previewIDs != nil)
        }.padding(.bottom, 4)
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
                PackingEngine.themeHint(covers: covers, slots: slots, items: items, colors: colors, target: target) { key, count in
                    AppLanguage.text(key, String(count))
                }
            }.value
            if !Task.isCancelled { shortage = message }
        } catch { if !Task.isCancelled { shortage = AppLanguage.text("加载失败") } }
    }

    private func cancelWork() {
        queue.cancel()
        generation?.cancel()
        generation = nil
        flash?.cancel()
        flash = nil
    }

    private func refresh() {
        cancelWork()
        book.tripRevision = book.revision
        do {
            let valid = Set(try book.store.aiLooks().filter { $0.season == season }.map(\.id))
            hasLooks = !valid.isEmpty
            let options = TripTendencyScoring.themeColorOptions(items: try book.store.aiItems().map(\.engine))
            themeOptions = options
            themeColors.removeAll { color in !options.contains { $0.group == color } }
            if options.isEmpty { tendency = .minimal }
            book.tripSelection.prune(valid)
            queue = TripQueue()
            if needsThemeColor { book.tripPlan = nil }
            else if book.tripPlan != nil { run(.refresh) }
        } catch { queue.failedAction = book.tripPlan == nil ? .generate : .refresh }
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
            UIAccessibility.post(notification: .announcement, argument: AppLanguage.text("最多选 3 色"))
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
        queue = TripQueue()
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
        run(.pick(selection.ids.filter(ids.contains) + ids.filter { !selection.ids.contains($0) }))
    }

    private func pack() {
        if queue.hasFailure {
            if let retry = queue.retry(from: selection.ids) { run(retry) }
        } else { run(book.tripPlan == nil ? .generate : .replace) }
    }

    private func run(_ action: TripQueue.Action) {
        guard !needsThemeColor else { return }
        withAnimation(feedbackAnimation()) { queue.submit(action, current: selection.ids) }
        if !busy { startNext() }
    }

    private func startNext() {
        guard let action = queue.active else { return }
        flash?.cancel()
        flash = nil
        let prior = selection, revision = book.revision
        let ordered = action.ordered(from: prior.ids)
        generation = Task { @MainActor in
            var success = true
            defer {
                if !Task.isCancelled {
                    generation = nil
                    if revision == book.revision {
                        withAnimation(feedbackAnimation()) {
                            queue.finish(success: success, current: selection.ids)
                        }
                        startNext()
                    } else { queue.cancel() }
                }
            }
            do {
                await presentFeedback()
                try Task.checkCancellation()
                let plan = try await book.planTrip(season: season, nights: nights, tendency: tendency,
                                                   themeColors: themeColors, selection: prior, ordered: ordered)
                guard !Task.isCancelled, revision == book.revision else { return }
                let ids = plan.looks.map(\.id)
                var next = prior
                switch action {
                case .replace:
                    guard ids.count > prior.ids.count || !Set(ids).isSubset(of: prior.shown) else {
                        book.tripSelection.exhausted = true
                        return
                    }
                case .pick, .remove:
                    next.select(ids)
                    if case .pick = action {
                        var text = AppLanguage.text("已按 %@ 套灵感重算", String(ids.count))
                        if !plan.skippedLookIds.isEmpty {
                            text += "\n" + AppLanguage.text("有 %@ 套衣橱里一件都没有，已跳过", String(plan.skippedLookIds.count))
                        }
                        book.notify(text)
                    }
                case .generate, .refresh: break
                }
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
                if !Task.isCancelled, revision == book.revision {
                    success = false
                    UIAccessibility.post(notification: .announcement, argument: AppLanguage.text("生成失败"))
                }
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

    private func covers(_ outfits: [Look]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(outfits) { outfit in
                    ZStack(alignment: .topTrailing) {
                        Button { book.open(outfit.id) } label: {
                            Photo(paths: [outfit.preview_image_path, outfit.thumb_image_path])
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("trip-cover-" + outfit.id)
                        Button {
                            run(.remove([outfit.id]))
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Color.ink)
                                .frame(width: 24, height: 24).background(Circle().fill(Color.paper))
                                .padding(6).frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!queue.canRemove)
                            .accessibilityLabel(AppLanguage.text("移出这套"))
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
                    Text(entry.item.displayTitle)
                        .font(Magazine.serif(12.5)).tracking(0.4).lineLimit(1)
                        .foregroundStyle(Color.ink)
                }
                Spacer(minLength: 8)
                Text(AppLanguage.text("%@ 套", String(entry.lookCount)))
                    .font(Magazine.sans(tripSmallFontSize - 3)).tracking(0.8).foregroundStyle(Color.captionInk)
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
    @ScaledMetric(relativeTo: .caption) private var tripSmallFontSize: CGFloat = 13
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
                Text(AppLanguage.text("挑选灵感")).font(Magazine.serif(24)).tracking(1.2).foregroundStyle(Color.ink)
                Spacer()
                Button { dismiss() } label: {
                    Text(AppLanguage.text("取消")).font(Magazine.sans(12)).tracking(1.2).foregroundStyle(Color.captionInk).target()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trip-pick-close")
            }
            Text(AppLanguage.text("已选 %@ 套 · 最多算 %@ 套", String(draft.count), String(maxCount)))
                .font(Magazine.sans(tripSmallFontSize - 1.5)).tracking(0.8)
                .foregroundStyle(exceeded ? Color.ink.opacity(0.28) : Color.captionInk)
                .accessibilityIdentifier("trip-pick-subtitle")
            if draft.isEmpty || exceeded {
                Text(exceeded ? AppLanguage.text("最多选 %@ 套", String(maxCount)) : AppLanguage.text("至少选一套"))
                    .font(Magazine.sans(tripSmallFontSize - 2)).tracking(0.8).foregroundStyle(Color.captionInk)
                    .accessibilityIdentifier("trip-pick-hint")
            }
            if looks.isEmpty {
                Text(AppLanguage.text("本季暂无灵感")).note().frame(maxWidth: .infinity, minHeight: 120).padding(.top, 12)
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
                                    Text(look.counts.displayCaption)
                                        .font(Magazine.sans(tripSmallFontSize - 2.5)).tracking(1.1)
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
                    Text(AppLanguage.text("全选")).font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink).target()
                }
                .buttonStyle(.plain)
                .disabled(looks.isEmpty)
                Button { draft = [] } label: {
                    Text(AppLanguage.text("清空")).font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink).target()
                }
                .buttonStyle(.plain)
                .disabled(draft.isEmpty)
                Spacer(minLength: 8)
                Button { submit(draft); dismiss() } label: {
                    Text(AppLanguage.text("按选择重算")).font(Magazine.sans(12)).tracking(2.0).foregroundStyle(Color.paper)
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
    @ScaledMetric(relativeTo: .caption) private var tripSmallFontSize: CGFloat = 13
    @EnvironmentObject var book: Catalog
    let items: [Garment]
    @State private var images = [String: UIImage]()
    /// 预览和导出共用这一次排版结果。
    @State private var layout: FlatlayLayout?
    @State private var busy = true
    @State private var outcome: FlatlayExporter.SaveResult?
    @Environment(\.scenePhase) private var phase

    private var saveTitle: String {
        if outcome == .denied { return AppLanguage.text("permission.openSettings") }
        return outcome == nil ? AppLanguage.text("存入相册") : AppLanguage.text("重试")
    }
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
                Text(AppLanguage.text("%@ 件", String(items.count))).font(Magazine.sans(tripSmallFontSize - 3)).tracking(1.0)
                    .foregroundStyle(Color.captionInk)
                Spacer(minLength: 0)
                if outcome == .denied {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.system(size: 9, weight: .light))
                        Text(AppLanguage.text("相册")).font(Magazine.sans(tripSmallFontSize - 3)).tracking(1.0)
                    }.foregroundStyle(Color.captionInk)
                }
                Button {
                    if outcome == .denied { openPermissionSettings() }
                    else { Task { await save() } }
                } label: {
                    Text(saveTitle)
                        .font(Magazine.sans(tripSmallFontSize - 3)).tracking(1.4).foregroundStyle(Color.ink)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .lineBox()
                        // 细线框仍高 26.5，上下多出的只扩大点击范围。
                        .target()
                }.disabled(busy || saving || displayed != items)
            }.padding(.horizontal, 14).frame(minHeight: 40)
        }
        .background(Color.card)
        .overlay { Rectangle().strokeBorder(Color.hairline).allowsHitTesting(false) }
        .onChange(of: phase) {
            guard phase == .active, outcome == .denied else { return }
            let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if status == .authorized || status == .limited { outcome = nil }
        }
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
        if outcome != .denied { outcome = images.count == items.count ? nil : .failed }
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
            book.notify(AppLanguage.text("已存入相册"))
        }
    }
}
