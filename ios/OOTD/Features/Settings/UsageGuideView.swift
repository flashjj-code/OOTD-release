import SwiftUI

struct UsageGuideView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames = [Topic: Int]()
    @State private var seen = Set<Topic>()
    @State private var queue = [Topic]()
    @State private var playback: Task<Void, Never>?
    @State private var viewport = CGRect.zero

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(Topic.allCases, id: \.self) { topic in
                    VStack(alignment: .leading, spacing: 6) {
                        scene(topic)
                        HStack(alignment: .top) {
                            Text(topic.copy("title")).font(Magazine.serif(17))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !reduceMotion {
                                Button { enqueue(topic, replay: true) } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                        .frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(AppLanguage.text("help.replay", topic.copy("title")))
                            }
                        }
                        Text(topic.copy("body"))
                            .font(.subheadline).foregroundStyle(Color.captionInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Hairline()
                }
            }.padding(16)
        }
        .coordinateSpace(name: "guide-scroll")
        .background {
            GeometryReader { proxy in
                Color.clear.onAppear { viewport = CGRect(origin: .zero, size: proxy.size) }
                    .onChange(of: proxy.size) { _, size in viewport = CGRect(origin: .zero, size: size) }
            }
        }
        .onPreferenceChange(SceneFrames.self) { locations in
            guard !reduceMotion else { return }
            for topic in Topic.allCases {
                guard let rect = locations[topic], rect.height > 0,
                      rect.intersection(viewport).height >= rect.height * 0.6,
                      seen.insert(topic).inserted else { continue }
                enqueue(topic)
            }
        }
        .onDisappear { playback?.cancel() }
        .background(Color.paper)
        .navigationTitle(AppLanguage.text("help.title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func enqueue(_ topic: Topic, replay: Bool = false) {
        if replay { queue.removeAll { $0 == topic } }
        queue.append(topic)
        guard playback == nil else { return }
        playback = Task { @MainActor in
            defer { playback = nil }
            while !queue.isEmpty && !Task.isCancelled {
                let next = queue.removeFirst()
                for phase in 0...2 {
                    guard !Task.isCancelled else { return }
                    frames[next] = phase
                    if phase < 2 { try? await Task.sleep(for: .milliseconds(1800)) }
                }
            }
        }
    }

    private func scene(_ topic: Topic) -> some View {
        let phase = reduceMotion ? 2 : frames[topic] ?? 0
        return illustration(topic, phase: phase)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 204)
            .background(Color.canvas)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: SceneFrames.self,
                        value: [topic: proxy.frame(in: .named("guide-scroll"))])
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(phase == 2 ? topic.copy("alt") : topic.copy("frame" + String(phase)))
            .accessibilityIdentifier("guide-scene-" + topic.rawValue)
    }

    private struct SceneFrames: PreferenceKey {
        static var defaultValue: [Topic: CGRect] { [:] }
        static func reduce(value: inout [Topic: CGRect], nextValue: () -> [Topic: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    @ViewBuilder private func illustration(_ topic: Topic, phase: Int) -> some View {
        switch topic {
        case .split:
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    garment("T恤", layer: "inner", color: .white, framed: phase >= 1)
                    garment("牛仔裤", layer: "bottom", color: .blue.opacity(0.6), framed: phase >= 1)
                    garment("托特包", layer: "bag", color: .brown.opacity(0.5), framed: phase >= 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLanguage.text(phase == 2 ? "已拆成 %@ 件" : "识别出 %@ 件", "3"))
                        .font(.caption)
                    if phase == 2 {
                        row("tshirt", "T恤")
                        row("figure.walk", "牛仔裤")
                        row("bag", "托特包")
                        Text(AppLanguage.text("放进衣橱 %@ 件", "3")).font(.caption)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        case .look:
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    garment("T恤", layer: "inner", color: .white, framed: false)
                    garment("半身裙", layer: "bottom", color: .blue.opacity(0.6), framed: false)
                    garment("托特包", layer: "bag", color: .brown.opacity(0.5), framed: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if phase > 0 {
                        Text(AppLanguage.text("单品匹配")).font(.caption)
                        row("tshirt", "T恤", status: "已有")
                        row("figure.walk", "半身裙", status: "相近")
                        row("bag", "托特包", status: "暂缺")
                        if phase == 2 { Text(AppLanguage.text("已有 %@ / %@", "1", "3")).font(.caption) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        case .trip:
            VStack(spacing: 8) {
                HStack {
                    Text(AppLanguage.text("春秋"))
                    Spacer()
                    Text(AppLanguage.text("%@ 晚", "3"))
                    Text(AppLanguage.text("打包")).font(.caption)
                }
                if phase > 0 {
                    row("photo.on.rectangle", "可搭灵感", detail: AppLanguage.text("%@ 件 / %@ 套", "5", "4"))
                    HStack {
                        ForEach(0..<4) { _ in
                            Image(systemName: "photo").frame(maxWidth: .infinity, minHeight: 34)
                                .background(Color.paper)
                        }
                    }
                }
                if phase == 2 {
                    HStack {
                        Sketch(style: "风衣", layer: "outer")
                        Sketch(style: "T恤", layer: "inner")
                        Sketch(style: "针织衫", layer: "mid")
                        Sketch(style: "牛仔裤", layer: "bottom")
                        Sketch(style: "运动鞋", layer: "shoes")
                    }.frame(height: 42)
                }
            }.font(.subheadline)
        case .clean:
            VStack(spacing: 6) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLanguage.text("照片中")).font(.caption)
                        garment("T恤", layer: "inner", color: .white, framed: false)
                        garment("牛仔裤", layer: "bottom", color: .blue.opacity(0.6), framed: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if phase > 0 {
                            Text(AppLanguage.text("衣橱已有")).font(.caption)
                            row("tshirt", "T恤", status: phase == 2 ? "已勾选" : nil)
                            row("figure.walk", "牛仔裤", status: phase == 2 ? "已勾选" : nil)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if phase == 2 {
                    Label(AppLanguage.text("移出 %@ 件", "2"), systemImage: "trash")
                        .font(.caption).foregroundStyle(Color.removal)
                }
            }
        }
    }

    private func garment(_ style: String, layer: String, color: Color, framed: Bool) -> some View {
        Sketch(style: style, layer: layer)
            .frame(height: 54)
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(color)
            .overlay { Rectangle().strokeBorder(framed ? Color.ink : Color.clear, lineWidth: 1) }
    }

    private func row(_ icon: String, _ key: String, status: String? = nil, detail: String? = nil) -> some View {
        HStack {
            Image(systemName: icon).frame(width: 22)
            Text(AppLanguage.text(key))
            Spacer(minLength: 4)
            if let detail { Text(detail) }
            if let status {
                Text(AppLanguage.text(status)).foregroundStyle(status == "暂缺" ? Color.captionInk : Color.ink)
            }
        }
        .font(.caption)
        .padding(4)
        .background(Color.paper)
    }

    private enum Topic: String, CaseIterable {
        case split, look, trip, clean

        func copy(_ field: String) -> String {
            AppLanguage.text("help.\(rawValue).\(field)")
        }
    }
}
