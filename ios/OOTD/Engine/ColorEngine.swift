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

    // MARK: - 单一颜色

    /// 可单独成色、又不能按单字拆开的词。
    private static let hueWords: [String] = {
        let names = orderedPalette.map(\.name) + aliases.keys + [
            "紫罗兰", "玫瑰", "薄荷", "橄榄", "青花", "黑加仑", "咖啡", "焦糖", "巧克力", "驼", "杏", "栗",
        ]
        // 灰绿是灰和绿两种合成，留给逐字拆分去数。
        let words = names.filter { !$0.hasPrefix("灰绿") }.map { $0.count > 1 && $0.hasSuffix("色") ? String($0.dropLast()) : $0 }
        return Set(words.filter { word in
            (word.count > 1 && word.unicodeScalars.allSatisfy { $0.value > 127 }) || ["驼", "杏", "栗"].contains(word)
        }).sorted { ($0.count, $0) > ($1.count, $1) }
    }()
    private static let hues = Set("黑白灰红黄蓝绿紫橙橘棕褐青粉米金银")
    private static let fixedPairs: Set<String> = ["粉红", "紫红", "橙红", "橘红", "棕红", "红棕", "棕褐", "灰褐", "青绿", "米黄", "蓝绿"]
    private static let clashes: Set<String> = ["红蓝", "红绿", "红黄", "红青", "黄蓝", "黄紫", "绿紫", "橙蓝", "橙绿", "橙紫", "金银"]
    /// 带黑白字的深浅说法，本身就是一种颜色。
    private static let shades = ["灰白": "浅灰色", "银白": "银色", "灰黑": "深灰色", "黑灰": "深灰色",
                                 "蓝黑": "藏青色", "棕黑": "深棕色", "黑棕": "深棕色"]

    /// 只修饰后面的颜色，不算一种颜色。
    private static let modifiers: Set<String> = ["紫罗兰", "玫瑰", "薄荷", "橄榄", "青花", "黑加仑"]

    /// 黑、白接这几个词是一种颜色，例如黑咖啡色、白金色、白银色。
    private static func isOneColor(_ a: String, _ b: String) -> Bool {
        (a.hasSuffix("黑") || a.hasSuffix("白")) && ["咖啡", "巧克力", "金"].contains(b) || a == "白" && b == "银"
    }

    /// 「蓝白」可能是一种极浅的蓝，也可能是蓝白两色。色值是带色调的浅色时按一种颜色算。
    /// `keepUnsure` 时，浅得或深得看不出是哪种情况的也算。
    private static func isTint(_ a: String, _ b: String, hex: String?, keepUnsure: Bool) -> Bool {
        guard let hex, rgb(hex) != nil else { return false }
        let value = lab(hex: hex), chroma = (value.a * value.a + value.b * value.b).squareRoot()
        for (tone, other) in [(a, b), (b, a)] where other.contains(where: "红黄蓝绿紫橙橘棕褐青粉".contains) && !other.contains("黑") && !other.contains("白") {
            if tone == "白", value.l >= 80, keepUnsure || chroma >= 2 { return true }
            if tone == "黑", value.l <= 25, keepUnsure { return true }
        }
        return false
    }

    private static func blends(_ a: Character, _ b: Character, patterned: Bool) -> Bool {
        let pair = String([a, b])
        if patterned { return fixedPairs.contains(pair) }
        guard !"黑白".contains(a), !"黑白".contains(b), a != b else { return false }
        let key = pair.replacingOccurrences(of: "橘", with: "橙")
        return !clashes.contains(key) && !clashes.contains(String(key.reversed()))
    }

    /// 多色名（黑白、红黑白三色、蓝白条纹、彩色……）收敛成排在最前的一种颜色，灰蓝、红棕这类单一颜色原样返回。
    /// 紧挨着的颜色最多算两种合成一种，出现第三种就只取第一种。色值与选中颜色差得远时换成该色参考值。
    /// 用户已存或手填的颜色传 `keepUnsure`，拿不准是几种颜色时保持原样。
    static func single(name: String, hex: String? = nil, keepUnsure: Bool = false) -> (name: String, hex: String?) {
        let text = squashWhitespace(name)
        guard !text.isEmpty, palette[text] == nil, aliasIndex[text.lowercased()] == nil else { return (name, hex) }
        func settle(_ found: String) -> (name: String, hex: String?) {
            let base = found.hasSuffix("色") ? String(found.dropLast()) : found
            let chosen = shades[base] ?? presetName(base) ?? base + "色"
            guard let standard = visionReferenceHex(chosen) else { return (chosen, hex) }
            guard let hex, rgb(hex) != nil, ciede2000(standard, hex) <= 30 else { return (chosen, standard) }
            return (chosen, hex)
        }
        if text.unicodeScalars.allSatisfy({ $0.value < 128 }) {
            guard !text.hasPrefix("#") else { return (name, hex) }
            let found = name.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }.compactMap(presetName)
            return found.count > 1 ? settle(found[0]) : (name, hex)
        }
        let pattern = "[三双两二四五多]色|[彩花杂混撞拼]色|拼接|相间|条纹|格纹|格子|格$|波点|圆点|印花|碎花|花纹|迷彩|豹纹|渐变|图案"
        let patterned = text.range(of: pattern, options: .regularExpression) != nil
        let plain = text.replacingOccurrences(of: pattern, with: "+", options: .regularExpression)

        var found = [String]()
        var units = [String]()  // 最后一个颜色由哪几种合成
        let bottom = text.contains("底")
        var joined = true      // 与前一个颜色紧挨着
        var separated = false  // 与前一个颜色之间有明确的分隔
        var rest = plain[...]
        while let first = rest.first {
            let word = hueWords.first(where: rest.hasPrefix) ?? (hues.contains(first) ? String(first) : nil)
            guard let word else {
                joined = false
                // 「花」只在「白底蓝花」里隔开两种颜色，「青花蓝」「金盏花黄」不隔。
                if first == "色" || "、,，/／;；|+&和与及配拼撞搭加上下内外里底身边字（）()-".contains(first) || (first == "花" && bottom) {
                    separated = true
                }
                rest = rest.dropFirst()
                continue
            }
            if let last = found.last, joined {
                let noun = !hues.contains(last.last!) && !(["驼", "杏", "卡其", "咖啡", "焦糖"].contains(last) && "黑白".contains(word))
                let whole = String((last + word).suffix(2))
                var merges = noun
                if !merges, !patterned {
                    merges = shades[last + word] != nil || isOneColor(last, word)
                    if !merges, found.count == 1, rest.prefix(while: { $0 != "色" }).count == word.count {
                        merges = isTint(last, word, hex: hex, keepUnsure: keepUnsure)
                    }
                }
                if !merges, word.count <= 2, last.count + word.count <= 4, !shades.keys.contains(whole) {
                    merges = blends(last.last!, word.first(where: hues.contains) ?? word.first!, patterned: patterned)
                }
                if units.count > 1 {
                    found[found.count - 1] = units[0]
                    found.append(word)
                    units = [word]
                } else if merges {
                    found[found.count - 1] = last + word
                    units = modifiers.contains(last) ? [last + word] : [last, word]
                } else {
                    found.append(word)
                    units = [word]
                }
            } else if found.isEmpty || separated {
                found.append(word)
                units = [word]
            }
            joined = true
            separated = false
            rest = rest.dropFirst(word.count)
        }
        if let first = found.first { return found.count > 1 || patterned || shades[first] != nil ? settle(first) : (name, hex) }
        guard patterned, let hex, rgb(hex) != nil else { return (name, hex) }
        let near = nearest(hex: hex).name
        return (near, palette[near])
    }
}
