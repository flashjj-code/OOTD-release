import SwiftUI
import UIKit

/// 高定杂志画册语汇：暖白纸底、炭黑细线、思源宋体、直角、零阴影。
extension Color {
    static let hairline = Color(red: 234/255, green: 230/255, blue: 223/255)
    /// 提示可能要改的地方，比警示红轻一档。
    static let caution = Color(red: 143/255, green: 90/255, blue: 20/255)
    static let hairlineStrong = Color(red: 28/255, green: 27/255, blue: 25/255).opacity(0.26)
    static let card = Color(red: 255/255, green: 254/255, blue: 251/255)
}

enum Magazine {
    /// 打包内置的思源宋体（Noto Serif CJK SC，SIL OFL 1.1）。
    /// iOS 通过 Info.plist 的 UIAppFonts 注册后可按 PostScript 名找到；缺失时回退系统衬线。
    private static let serifPostScript = "NotoSerifCJKsc-Regular"
    private static let hasSerif: Bool = UIFont(name: serifPostScript, size: 12) != nil

    /// 全 App 统一放大一档：小于 28pt 的正文与副文案 +2pt，页面大标题保持优雅比例。
    private static func bumped(_ size: CGFloat) -> CGFloat {
        size < 28 ? size + 2 : size
    }

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if hasSerif { return .custom(serifPostScript, size: bumped(size)) }
        return .system(size: bumped(size), weight: weight, design: .serif)
    }

    /// 已经按原型字号和动态字体缩放时，不再额外放大或重复缩放。
    static func sizedSerif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if hasSerif { return .custom(serifPostScript, fixedSize: size) }
        return .system(size: size, weight: weight, design: .serif)
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: bumped(size), weight: weight)
    }
}

/// 0.5pt 发丝线：分组、清单、底栏顶部统一用它。
struct Hairline: View {
    var inset: CGFloat = 0
    var height: CGFloat = 0.5
    var body: some View {
        Rectangle().fill(Color.hairline).frame(height: height).padding(.horizontal, inset)
    }
}

extension View {
    /// 直角发丝边框：1pt 暖灰细线，零阴影。
    func hairlineFrame(_ width: CGFloat = 1) -> some View {
        overlay(Rectangle().strokeBorder(Color.hairline, lineWidth: width))
    }

    /// 略重一点的细线框，用于「存入相册」这类极简操作按钮。
    func lineBox(_ width: CGFloat = 1) -> some View {
        overlay(Rectangle().strokeBorder(Color.hairlineStrong, lineWidth: width))
    }
}
