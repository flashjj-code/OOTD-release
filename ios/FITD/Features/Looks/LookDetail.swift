import SwiftUI

@MainActor
struct LookDetail: View {
    @ScaledMetric(relativeTo: .caption) private var detailSmallFontSize: CGFloat = 12
    let id: String
    @EnvironmentObject var book: Catalog
    @Environment(\.dismiss) private var dismiss
    @State private var detail: Detail?
    @State private var editing = false
    @State private var problem = ""
    private enum Edit { case season(String), match(Garment?) }
    @State private var pending = PendingChanges<Edit>()
    @State private var automatic: String?

    private var displayed: Detail? {
        guard let detail else { return nil }
        var season = detail.season
        if case .season(let value) = pending["season"] { season = value }
        let matches = detail.matches.map { match -> Match in
            guard case .match(let item) = pending[match.id] else { return match }
            return Match(slot: match.slot, item: item, status: item == nil ? "miss" : "hit",
                         isEquivalent: false, fitDifference: nil, candidates: match.candidates)
        }
        return Detail(season: season, cover_image_path: detail.cover_image_path,
                      preview_image_path: detail.preview_image_path, matches: matches)
    }

    private func submit(_ key: String, _ edit: Edit, write: @escaping @MainActor () throws -> Void) {
        let token = withAnimation(feedbackAnimation()) { pending.begin(key, edit) }
        book.afterFeedback {
            do {
                try write()
                load()
                pending.finish(key, token)
            } catch {
                if withAnimation(feedbackAnimation(), { pending.finish(key, token) }) { book.notify(AppLanguage.text("保存失败，请重试"), failure: true) }
            }
        }
    }
    @State private var expanded: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let detail = displayed {
                    SeasonChoice(value: detail.season) { value in
                        guard value != detail.season else { return }
                        submit("season", .season(value)) { try book.updateLookSeason(id, season: value) }
                    }
                    Photo(paths: [detail.preview_image_path, detail.cover_image_path],
                          naturalSize: true,
                          zoomable: true,
                          zoomPaths: [detail.cover_image_path, detail.preview_image_path],
                          identifier: "look-detail-photo").frame(maxHeight: 390)
                    matching(detail)
                    actions(detail).disabled(!pending.isEmpty)
                } else if problem.isEmpty {
                    ProgressView()
                }
            }
            .padding(.top, 6)
            .disabled(automatic != nil)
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
                }.accessibilityLabel(AppLanguage.text("返回"))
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
                Text(AppLanguage.text("单品匹配")).font(Magazine.serif(12)).tracking(1.6).foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                Text(AppLanguage.text("已有 %@ / %@", String(hits), String(detail.matches.count)))
                    .font(Magazine.sans(detailSmallFontSize - 1.5)).tracking(1.0).foregroundStyle(Color.captionInk)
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
            withAnimation(feedbackAnimation()) { expanded = expanded == match.id ? nil : match.id }
        } label: {
            HStack(spacing: 12) {
                if let item = match.item, !item.paths.isEmpty {
                    Photo(paths: item.paths, ratio: 34.0 / 46.0).frame(width: 34)
                } else {
                    Rectangle().fill(Color.canvas).frame(width: 34, height: 46).hairlineFrame()
                }
                Text(match.item?.displayTitle ?? match.slot.displayTitle)
                    .font(Magazine.serif(12.5)).tracking(0.6).foregroundStyle(Color.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text(AppLanguage.text(match.tags))
                    .font(Magazine.sans(detailSmallFontSize - 2)).tracking(1.0)
                    .foregroundStyle(match.status == "hit" || match.status == "alt" ? Color.captionInk : Color.ink.opacity(0.28))
                    .lineLimit(1).fixedSize()
                Image(systemName: expanded == match.id ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .light)).foregroundStyle(Color.captionInk)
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
                                    tile(item, occupied: candidate.occupied, manuallySpecified: candidate.manuallySpecified, current: item.id == match.item?.id)
                                }.buttonStyle(.plain).disabled(candidate.isDisabled)
                            }
                        }
                    }.padding(.vertical, 2)
                }
            }
            HStack(spacing: 24) {
                Button { change(match, nil) } label: { choose(AppLanguage.text("标为暂缺")) }.buttonStyle(.plain)
                Button { change(match, nil, auto: true) } label: {
                    if automatic == match.id { ProgressView().frame(minHeight: 44) }
                    else { choose(AppLanguage.text("自动匹配")) }
                }.buttonStyle(.plain)
                Spacer(minLength: 0)
            }
        }.padding(.vertical, 10)
    }

    func tile(_ item: Garment, occupied: Bool, manuallySpecified: Bool, current: Bool) -> some View {
        VStack(spacing: 5) {
            Photo(paths: item.paths, ratio: 1).frame(width: 56)
                .overlay(alignment: .topTrailing) {
                    if current {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.ink).padding(4)
                    }
                }
            Text(item.displayTitle).font(Magazine.sans(9)).tracking(0.3)
                .foregroundStyle(manuallySpecified ? Color.ink.opacity(0.28) : Color.captionInk).lineLimit(1)
            if occupied {
                Text(AppLanguage.text("本套已用")).font(Magazine.sans(8.5)).tracking(0.4).foregroundStyle(Color.ink.opacity(0.28))
            }
        }.frame(width: 56).contentShape(Rectangle())
    }

    func choose(_ text: String) -> some View {
        Text(text).font(Magazine.sans(detailSmallFontSize - 1.5)).tracking(1.0).foregroundStyle(Color.captionInk)
            .frame(minWidth: 44, minHeight: 36).contentShape(Rectangle())
    }

    func actions(_ detail: Detail) -> some View {
        HStack(spacing: 28) {
            Spacer(minLength: 0)
            Button { editing = true } label: {
                Text(AppLanguage.text("编辑灵感")).font(Magazine.serif(12)).tracking(1.4).foregroundStyle(Color.ink)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            DeleteButton(title: AppLanguage.text("删除灵感"), font: Magazine.serif(12), color: Color.ink, tracking: 1.4, deletingLook: true) {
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
        if auto {
            automatic = m.id
            book.afterFeedback {
                defer { automatic = nil }
                do { try book.clearOverride(slotId: m.id); load() }
                catch { book.notify(AppLanguage.text("保存失败，请重试"), failure: true) }
            }
            return
        }
        let garment = book.clothes.first { $0.id == item }
        submit(m.id, .match(garment)) {
            if let item { try book.setOverride(slotId: m.id, itemId: item) }
            else { try book.setMissing(slotId: m.id) }
        }
    }

    func load() {
        guard let fresh = book.detail(lookId: id) else {
            if problem.isEmpty { problem = AppLanguage.text("加载失败") }
            return
        }
        detail = fresh
        problem = ""
    }
}
