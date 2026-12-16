import Foundation

enum ColorFailure: Error, Equatable {
    case invalid
}

/// CIE Lab（D65 白点），只在颜色引擎内部流转。
struct LabValue: Equatable, Sendable {
    var l: Double
    var a: Double
    var b: Double
}

struct NearestColor: Equatable, Sendable {
    var name: String
    var d: Double
}

/// 与 `server/src/services/colors.ts` 逐行对齐的纯 Swift 颜色引擎。
///
/// CIEDE2000 逐字照搬 culori：D65 白点 `(0.3127/0.329, 1, (1-0.3127-0.329)/0.329)`、
/// sRGB→XYZ65 的 9 个矩阵系数、`e = 216/24389`、`k = 24389/27`、线性化阈值 `abs <= 0.04045`，
/// 保证与 `node_modules/culori` 的 `differenceCiede2000()` 误差 `< 1e-9`。
enum ColorEngine {
    /// 15 预设色，顺序与 TS `palette` 声明顺序完全一致（并列时靠它兜底）。
    static let orderedPalette: [(name: String, hex: String)] = [
        ("黑色", "#26262a"),
        ("深灰色", "#5b5c61"),
        ("浅灰色", "#bdbcb8"),
        ("银色", "#c4c6cc"),
        ("白色", "#fbfaf7"),
        ("米白色", "#ebe3d3"),
        ("米色", "#d2bd9b"),
        ("卡其色", "#ab9569"),
        ("驼色", "#b08256"),
        ("深棕色", "#5c4031"),
        ("藏青色", "#2a3854"),
        ("牛仔蓝", "#5f82aa"),
        ("浅蓝色", "#b4cbe2"),
        ("军绿色", "#6d7150"),
        ("酒红色", "#762f39"),
    ]

    static let groups: [String: String] = [
        "白色": "白色系",
        "米白色": "白色系",
        "米色": "米卡其系",
        "卡其色": "米卡其系",
        "驼色": "棕驼系",
        "深棕色": "棕驼系",
        "银色": "浅灰色",
        "浅蓝色": "蓝色系",
        "牛仔蓝": "蓝色系",
    ]

    static let alternatives: [[String]] = [
        ["黑色", "深灰色"],
        ["米白色", "米色"],
        ["卡其色", "驼色"],
        ["藏青色", "牛仔蓝"],
    ]

    /// 模型/用户可能给出的非预设色名，逐条照搬 TS `aliases`。
    static let aliases: [String: String] = [
        "黑": "黑色",
        "纯黑": "黑色",
        "炭黑": "黑色",
        "灰": "深灰色",
        "灰色": "深灰色",
        "中灰": "深灰色",
        "炭灰": "深灰色",
        "深灰": "深灰色",
        "浅灰": "浅灰色",
        "淡灰": "浅灰色",
        "银灰": "浅灰色",
        "银": "银色",
        "金属色": "银色",
        "白": "白色",
        "纯白": "白色",
        "米白": "米白色",
        "奶白": "米白色",
        "象牙白": "米白色",
        "珍珠白": "米白色",
        "米": "米色",
        "杏色": "米色",
        "裸色": "米色",
        "卡其": "卡其色",
        "沙色": "卡其色",
        "驼": "驼色",
        "焦糖色": "驼色",
        "浅棕": "驼色",
        "棕": "深棕色",
        "棕色": "深棕色",
        "褐色": "深棕色",
        "咖啡色": "深棕色",
        "咖色": "深棕色",
        "巧克力色": "深棕色",
        "藏蓝": "藏青色",
        "藏青": "藏青色",
        "海军蓝": "藏青色",
        "深蓝": "藏青色",
        "宝蓝": "藏青色",
        "牛仔": "牛仔蓝",
        "水洗蓝": "牛仔蓝",
        "蓝": "牛仔蓝",
        "蓝色": "牛仔蓝",
        "浅蓝": "浅蓝色",
        "天蓝": "浅蓝色",
        "淡蓝": "浅蓝色",
        "冰蓝": "浅蓝色",
        "军绿": "军绿色",
        "橄榄绿": "军绿色",
        "橄榄色": "军绿色",
        "灰绿": "军绿色",
        "灰绿色": "军绿色",
        "墨绿": "军绿色",
        "墨绿色": "军绿色",
        "草绿": "军绿色",
        "深绿": "军绿色",
        "森林绿": "军绿色",
        "绿": "军绿色",
        "绿色": "军绿色",
        "酒红": "酒红色",
        "暗红": "酒红色",
        "枣红": "酒红色",
        "深红": "酒红色",
        "勃艮第红": "酒红色",
        "红": "酒红色",
        "红色": "酒红色",
        "black": "黑色",
        "grey": "深灰色",
        "gray": "深灰色",
        "silver": "银色",
        "white": "白色",
        "ivory": "米白色",
        "offwhite": "米白色",
        "beige": "米色",
        "khaki": "卡其色",
        "camel": "驼色",
        "brown": "深棕色",
        "navy": "藏青色",
        "denim": "牛仔蓝",
        "blue": "牛仔蓝",
        "lightblue": "浅蓝色",
        "olive": "军绿色",
        "armygreen": "军绿色",
        "wine": "酒红色",
        "burgundy": "酒红色",
        "red": "酒红色",
    ]

    static let palette: [String: String] = {
        var map = [String: String]()
        for entry in orderedPalette { map[entry.name] = entry.hex }
        return map
    }()

    private static let aliasIndex: [String: String] = {
        var map = [String: String]()
        for (alias, name) in aliases { map[alias.lowercased()] = name }
        return map
    }()

    private static let paletteLabs: [(name: String, lab: LabValue)] = orderedPalette.map {
        ($0.name, lab(hex: $0.hex))
    }

    // MARK: - culori 常量（逐字照搬）

    private static let d65X = 0.3127 / 0.329
    private static let d65Y = 1.0
    private static let d65Z = (1.0 - 0.3127 - 0.329) / 0.329
    private static let e = 216.0 / 24389.0
    private static let k = 24389.0 / 27.0

    private static func f(_ value: Double) -> Double {
        value > e ? cbrt(value) : (k * value + 16) / 116
    }

    /// culori `convertRgbToLrgb` 的线性化。
    private static func linear(_ c: Double) -> Double {
        let magnitude = abs(c)
        if magnitude <= 0.04045 { return c / 12.92 }
        let sign: Double = c < 0 ? -1 : 1
        return sign * pow((magnitude + 0.055) / 1.055, 2.4)
    }

    // MARK: - 十六进制解析

    /// 兼容 culori `parseHex` 的 3/4/6/8 位写法（alpha 不参与差异计算）。
    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var text = hex
        if text.hasPrefix("#") { text.removeFirst() }
        let lower = text.lowercased()
        let digits = lower.unicodeScalars.compactMap { scalar -> Int? in
            guard let value = Int(String(scalar), radix: 16), value >= 0 else { return nil }
            return value
        }
        guard digits.count == lower.unicodeScalars.count else { return nil }
        func byte(_ index: Int) -> Double { Double(digits[index] * 17) / 255 }
        switch digits.count {
        case 3, 4:
            return (byte(0), byte(1), byte(2))
        case 6:
            return (Double(digits[0] * 16 + digits[1]) / 255,
                    Double(digits[2] * 16 + digits[3]) / 255,
                    Double(digits[4] * 16 + digits[5]) / 255)
        case 8:
            return (Double(digits[0] * 16 + digits[1]) / 255,
                    Double(digits[2] * 16 + digits[3]) / 255,
                    Double(digits[4] * 16 + digits[5]) / 255)
        default:
            return nil
        }
    }

    // MARK: - Lab / CIEDE2000

    static func lab(hex: String) -> LabValue {
        guard let value = rgb(hex) else { return LabValue(l: 0, a: 0, b: 0) }
        return lab(r: value.r, g: value.g, b: value.b)
    }

    static func lab(r: Double, g: Double, b: Double) -> LabValue {
        let rl = linear(r), gl = linear(g), bl = linear(b)
        let x = 0.4123907992659593 * rl + 0.357584339383878 * gl + 0.1804807884018343 * bl
        let y = 0.2126390058715102 * rl + 0.715168678767756 * gl + 0.0721923153607337 * bl
        let z = 0.0193308187155918 * rl + 0.119194779794626 * gl + 0.9505321522496607 * bl
        let f0 = f(x / d65X), f1 = f(y / d65Y), f2 = f(z / d65Z)
        var result = LabValue(l: 116 * f1 - 16, a: 500 * (f0 - f1), b: 200 * (f1 - f2))
        // culori 对消色 RGB 的浮点误差修正。
        if r == b && b == g {
            result.a = 0
            result.b = 0
        }
        return result
    }

    /// culori `differenceCiede2000()`（kL = kC = kH = 1）的逐行移植。
    static func ciede2000(labA: LabValue, labB: LabValue) -> Double {
        let lStd = labA.l, aStd = labA.a, bStd = labA.b
        let lSmp = labB.l, aSmp = labB.a, bSmp = labB.b

        let cStd = sqrt(aStd * aStd + bStd * bStd)
        let cSmp = sqrt(aSmp * aSmp + bSmp * bSmp)
        let cAvg = (cStd + cSmp) / 2

        let cAvg7 = pow(cAvg, 7)
        let g = 0.5 * (1 - sqrt(cAvg7 / (cAvg7 + pow(25.0, 7))))

        let apStd = aStd * (1 + g)
        let apSmp = aSmp * (1 + g)
        let cpStd = sqrt(apStd * apStd + bStd * bStd)
        let cpSmp = sqrt(apSmp * apSmp + bSmp * bSmp)

        var hpStd = abs(apStd) + abs(bStd) == 0 ? 0 : atan2(bStd, apStd)
        if hpStd < 0 { hpStd += 2 * Double.pi }
        var hpSmp = abs(apSmp) + abs(bSmp) == 0 ? 0 : atan2(bSmp, apSmp)
        if hpSmp < 0 { hpSmp += 2 * Double.pi }

        let dL = lSmp - lStd
        let dC = cpSmp - cpStd

        var dhp = cpStd * cpSmp == 0 ? 0 : hpSmp - hpStd
        if dhp > Double.pi { dhp -= 2 * Double.pi }
        if dhp < -Double.pi { dhp += 2 * Double.pi }
        let dH = 2 * sqrt(cpStd * cpSmp) * sin(dhp / 2)

        let lp = (lStd + lSmp) / 2
        let cp = (cpStd + cpSmp) / 2

        var hp: Double
        if cpStd * cpSmp == 0 {
            hp = hpStd + hpSmp
        } else {
            hp = (hpStd + hpSmp) / 2
            if abs(hpStd - hpSmp) > Double.pi { hp -= Double.pi }
            if hp < 0 { hp += 2 * Double.pi }
        }

        let lpm50 = pow(lp - 50, 2)
        let t = 1 - 0.17 * cos(hp - Double.pi / 6) + 0.24 * cos(2 * hp) +
            0.32 * cos(3 * hp + Double.pi / 30) - 0.2 * cos(4 * hp - (63 * Double.pi) / 180)

        let sl = 1 + (0.015 * lpm50) / sqrt(20 + lpm50)
        let sc = 1 + 0.045 * cp
        let sh = 1 + 0.015 * cp * t

        let deltaTheta = ((30 * Double.pi) / 180) *
            exp(-1 * pow(((180 / Double.pi) * hp - 275) / 25, 2))
        let cp7 = pow(cp, 7)
        let rc = 2 * sqrt(cp7 / (cp7 + pow(25.0, 7)))
        let rt = -1 * sin(2 * deltaTheta) * rc

        let term1 = pow(dL / (1 * sl), 2)
        let term2 = pow(dC / (1 * sc), 2)
        let term3 = pow(dH / (1 * sh), 2)
        let term4 = (((rt * dC) / (1 * sc)) * dH) / (1 * sh)
        return sqrt(term1 + term2 + term3 + term4)
    }

    static func ciede2000(_ hexA: String, _ hexB: String) -> Double {
        ciede2000(labA: lab(hex: hexA), labB: lab(hex: hexB))
    }

    // MARK: - 最近预设色

    /// 并列时保持 `orderedPalette` 声明顺序（对应 JS 稳定排序取首个）。
    static func nearest(hex: String) -> NearestColor {
        let value = rgb(hex)
        return nearest(r: value?.r ?? 0, g: value?.g ?? 0, b: value?.b ?? 0)
    }

    static func nearest(r: Double, g: Double, b: Double) -> NearestColor {
        let target = lab(r: r, g: g, b: b)
        var best = NearestColor(name: orderedPalette[0].name, d: Double.greatestFiniteMagnitude)
        for entry in paletteLabs {
            let d = ciede2000(labA: target, labB: entry.lab)
            if d < best.d { best = NearestColor(name: entry.name, d: d) }
        }
        return best
    }

    // MARK: - 色名归一与色值

    /// 与 JS `String.prototype.trim().replace(/\s+/g, "")` 等价：去掉首尾空白与内部所有空白。
    private static func squashWhitespace(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for scalar in trimmed.unicodeScalars where !isWhitespace(scalar) {
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x00A0, 0x1680,
             0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// 预设色名直接返回；否则先查同义词，再试 3/6 位 Hex 色值；都不行返回 nil。
    static func presetName(_ input: String) -> String? {
        let raw = squashWhitespace(input)
        guard !raw.isEmpty else { return nil }
        let trimmedSuffix = raw.hasSuffix("色") ? String(raw.dropLast()) : raw
        for key in [raw, raw + "色", trimmedSuffix] {
            if palette[key] != nil { return key }
            if let name = aliasIndex[String(key).lowercased()] { return name }
        }
        guard let value = rgb(raw) else { return nil }
        let near = nearest(r: value.r, g: value.g, b: value.b)
        return near.d <= 12 ? near.name : nil
    }

    /// 与 `colors.ts` 的 `color()` 一致：预设色强制取标准 Hex，自定义色必须为 6 位 Hex。
    static func color(name: String, hex: String? = nil) throws -> ColorValue {
        let preset = palette[name] != nil
        guard let value = preset ? palette[name] : hex else { throw ColorFailure.invalid }
        guard value.range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil else {
            throw ColorFailure.invalid
        }
        let near = nearest(hex: value)
        return ColorValue(colorName: name,
                          colorHex: value,
                          mappedPresetColor: near.d <= 22 ? near.name : nil)
    }

    static func group(_ color: ColorValue) -> String {
        let mapped = color.mappedPresetColor ?? ""
        guard !mapped.isEmpty else { return "custom:" + color.colorName }
        return groups[mapped] ?? mapped
    }

    static func status(_ a: ColorValue, _ b: ColorValue) -> String {
        let x = a.mappedPresetColor ?? ""
        let y = b.mappedPresetColor ?? ""
        if x.isEmpty || y.isEmpty {
            let same = x == y && (a.colorName == b.colorName || ciede2000(a.colorHex, b.colorHex) <= 12)
            return same ? MatchStatus.hit : MatchStatus.miss
        }
        if group(a) == group(b) { return MatchStatus.hit }
        let alternative = alternatives.contains { $0.contains(x) && $0.contains(y) }
        return alternative ? MatchStatus.alt : MatchStatus.miss
    }
}
