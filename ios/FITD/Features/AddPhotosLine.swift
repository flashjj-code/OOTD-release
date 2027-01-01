import SwiftUI

/// 底栏里参与连线的位置：加号与两个标签。
enum AddPhotosAnchor: Hashable {
    case plus
    case tab(Int)
}

struct AddPhotosAnchorKey: PreferenceKey {
    static let defaultValue: [AddPhotosAnchor: Anchor<CGRect>] = [:]

    static func reduce(value: inout [AddPhotosAnchor: Anchor<CGRect>],
                       nextValue: () -> [AddPhotosAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

/// 加号 → 目标标签的 0.5pt 墨色连线：0.18s 画入，约 2 秒后由 `Catalog` 清零。
///
/// 形态口径（只有真画线报 `line`、缺锚点/减少动态效果报 `highlight`）在
/// `IngestFlowRules.swift` 的 `AddPhotosLineState` 里，纯逻辑可被本机 harness 直跑。
struct AddingLine: View {
    let state: AddPhotosLineState
    let start: CGPoint?
    let end: CGPoint?

    @State private var drawn = false

    /// 与原型一致的底栏水平端点。灵感库在左侧，衣橱在右侧。
    static func horizontalEndpoints(plus: CGRect, target: CGRect, destination: Int) -> (start: CGPoint, end: CGPoint) {
        let y = plus.midY
        if destination == 0 {
            return (CGPoint(x: plus.minX, y: y), CGPoint(x: target.maxX, y: y))
        }
        return (CGPoint(x: plus.maxX, y: y), CGPoint(x: target.minX, y: y))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if state.drawsLine, let start, let end {
                Path { path in
                    path.move(to: start)
                    path.addLine(to: end)
                }
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
            }
            // 透明占位保证容器永不为空：缺锚点/减少动态效果（只报 highlight）时也稳定产出
            // 无障碍元素，`add-photos-line` + label/value 可被 XCUITest/VoiceOver 读到。
            Color.clear.frame(width: 1, height: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("add-photos-line")
        .accessibilityLabel(AppLanguage.text(state.label))
        .accessibilityValue(state.accessibilityValue)
        .onAppear {
            drawn = false
            withAnimation(.easeOut(duration: 0.18)) { drawn = true }
        }
    }
}

/// 底栏标签：指向目标时 28% 墨色 → 全墨，并在标签上方加一道墨色短线。
///
/// 当前页本身就是全墨的，所以「当前页目标」看的不是墨色深浅而是这道短线（复审 ③）；
/// 减少动态效果时短线改为闪一下。
struct BottomTab: View {
    let title: String
    let index: Int
    @ObservedObject var book: Catalog

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinking = false

    private var pointing: Bool { book.addingDestination == index }

    var body: some View {
        Button {
            // 选择态复位放在用户真实点 Tab 的动作里（不再用 `.onChange(of: book.tab)` 监听），
            // 程序化改 tab（截图/单测预置多选态）不会被误清。
            book.selectTab(index)
        } label: {
            VStack(spacing: 5) {
                Text(title).font(Magazine.serif(15)).tracking(0.9)
                    .foregroundStyle(book.tab == index || pointing ? Color.ink : Color.ink.opacity(0.28))
                    .opacity(blinking ? 0.35 : 1)
                    .anchorPreference(key: AddPhotosAnchorKey.self, value: .bounds) { [.tab(index): $0] }
                Circle().fill(book.tab == index ? Color.ink : Color.clear).frame(width: 3, height: 3)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(book.tab == index ? .isSelected : [])
        .onChange(of: pointing) {
            guard reduceMotion, pointing else { return }
            flash()
        }
    }

    /// 减少动态效果：不画线，目标标签闪两下。
    private func flash() {
        Task { @MainActor in
            for _ in 0..<2 {
                withAnimation(.easeInOut(duration: 0.12)) { blinking = true }
                try? await Task.sleep(for: .milliseconds(140))
                withAnimation(.easeInOut(duration: 0.12)) { blinking = false }
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }
}
