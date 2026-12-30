import SwiftUI

extension Color {
    init(hex: String) {
        let n = Int(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double(n >> 16) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
    }
    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        let rgb = [r, g, b].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2])
    }
}

extension Binding where Value == String? {
    var text: Binding<String> {
        Binding<String>(get: { wrappedValue ?? "" }, set: { wrappedValue = $0 })
    }
}

@MainActor
struct DeleteButton: View {
    let title: String
    var confirmation = AppLanguage.text("确认删除")
    var font: Font = .body
    var color = Color(hex: "#B83A3A")
    var tracking: CGFloat = 0
    var deletingLook = false
    let action: @MainActor () async throws -> Void
    @State private var armed = false
    @State private var busy = false
    @State private var problem = ""
    @State private var confirmingLookDelete = false
    var body: some View {
        VStack {
            Button {
                if deletingLook { confirmingLookDelete = true; return }
                guard armed else { armed = true; return }
                perform()
            } label: {
                if busy && deletingLook { ProgressView().accessibilityLabel(AppLanguage.text("vo.deleting")).target() }
                else { Text(armed ? confirmation : title).font(font).tracking(tracking).foregroundStyle(color).target() }
            }.disabled(busy)
            if !problem.isEmpty { Text(problem).note() }
        }
        .confirmationDialog(AppLanguage.text("确认删除灵感？"), isPresented: $confirmingLookDelete, titleVisibility: .visible) {
            Button(AppLanguage.text("删除灵感"), role: .destructive) { perform() }
            Button(AppLanguage.text("取消"), role: .cancel) {}
        } message: { Text(AppLanguage.text("删除后不能恢复")) }
    }

    private func perform() {
        busy = true
        Task {
            defer { armed = false; busy = false }
            if deletingLook { await presentFeedback() }
            do { try await action() } catch { problem = deletingLook ? AppLanguage.text("删除失败，请重试") : message(error) }
        }
    }
}

@MainActor
struct Editor<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    let title: String
    let valid: Bool
    var isDirty = false
    let save: @MainActor () async throws -> Void
    @ViewBuilder let content: () -> Content
    @State private var busy = false
    @State private var problem = ""
    @State private var confirmingDiscard = false
    var body: some View {
        NavigationStack {
            VStack {
                if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
                ScrollView { VStack(spacing: 16) { content() }.padding(.bottom, 20) }
            }
            .paperPage().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("取消")) { if isDirty { confirmingDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                await presentFeedback()
                                try await save()
                                dismiss()
                            } catch {
                                problem = AppLanguage.text("保存失败，请重试")
                            }
                        }
                    } label: {
                        if busy { ProgressView().accessibilityLabel(AppLanguage.text("vo.saving")) }
                        else { Text(AppLanguage.text("保存")) }
                    }.disabled(!valid || busy)
                }
            }
        }
        .confirmationDialog(AppLanguage.text("放弃未保存内容？"), isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button(AppLanguage.text("放弃"), role: .destructive) { dismiss() }
            Button(AppLanguage.text("取消"), role: .cancel) {}
        }
        .interactiveDismissDisabled(busy || isDirty).disabled(busy)
    }
}

/// 分类拿不准时的提示，入库和灵感共用。点击由所在的行处理。
struct LayerHint: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 13)).accessibilityHidden(true)
            Text(AppLanguage.text("分类可能不准，点此修改")).font(.footnote)
        }
        .foregroundStyle(Color.caution)
        .frame(minHeight: 20).padding(.top, 2)
    }
}

@MainActor
struct Fields: View {
    @Binding var item: Garment
    var section = ""
    var showLayerHint = true
    @ScaledMetric private var layerLabelSize: CGFloat = 11
    @EnvironmentObject var book: Catalog
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if section.isEmpty || section == "功能层" {
                if showLayerHint && item.layer == nil && item.needsLayerConfirmation == true {
                    LayerHint()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(layers, id: \.self) { key in
                        let selected = item.layer == key || item.layers?.contains(key) == true
                        Button {
                            if item.layer != nil {
                                item.layer = key
                            } else {
                                var list = item.layers ?? []
                                if !selected { list.append(key) }
                                else { list.removeAll { $0 == key } }
                                item.layers = list
                            }
                        } label: {
                            Text(AppLanguage.text(labelFor(key))).font(Magazine.sans(layerLabelSize)).tracking(0.6)
                                .foregroundStyle(selected ? Color.ink : Color.captionInk)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(selected ? Color.card : Color.clear)
                                .overlay(Rectangle().strokeBorder(selected ? Color.ink : Color.hairline, lineWidth: 1))
                                .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            if section.isEmpty {
                HStack {
                    TextField(AppLanguage.text("款式"), text: $item.style_type.text).target()
                    Menu {
                        ForEach(book.styles(for: item.layer != nil ? [item.layer!] : item.layers), id: \.self) { style in
                            Button(AppLanguage.text(style)) { item.style_type = style }
                        }
                    } label: { Image(systemName: "chevron.down").target() }
                        .accessibilityLabel(AppLanguage.text("款式选项"))
                }
            }
            if section.isEmpty || section == "颜色" { colors }
        }.padding(14).background(Color.card).hairlineFrame()
    }

    var colors: some View {
        let palette = book.options.palette
        return VStack {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)], spacing: 0) {
                ForEach(palette.keys.sorted(), id: \.self) { key in
                    Button {
                        item.color_name = key
                        item.color_hex = palette[key]
                    } label: {
                        Circle().fill(Color(hex: palette[key]!)).frame(width: 26, height: 26)
                            .padding(4).overlay(Circle().stroke(Color.ink.opacity(item.color_name == key ? 1 : 0)))
                            .target()
                    }.accessibilityLabel(AppLanguage.text(key))
                }
            }
            HStack {
                TextField(AppLanguage.text("色名"), text: Binding(get: { item.color_name ?? "" }, set: { name in
                    if let hex = palette[name] { item.color_hex = hex }
                    item.color_name = name
                })).target()
                ColorPicker(AppLanguage.text("颜色"), selection: Binding(get: {
                    (palette[item.color_name ?? ""] ?? item.color_hex).map { Color(hex: $0) } ?? Color.canvas
                }, set: { color in
                    item.pickColor(color.hex)
                }), supportsOpacity: false).labelsHidden().fixedSize().target()
            }
        }
    }
}

@MainActor
struct Breakdown: View {
    @Binding var season: String
    @Binding var slots: [Garment]
    var accessibilityPrefix = ""
    var expandFirst = false
    var showUnrecognized = false
    var removable: (String) -> Void = { _ in }
    /// 槽位展开状态：按 `slot.selfKey` 显式记录（默认折叠）。
    /// 不再依赖 DisclosureGroup 的内隐状态：字段编辑/重渲染不会把已展开的槽位自动折叠；
    /// 删除槽位时同步清掉对应状态。
    @State private var expandedSlots: Set<String> = []

    var body: some View {
        SeasonChoice(value: season) { season = $0 }
            .onAppear {
                if expandFirst, let key = slots.first?.selfKey { expandedSlots.insert(key) }
            }
        ForEach($slots, id: \.selfKey) { $slot in
            let key = slot.selfKey
            VStack(spacing: 0) {
                DisclosureGroup(isExpanded: Binding(
                    get: { expandedSlots.contains(key) },
                    set: { expanded in
                        if expanded { expandedSlots.insert(key) } else { expandedSlots.remove(key) }
                    }
                )) {
                    Fields(item: $slot)
                    DeleteButton(title: AppLanguage.text("移除槽位")) {
                        expandedSlots.remove(key)
                        removable(key)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        if slot.title.isEmpty {
                            if showUnrecognized {
                                Text(AppLanguage.text("没认出来")).accessibilityLabel(AppLanguage.text("空白槽位"))
                            } else {
                                Image(systemName: "square.and.pencil").accessibilityLabel(AppLanguage.text("空白槽位"))
                            }
                        } else {
                            Text(slot.displayTitle).font(Magazine.serif(15)).tracking(0.5)
                        }
                        if slot.needsLayerConfirmation == true { LayerHint() }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier(accessibilityPrefix + (slot.title.isEmpty ? "blank-slot" : slot.title))
                Hairline()
            }
        }
        Button {
            var slot = Garment.blank
            slot.localKey = UUID().uuidString
            slot.layers = nil
            slot.layer = ""
            slots.append(slot)
        } label: {
            Text(AppLanguage.text("＋ 添加槽位")).font(Magazine.serif(12)).tracking(1.0).target()
        }.disabled(slots.count >= 50)
    }
}

struct LookEditState {
    private let initialSeason: String
    private let initialSlots: [Garment]
    var season: String
    var slots: [Garment]

    init(season: String, slots: [Garment]) {
        initialSeason = season
        initialSlots = slots
        self.season = season
        self.slots = slots
    }

    var isDirty: Bool { season != initialSeason || slots != initialSlots }
}

@MainActor
struct LookEditor: View {
    @EnvironmentObject var book: Catalog
    @State private var draft: LookEditState
    let save: @MainActor (String, [Garment]) async throws -> Void

    init(season: String, slots: [Garment], save: @escaping @MainActor (String, [Garment]) async throws -> Void) {
        _draft = State(initialValue: LookEditState(season: season, slots: slots))
        self.save = save
    }

    var body: some View {
        let valid = !draft.slots.isEmpty && draft.slots.allSatisfy { $0.valid && $0.hasColor(in: book.options.palette) }
        Editor(title: AppLanguage.text("编辑灵感"), valid: valid, isDirty: draft.isDirty, save: {
            try await save(draft.season, draft.slots)
        }) {
            Breakdown(season: $draft.season, slots: $draft.slots) { key in
                draft.slots.removeAll { $0.selfKey == key }
            }
        }
    }
}
