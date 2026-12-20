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
    var confirmation = "确认删除"
    var font: Font = .body
    var color = Color(hex: "#B83A3A")
    var tracking: CGFloat = 0
    let action: @MainActor () async throws -> Void
    @State private var armed = false
    @State private var busy = false
    @State private var problem = ""
    var body: some View {
        VStack {
            Button {
                guard armed else { armed = true; return }
                busy = true
                Task {
                    defer { armed = false; busy = false }
                    do { try await action() } catch { problem = message(error) }
                }
            } label: {
                Text(armed ? confirmation : title).font(font).tracking(tracking)
                    .foregroundStyle(color).target()
            }.disabled(busy)
            if !problem.isEmpty { Text(problem).note() }
        }
    }
}

@MainActor
struct Editor<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    let title: String
    let valid: Bool
    let save: @MainActor () async throws -> Void
    @ViewBuilder let content: () -> Content
    @State private var busy = false
    @State private var problem = ""
    var body: some View {
        NavigationStack {
            VStack {
                if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
                ScrollView { VStack(spacing: 16) { content() }.padding(.bottom, 20) }
            }
            .paperPage().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                try await save()
                                dismiss()
                            } catch {
                                problem = message(error)
                            }
                        }
                    }.disabled(!valid)
                }
            }
        }.interactiveDismissDisabled().disabled(busy)
    }
}

@MainActor
struct Fields: View {
    @Binding var item: Garment
    var section = ""
    @EnvironmentObject var book: Catalog
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if section.isEmpty || section == "功能层" {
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
                            Text(labelFor(key)).font(Magazine.sans(11)).tracking(0.6)
                                .foregroundStyle(selected ? Color.ink : Color.captionInk)
                                .frame(maxWidth: .infinity, minHeight: 34)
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
                    TextField("款式", text: $item.style_type.text).target()
                    Menu {
                        ForEach(book.styles(for: item.layer != nil ? [item.layer!] : item.layers), id: \.self) { style in
                            Button(style) { item.style_type = style }
                        }
                    } label: { Image(systemName: "chevron.down").target() }
                        .accessibilityLabel("款式选项")
                }
            }
            if section.isEmpty || section == "版型" {
                HStack {
                    TextField("版型", text: $item.fit.text).target()
                    Menu {
                        ForEach(["宽松", "常规", "修身", "阔腿", "直筒"], id: \.self) { name in
                            Button(name) { item.fit = name }
                        }
                    } label: { Image(systemName: "chevron.down").target() }
                        .accessibilityLabel("版型选项")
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
                    }.accessibilityLabel(key)
                }
            }
            HStack {
                TextField("色名", text: Binding(get: { item.color_name ?? "" }, set: { name in
                    if let hex = palette[name] { item.color_hex = hex }
                    item.color_name = name
                })).target()
                ColorPicker("颜色", selection: Binding(get: {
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
    var removable: (String) -> Void = { _ in }
    /// 槽位展开状态：按 `slot.selfKey` 显式记录（默认折叠）。
    /// 不再依赖 DisclosureGroup 的内隐状态：字段编辑/重渲染不会把已展开的槽位自动折叠；
    /// 删除槽位时同步清掉对应状态。
    @State private var expandedSlots: Set<String> = []

    var body: some View {
        SeasonChoice(value: season) { season = $0 }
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
                    DeleteButton(title: "移除槽位") {
                        expandedSlots.remove(key)
                        removable(key)
                    }
                } label: {
                    if slot.title.isEmpty {
                        Image(systemName: "square.and.pencil").target().accessibilityLabel("空白槽位")
                    } else {
                        Text(slot.title).font(Magazine.serif(13)).tracking(0.5).target()
                    }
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
            Text("＋ 添加槽位").font(Magazine.serif(12)).tracking(1.0).target()
        }.disabled(slots.count >= 50)
    }
}

@MainActor
struct LookEditor: View {
    @EnvironmentObject var book: Catalog
    @State var season: String
    @State var slots: [Garment]
    let save: @MainActor (String, [Garment]) async throws -> Void
    var body: some View {
        let valid = !slots.isEmpty && slots.allSatisfy { $0.valid && $0.hasColor(in: book.options.palette) }
        Editor(title: "编辑拆解", valid: valid, save: {
            try await save(season, slots)
        }) {
            Breakdown(season: $season, slots: $slots) { key in
                slots.removeAll { $0.selfKey == key }
            }
        }
    }
}
