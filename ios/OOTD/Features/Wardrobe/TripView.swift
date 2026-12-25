import SwiftUI

@MainActor
struct TripView: View {
    @EnvironmentObject var book: Catalog
    @State private var nights = 3
    @State private var failed = false
    @State private var version = 0
    @State private var expanded: String?
    /// B6：倾向（页面态，不落库）。
    @State private var tendency: TripTendency = .minimal
    /// B6：主题色 `ColorEngine.group` 原值（含 `custom:名称`）；未选为 nil。
    @State private var themeColor: String?
    /// B5：自选灵感（nil = 程序推荐）；不落库，切季度清空。
    @State private var selectedLookIds: Set<String>?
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
    private var themeOptions: [ThemeColorOption] { book.tripThemeOptions }
    /// 主题色已选中但还没选色系：打包禁用并提示「选一个色系后重算」。
    private var needsThemeColor: Bool { tendency == .theme && (themeColor ?? "").isEmpty }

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
            if needsThemeColor {
                Text("选一个色系后重算")
                    .font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                    .accessibilityIdentifier("trip-theme-hint")
            }
            optionRow("几晚") { nightsBar }
            if let plan = book.tripPlan {
                ideasBar(plan).padding(.top, 14)
                if plan.looks.isEmpty {
                    Spacer()
                    if plan.tendency == .theme && plan.themeEmpty {
                        Text(themeEmptyText(plan))
                            .font(Magazine.sans(11.5)).tracking(0.6).foregroundStyle(Color.captionInk)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("trip-theme-empty")
                    } else {
                        Text("本季暂无可搭灵感").note()
                    }
                    Spacer()
                } else {
                    resultScroll(plan)
                }
            } else {
                Spacer()
                if failed { Retry { pack() } }
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .modifier(HelpDismissTap(active: help != nil) { help = nil })
        .onChange(of: nights) { nightsChanged() }
        .onChange(of: book.revision) { refresh() }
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
        HStack(spacing: 4) {
            if on { Image(systemName: "checkmark").font(.system(size: 13, weight: .medium)) }
            Text(title).font(Magazine.sans(13, on ? .semibold : .regular)).lineLimit(1).fixedSize()
        }.foregroundStyle(on ? Color.ink : Color.captionInk)
    }

    private var seasonBar: some View {
        HStack(spacing: 14) {
            ForEach(seasons, id: \.self) { key in
                let on = season == key
                Button { changeSeason(key) } label: {
                    optionLabel(labelFor(key), on: on)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(labelFor(key))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private var nightsBar: some View {
        HStack(spacing: 14) {
            stepper("minus", off: nights <= 1) { nights = max(1, nights - 1) }
            Text("\(nights) 晚").font(Magazine.serif(22)).foregroundStyle(Color.ink).lineLimit(1)
            stepper("plus", off: nights >= 14) { nights = min(14, nights + 1) }
            Spacer(minLength: 0)
            Button { pack() } label: {
                Text("打包").font(Magazine.sans(12)).tracking(2).foregroundStyle(Color.paper)
                    .frame(width: 82, height: 44).background(Color.ink).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(needsThemeColor)
            .opacity(needsThemeColor ? 0.35 : 1)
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
                    let on = themeColor == option.group
                    Button { chooseThemeColor(option.group) } label: {
                        Circle().fill(Color(hex: option.colorHex))
                            .frame(width: 26, height: 26)
                            .padding(3)
                            .overlay(Circle().strokeBorder(on ? Color.ink : Color.hairline, lineWidth: on ? 1 : 0.5))
                            .target()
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
        HStack(spacing: 10) {
            Text("可搭灵感").font(Magazine.serif(14)).foregroundStyle(Color.captionInk)
            Text("\(plan.summary.itemCount) 件 / \(plan.summary.lookCount) 套")
                .font(Magazine.sans(11)).foregroundStyle(Color.captionInk)
                .accessibilityIdentifier("trip-stats")
            Spacer(minLength: 0)
            if !plan.looks.isEmpty {
                Button { openPicker() } label: {
                    Text("自选搭配").font(Magazine.sans(12)).tracking(1.4).foregroundStyle(Color.ink)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .overlay(Rectangle().strokeBorder(Color.ink, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trip-pick-looks")
            }
        }.lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 44)
    }

    /// 所选色系的衣服存在，但本季灵感里没有该色。
    private func themeEmptyText(_ plan: PackingPlan) -> String {
        let name = plan.themeColor.map { ThemeColorOption.displayName(for: $0) } ?? ""
        return "本季灵感里没有\(name)，换个色系或选极简"
    }

    private func resultScroll(_ plan: PackingPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                covers(plan.looks).padding(.top, 12)
                TripBoard(items: plan.items.map(\.item)).id(version)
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
        }
    }

    // MARK: - 数据流

    /// 衣橱/灵感数据变更（revision 变化）时：剔除失效的自选/色系，已出的出游结果按当前数据重算一次，
    /// 而不是清空成「本季暂无可搭灵感」——否则顶部的「可搭灵感」横条会莫名消失、平铺图画布也跟着不见。
    func refresh() {
        expanded = nil
        version += 1
        pruneSelection()
        pruneTheme()
        guard book.tripPlan != nil else { return }
        if needsThemeColor {
            book.tripPlan = nil
            failed = false
            return
        }
        book.planTrip(season: season, nights: nights,
                      tendency: tendency,
                      themeColor: tendency == .theme ? themeColor : nil,
                      selectedLookIds: selectedLookIds)
        failed = book.tripPlan == nil
    }

    /// 切季度：清空自选（B5）、清空结果；之前出过结果则按新季度（保留当前倾向）重算。
    func changeSeason(_ value: String) {
        guard value != season else { return }
        help = nil
        var settings = book.settings
        settings.tripSeason = value
        book.updateSettings(settings)
        let had = resultShown
        selectedLookIds = nil
        reset()
        resultShown = had
        if had { applyParams() }
    }

    /// 晚数变化：现有行为清空结果；若自选套数超过新的上限（`nights+1`）则一并清空自选。
    func nightsChanged() {
        help = nil
        if let selected = selectedLookIds, selected.count > maxLooks { selectedLookIds = nil }
        reset()
    }

    func chooseTendency(_ value: TripTendency) {
        help = nil
        guard tendency != value else { return }
        tendency = value
        applyParams()
    }

    func chooseThemeColor(_ group: String) {
        guard themeColor != group else { return }
        themeColor = group
        applyParams()
    }

    /// 倾向/色系变化：此前出过结果就按新参数自动重算；主题色未选色时先清空结果并保留「出过结果」标记
    /// （这样接着选色系会立刻重算）。
    func applyParams() {
        if needsThemeColor {
            version += 1
            expanded = nil
            book.tripPlan = nil
            failed = false
            return
        }
        guard resultShown else { return }
        pack()
    }

    /// 自选灵感被删/改到不在本季：失效 id 自动剔除；全失效则回到推荐态（nil）。
    func pruneSelection() {
        guard let selected = selectedLookIds else { return }
        let valid = Set(book.tripLooks().map(\.id))
        let kept = selected.intersection(valid)
        if kept.isEmpty {
            selectedLookIds = nil
        } else if kept != selected {
            selectedLookIds = kept
        }
    }

    /// 色系圆点行只列衣橱实际有的色系：色系不在衣橱里时清掉已选色；衣橱为空时主题色不可用、回极简。
    func pruneTheme() {
        let options = book.tripThemeOptions
        if options.isEmpty {
            themeColor = nil
            if tendency == .theme { tendency = .minimal }
            return
        }
        if let color = themeColor, !options.contains(where: { $0.group == color }) {
            themeColor = nil
        }
    }

    // MARK: - 自选搭配 sheet

    func openPicker() {
        let looks = book.tripLooks()
        let valid = Set(looks.map(\.id))
        var initial = Set<String>()
        if let selected = selectedLookIds {
            initial = selected.intersection(valid)
        }
        if initial.isEmpty {
            initial = Set((book.tripPlan?.looks ?? []).map(\.id)).intersection(valid)
        }
        picker = TripPickContext(looks: looks, initial: initial, maxCount: maxLooks)
    }

    /// 「按选择重算」：自选灵感成为候选池（B5），倾向只在池内生效（B6）；toast 用实际套数 + 跳过说明。
    func applyPick(_ ids: Set<String>) {
        guard !ids.isEmpty, ids.count <= maxLooks else { return }
        selectedLookIds = ids
        resultShown = true
        pack(toast: true)
    }

    // MARK: - 打包

    func reset() {
        version += 1
        expanded = nil
        book.tripPlan = nil
        failed = false
        resultShown = false
    }

    func pack(toast: Bool = false) {
        help = nil
        version += 1
        expanded = nil
        failed = false
        guard !needsThemeColor else {
            book.tripPlan = nil
            resultShown = false
            return
        }
        book.planTrip(season: season, nights: nights,
                      tendency: tendency,
                      themeColor: tendency == .theme ? themeColor : nil,
                      selectedLookIds: selectedLookIds)
        failed = book.tripPlan == nil
        resultShown = book.tripPlan != nil
        guard toast, let plan = book.tripPlan else { return }
        var text = "已按 \(plan.summary.lookCount) 套灵感重算"
        if !plan.skippedLookIds.isEmpty {
            text += "\n有 \(plan.skippedLookIds.count) 套衣橱里一件都没有，已跳过"
        }
        book.notify(text)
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
        .opacity(off ? 0.35 : 1)
    }

    /// 横向全身实穿缩略图条：66pt 宽 × 0.75 比例 = 88pt 高。
    func covers(_ outfits: [PackingPlan.Outfit]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(outfits) { outfit in
                    Button { book.open(outfit.id) } label: {
                        Photo(paths: [outfit.thumb_image_path, outfit.preview_image_path]).frame(width: 66)
                    }
                }
            }
        }.frame(height: 88)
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
    let submit: (Set<String>) -> Void
    @State private var draft: Set<String>

    init(looks: [Look], maxCount: Int, initial: Set<String>, submit: @escaping (Set<String>) -> Void) {
        self.looks = looks
        self.maxCount = maxCount
        self.submit = submit
        _draft = State(initialValue: initial)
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
                Button { draft = Set(looks.map(\.id)) } label: {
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
        if draft.contains(id) { draft.remove(id) } else { draft.insert(id) }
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
                }.disabled(busy)
            }.padding(.horizontal, 14).frame(height: 40)
        }
        .background(Color.card)
        .overlay { Rectangle().strokeBorder(Color.hairline).allowsHitTesting(false) }
        .task {
            await load()
            busy = false
        }
    }

    func load() async {
        images = await FlatlayExporter.preload(items, catalog: book)
        layout = FlatlayExporter.layout(items, images)
        outcome = images.count == items.count ? nil : .failed
    }

    @MainActor func save() async {
        busy = true
        defer { busy = false }
        if images.count != items.count { await load() }
        guard images.count == items.count, let layout, let png = FlatlayExporter.render(layout, images) else { outcome = .failed; return }
        outcome = await FlatlayExporter.save(png)
        if outcome == .saved {
            outcome = nil
            book.notify("已存入相册")
        }
    }
}
