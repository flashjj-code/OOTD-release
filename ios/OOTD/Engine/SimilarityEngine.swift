import Foundation

/// 相似款判定的输入：只需层、色、款名/版型（款名与版型只用于排序展示，不参与判定）。
struct SimilaritySubject: Equatable, Sendable {
    var id: String
    var styleType: String
    var fit: String
    var layers: [String]
    var color: ColorValue

    init(id: String,
         styleType: String,
         fit: String,
         layers: [String],
         colorName: String,
         colorHex: String,
         mappedPresetColor: String? = nil) {
        self.id = id
        self.styleType = styleType
        self.fit = fit
        self.layers = layers
        var mapped = mappedPresetColor
        if mapped == nil {
            let hex = colorHex.range(of: "^#[a-fA-F0-9]{6}$", options: .regularExpression) != nil ? colorHex : "#808080"
            let near = ColorEngine.nearest(hex: hex)
            mapped = near.d <= 22 ? near.name : nil
        }
        self.color = ColorValue(colorName: colorName, colorHex: colorHex, mappedPresetColor: mapped)
    }

    init(item: WardrobeItem) {
        self.init(id: item.id,
                  styleType: item.styleType,
                  fit: item.fit,
                  layers: item.layers,
                  colorName: item.colorName,
                  colorHex: item.colorHex,
                  mappedPresetColor: item.mappedPresetColor)
    }

    /// 直接用已算好的 `ColorValue`（测试/把已有单品转成比较对象时用，不再重新算最近预设色）。
    init(id: String, styleType: String, fit: String, layers: [String], color: ColorValue) {
        self.id = id
        self.styleType = styleType
        self.fit = fit
        self.layers = layers
        self.color = color
    }

    /// 从模型识别输出构造（`recognizeSingle` 的结果）：色按 `ColorEngine.color(name:hex:)` 归一。
    init(recognized garment: RecognizedGarment, id: String) {
        let color = (try? ColorEngine.color(name: garment.colorName, hex: garment.colorHex))
            ?? ColorValue(colorName: garment.colorName, colorHex: garment.colorHex, mappedPresetColor: nil)
        self.init(id: id,
                  styleType: garment.styleType,
                  fit: garment.fit,
                  layers: garment.layers,
                  colorName: color.colorName,
                  colorHex: color.colorHex,
                  mappedPresetColor: color.mappedPresetColor)
    }

    var colorGroup: String { ColorEngine.group(color) }
}

/// 相似款判定（纯函数，可单测）。规格 B3：
/// ① 层有交集（配饰层要求 `MatcherEngine.accessoryGroup` 相同）；② `ColorEngine.group` 相同。
/// 款式名、版型只用于排序与展示（同名、同版型排前），不参与判定。
enum SimilarityEngine {
    /// 两条同时成立才算相似款（不与自己比较）。
    static func isSimilar(_ a: SimilaritySubject, _ b: SimilaritySubject) -> Bool {
        guard a.id != b.id else { return false }
        return layersMatch(a, b) && a.colorGroup == b.colorGroup
    }

    static func layersMatch(_ a: SimilaritySubject, _ b: SimilaritySubject) -> Bool {
        let shared = Set(a.layers).intersection(b.layers)
        guard !shared.isEmpty else { return false }
        // 除配饰外还有共同层 → 层匹配；只有配饰层时按配饰部位细分（手表/腰带/眼镜…）。
        if shared.contains(where: { $0 != "accessory" }) { return true }
        return MatcherEngine.accessoryGroup(a.styleType) == MatcherEngine.accessoryGroup(b.styleType)
    }

    /// 在候选里找与 `target` 相似的单品（排除自己）；排序：同款名 → 同版型 → 同层多 → id。
    static func similar(to target: SimilaritySubject, in candidates: [SimilaritySubject]) -> [SimilaritySubject] {
        let matched = candidates.filter { isSimilar(target, $0) }
        let sharedCount: (SimilaritySubject) -> Int = { Set(target.layers).intersection($0.layers).count }
        return matched.sorted { lhs, rhs in
            let ls = lhs.styleType == target.styleType
            let rs = rhs.styleType == target.styleType
            if ls != rs { return ls }
            let lf = lhs.fit == target.fit
            let rf = rhs.fit == target.fit
            if lf != rf { return lf }
            let lc = sharedCount(lhs)
            let rc = sharedCount(rhs)
            if lc != rc { return lc > rc }
            return lhs.id < rhs.id
        }
    }
}
