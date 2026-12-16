import SwiftUI

@MainActor
struct TripView: View {
    @EnvironmentObject var book: Catalog
    @State private var nights = 3
    @State private var failed = false
    @State private var version = 0
    @State private var expanded: String?

    private var season: String { book.settings.tripSeason }

    var body: some View {
        VStack(spacing: 10) {
            SeasonChoice(value: season) { value in
                var settings = book.settings
                settings.tripSeason = value
                book.updateSettings(settings)
                reset()
            }
            HStack(spacing: 14) {
                stepper("minus", off: nights <= 1) { nights = max(1, nights - 1) }
                Text("\(nights) 晚").font(Magazine.serif(22)).tracking(0.6).foregroundStyle(Color.ink)
                stepper("plus", off: nights >= 14) { nights = min(14, nights + 1) }
                Spacer(minLength: 8)
                if let plan = book.tripPlan {
                    Text("\(plan.summary.itemCount) 件")
                        .font(Magazine.sans(10)).tracking(1.0).foregroundStyle(Color.captionInk)
                }
                Button { pack() } label: {
                    Text("打包").font(Magazine.sans(12)).tracking(2.4).foregroundStyle(Color.paper)
                        .padding(.horizontal, 26).padding(.vertical, 13)
                        .background(Color.ink)
                }
            }
            if let plan = book.tripPlan, !plan.looks.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("可搭灵感").font(Magazine.serif(12)).tracking(1.6).foregroundStyle(Color.captionInk)
                        covers(plan.looks)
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
                    }.padding(.bottom, 4)
                }
            } else {
                Spacer()
                if failed { Retry { pack() } }
                else if book.tripPlan != nil { Text("本季暂无可搭灵感").note() }
                else { Spacer() }
                Spacer()
            }
        }
        .onChange(of: nights) { reset() }
        .onChange(of: book.revision) { refresh() }
    }

    /// 衣橱/灵感数据变更（revision 变化）时，已出的出游结果按当前数据重算一次，
    /// 而不是清空成「本季暂无可搭灵感」——否则顶部的「可搭灵感」横条会莫名消失、
    /// 平铺图画布也跟着不见，用户看到的是空态。
    func refresh() {
        expanded = nil
        version += 1
        guard book.tripPlan != nil else { return }
        book.planTrip(season: season, nights: nights)
        failed = book.tripPlan == nil
    }

    /// 透明底 1pt 细线圆形步进按钮；nights 到 1 / 14 边界时对应按钮禁用并降透明度。
    func stepper(_ icon: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .light))
                .foregroundStyle(Color.ink)
                .frame(width: 32, height: 32)
                .overlay(Circle().strokeBorder(Color.hairlineStrong, lineWidth: 1))
                .contentShape(Circle())
        }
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
                            ForEach(plan.items.filter { look.itemIds.contains($0.id) }) { piece in
                                Photo(paths: piece.item.paths, ratio: 1).frame(width: 72)
                            }
                        }
                    }
                }.padding(.vertical, 6)
            }
        }
    }

    func reset() {
        version += 1
        expanded = nil
        book.tripPlan = nil
        failed = false
    }

    func pack() {
        reset()
        book.planTrip(season: season, nights: nights)
        failed = book.tripPlan == nil
    }
}

@MainActor
private struct TripBoard: View {
    /// 画布 232 × 1580/1280 ≈ 286pt。
    private static let plate: CGFloat = 232
    @EnvironmentObject var book: Catalog
    let items: [Garment]
    @State private var images = [String: UIImage]()
    @State private var busy = true
    @State private var outcome: FlatlayExporter.SaveResult?
    var body: some View {
        VStack(spacing: 0) {
            Group {
                if images.count == items.count && !items.isEmpty {
                    FlatlayCanvas(items: items, images: images).frame(maxWidth: Self.plate)
                } else {
                    VStack(spacing: 8) {
                        if busy { ProgressView() }
                    }.frame(maxWidth: .infinity, minHeight: 286)
                }
            }.padding(.top, 10)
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
                }.disabled(busy)
            }.padding(.horizontal, 14).frame(height: 40)
        }
        .background(Color.card)
        .hairlineFrame()
        .task {
            await load()
            busy = false
        }
    }

    func load() async {
        images = await FlatlayExporter.preload(items, catalog: book)
        outcome = images.count == items.count ? nil : .failed
    }

    @MainActor func save() async {
        busy = true
        defer { busy = false }
        if images.count != items.count { await load() }
        guard let png = FlatlayExporter.render(items, images) else { outcome = .failed; return }
        outcome = await FlatlayExporter.save(png)
        if outcome == .saved {
            outcome = nil
            book.notify("已存入相册")
        }
    }
}
