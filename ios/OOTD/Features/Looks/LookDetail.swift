import SwiftUI

@MainActor
struct LookDetail: View {
    let id: String
    @EnvironmentObject var book: Catalog
    @Environment(\.dismiss) private var dismiss
    @State private var detail: Detail?
    @State private var editing = false
    @State private var problem = ""
    @State private var busy = false
    @State private var expanded: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let detail {
                    SeasonChoice(value: detail.season) { value in
                        guard value != detail.season else { return }
                        busy = true
                        do {
                            try book.updateLookSeason(id, season: value)
                            load()
                        } catch {
                            problem = message(error)
                        }
                        busy = false
                    }
                    Photo(paths: [detail.preview_image_path, detail.cover_image_path],
                          naturalSize: true,
                          zoomable: true,
                          zoomPaths: [detail.cover_image_path, detail.preview_image_path],
                          identifier: "look-detail-photo").frame(maxHeight: 390)
                    matching(detail)
                    actions(detail)
                } else if problem.isEmpty {
                    ProgressView()
                }
            }
            .padding(.top, 6)
            .disabled(busy)
        }
        .paperPage()
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 17, weight: .light))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.accessibilityLabel("返回")
            }
        }
        .safeAreaInset(edge: .top) {
            if !problem.isEmpty {
                Retry(text: problem) { load() }.background(Color.paper)
            }
        }
        .task(id: book.revision) { load() }
    }

    func ordered(_ detail: Detail) -> [Match] {
        detail.matches.sorted {
            (layers.firstIndex(of: $0.slot.layer ?? "") ?? 7) < (layers.firstIndex(of: $1.slot.layer ?? "") ?? 7)
        }
    }

    func matching(_ detail: Detail) -> some View {
        let hits = detail.matches.filter { $0.status == "hit" }.count
        let rows = ordered(detail)
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("单品匹配").font(Magazine.serif(12)).tracking(1.6).foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                Text("已有 \(hits) / \(detail.matches.count)")
                    .font(Magazine.sans(10.5)).tracking(1.0).foregroundStyle(Color.captionInk)
            }.padding(.bottom, 8)
            Hairline()
            ForEach(rows) { match in
                row(match)
                if expanded == match.id { picking(match) }
                if match.id != rows.last?.id { Hairline() }
            }
        }
    }

    func row(_ match: Match) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { expanded = expanded == match.id ? nil : match.id }
        } label: {
            HStack(spacing: 12) {
                if let item = match.item, !item.paths.isEmpty {
                    Photo(paths: item.paths, ratio: 34.0 / 46.0).frame(width: 34)
                } else {
                    Rectangle().fill(Color.canvas).frame(width: 34, height: 46).hairlineFrame()
                }
                Text(match.item?.title ?? match.slot.title)
                    .font(Magazine.serif(12.5)).tracking(0.6).foregroundStyle(Color.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text(match.tags)
                    .font(Magazine.sans(10)).tracking(1.0)
                    .foregroundStyle(match.status == "hit" || match.status == "alt" ? Color.captionInk : Color.ink.opacity(0.28))
                    .lineLimit(1).fixedSize()
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    func picking(_ match: Match) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !match.candidates.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(match.candidates) { candidate in
                            if let item = book.clothes.first(where: { $0.id == candidate.id }) {
                                Button { change(match, candidate.id) } label: {
                                    tile(item, occupied: candidate.occupied, current: item.id == match.item?.id)
                                }.buttonStyle(.plain)
                            }
                        }
                    }.padding(.vertical, 2)
                }
            }
            HStack(spacing: 24) {
                Button { change(match, nil) } label: { choose("标为缺失") }.buttonStyle(.plain)
                Button { change(match, nil, auto: true) } label: { choose("自动匹配") }.buttonStyle(.plain)
                Spacer(minLength: 0)
            }
        }.padding(.vertical, 10)
    }

    func tile(_ item: Garment, occupied: Bool, current: Bool) -> some View {
        VStack(spacing: 5) {
            Photo(paths: item.paths, ratio: 1).frame(width: 56)
                .overlay(alignment: .topTrailing) {
                    if current {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.ink).padding(4)
                    }
                }
            Text(item.title).font(Magazine.sans(9)).tracking(0.3)
                .foregroundStyle(occupied ? Color.ink.opacity(0.28) : Color.captionInk).lineLimit(1)
            if occupied {
                Text("占用").font(Magazine.sans(8.5)).tracking(0.4).foregroundStyle(Color.ink.opacity(0.28))
            }
        }.frame(width: 56).contentShape(Rectangle())
    }

    func choose(_ text: String) -> some View {
        Text(text).font(Magazine.sans(10.5)).tracking(1.0).foregroundStyle(Color.captionInk)
            .frame(minWidth: 44, minHeight: 36).contentShape(Rectangle())
    }

    func actions(_ detail: Detail) -> some View {
        HStack(spacing: 28) {
            Spacer(minLength: 0)
            Button { editing = true } label: {
                Text("编辑拆解").font(Magazine.serif(12)).tracking(1.4).foregroundStyle(Color.ink)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            DeleteButton(title: "删除灵感", font: Magazine.serif(12), color: Color.ink, tracking: 1.4) {
                try book.deleteLook(id)
                dismiss()
            }
        }.sheet(isPresented: $editing) {
            LookEditor(season: detail.season, slots: detail.matches.map(\.slot)) { season, slots in
                try book.saveLookSlots(lookId: id, season: season, slots: slots)
                load()
            }
        }
    }

    func change(_ m: Match, _ item: String?, auto: Bool = false) {
        busy = true
        do {
            if auto {
                try book.clearOverride(slotId: m.id)
            } else if let item {
                try book.setOverride(slotId: m.id, itemId: item)
            } else {
                try book.setMissing(slotId: m.id)
            }
            book.refreshWardrobe()
            load()
        } catch {
            problem = message(error)
        }
        busy = false
    }

    func load() {
        guard let fresh = book.detail(lookId: id) else {
            if problem.isEmpty { problem = "重试" }
            return
        }
        detail = fresh
        problem = ""
    }
}
