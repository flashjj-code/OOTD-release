import SwiftUI

private let declutterSpread = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

@MainActor
struct DeclutterView: View {
    @EnvironmentObject var book: Catalog
    let edit: (Garment) -> Void
    @State private var result: DeclutterResult?

    var body: some View {
        ScrollView {
            if let result, !result.items.isEmpty {
                LazyVGrid(columns: declutterSpread, spacing: 16) {
                    ForEach(result.items, id: \.selfKey) { item in
                        Button { edit(item) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Photo(paths: item.paths)
                                Text(item.style_type ?? "")
                                    .font(Magazine.serif(13)).tracking(0.4).lineLimit(1)
                                    .foregroundStyle(Color.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("declutter-card")
                    }
                }.clearsTabBar()
            }
        }.overlay {
            if let result {
                if result.coldStart {
                    Text("灵感满 5 套后开启").font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                } else if result.items.isEmpty {
                    Text("暂无断舍离单品").font(Magazine.sans(11)).tracking(0.8).foregroundStyle(Color.captionInk)
                }
            } else {
                ProgressView()
            }
        }
        .refreshable { result = await book.declutter() }
        .task(id: book.revision) { result = await book.declutter() }
    }
}
