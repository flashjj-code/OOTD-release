import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OOTD

// MARK: - OOTD V2.3 B10 真模型识别回归（附录 A 对答案规则）
//
//
// 运行方式（macOS / GitHub Actions；Windows 无 Xcode 不能直接跑）：
//   xcodebuild test -project FITD.xcodeproj -scheme FITD \
//     -only-testing:FITDTests/RealVisionRegressionTests \
//     -destination "platform=iOS Simulator,id=<UDID>"
//
// 环境变量：
//   FITD_VISION_API_KEY          （必填；为空时用例 XCTSkip("skip: no secret")，跳过不算通过）
//   FITD_REAL_VISION_KEY         （兼容规格 B10 里的旧名；上面那个为空时才读它）
//   FITD_REAL_VISION_PROVIDER    （默认 zhipu）
//   FITD_REAL_VISION_MODEL       （默认取 provider 预设；zhipu 预设为 glm-4v-flash）
//   FITD_REAL_VISION_BASE_URL    （默认取 provider 预设；provider 非预设时必须显式给 https 地址）
//   FITD_REAL_VISION_STRICT      （默认 1：任一发版门槛不达标或超预算 → 测试失败；0：只出报告不判红）
//   FITD_REAL_VISION_COMMIT      （可选：CI 传 github.sha，写入报告并供校验「指定提交实际执行」；默认 local）
//   FITD_REAL_VISION_CONCURRENCY （默认 3；夹在 2...3 路）
//   FITD_REAL_VISION_REPORT_DIR  （默认 $TMPDIR/real-vision-report/；CI 设为 workspace 下目录供 artifact）
//   FITD_REAL_VISION_FIXTURES_DIR（可选：指定 RealVisionFixtures 目录，默认按 #filePath / Bundle 定位）
//
// 夹具：ios/FITDTests/RealVisionFixtures/（wardrobe 40 + inspiration 20 + group 6 + similar 6 = 72 张 JPEG，
// 见该目录 expected.md 与 README.md；不含清单.md 原文、本机路径与内部名字）。
//
// 判定与门槛（B10 / 附录 A / 第 8 节发版清单 —— 严格总结果同时要求以下五项，缺一不可）：
//   - ① 分类正确率：72 张图各 1 项 classify（wardrobe/similar→item，inspiration→look，group→multi），须 ≥ 95% 向上取整 = 69/72。
//   - ② 相似组配对（与分类率分开计，同为发版门槛）：similar/ 3 组 A/B 用 recognizeSingle 的模型输出
//     经 SimilaritySubject → SimilarityEngine.isSimilar，须同组 3/3 命中，且 3 组两两跨组 12 对 0 误配（同组/跨组分开计数）。
//   - ③ 时限与调用预算：整轮 ≤25 分钟（1500s）且含重试总调用 ≤150 次（规格 750/附录 A）；逐次调用前后检查，
//     每次请求 timeout 取「剩余预算」（按剩余秒数建独立 URLSession，在途请求不得超总 1500s），超限即停止后续调用。
//   - ④ 夹具完整：72 张夹具缺一即失败（夹具缺失不受 strict 豁免）。
//   - ⑤ 运行完整性：进度报告/状态写入失败即中止（不静默继续）并判失败；失败次数记入报告 `progressWriteFailures`。
//   - 总 gate = ① && ② && ③ && ④ && ⑤。strict=1（默认）且总 gate 未过 → 写报告/状态后 XCTFail（xcodebuild 非零退出）；
//     strict=0 → 只出报告、不判红（报告仍分别记录 ① / ② / ③ / ④ / ⑤ 各自结论与总 gate 结论）。
//   - 层命中 / 色系 / 季节 / 槽位与件数 / bbox / delete_01 outer 只进报告，不拦发版。
//   - 报告：FITD_REAL_VISION_REPORT_DIR 下 real-vision-report.json / .md（白名单脱敏字段：相对夹具路径、枚举/布尔/计数、脱敏短备注；
//     不含本机路径、用户目录、密钥、原始日志、xcresult 或模型原文）；另有 real-vision-status.json 记录 running/completed/skipped/
//     misconfigured/failed 状态（仅本地校验用，不上传 artifact）。运行中增量写部分报告（partial=true），超时/中断可留证；
//     报告/状态显式编码全部字段（可空写 null），schemaVersion=3，供 verify/scan 严格拒绝 null/缺字段/未知字段/类型错。
//   - 调用：每张最多 1 次 classify + 1 次对应识别（72+72=144 次），单次失败重试 1 次（重试也计入 150 次上限），并发 2–3 路
//     （CloudVisionClient 把失败静默回落成 unknown/nil，因此 classify 首次为 unknown、识别首次为 nil 时重试 1 次）。
//   - 安全：仅允许获批 provider 的预设 https 端点（RealVisionEndpoints，整串校验；model/provider/commit 逐字符整串校验，
//     拒绝空白/换行/前后缀/注入）；CloudVisionClient 自带 NoRedirectDelegate 拒绝 3xx 且校验 response.url == 请求 URL，
//     密钥只随初始请求发送，不跟随重定向到其它 host；密钥只从环境变量读取，不写入报告/日志。

// MARK: - 报告模型（JSON + Markdown）

struct RealVisionReport: Codable {
    var schemaVersion: Int
    var generatedAt: String
    /// FITD_REAL_VISION_COMMIT（CI 传 github.sha；本地默认 local）——用于核对「指定提交实际执行」。
    var commit: String
    var provider: String
    var model: String
    /// 只记来源（env / preset），不写完整地址，避免公开仓 artifact 暴露内网域名。
    var baseURLSource: String
    var strict: Bool
    /// true = 运行中的增量部分报告；false = 最终完整报告。上传/发版校验要求 partial == false。
    var partial: Bool
    var threshold: Int
    var totalJudged: Int
    var passedJudged: Int
    var accuracy: Double
    /// 门槛 ①：分类正确率 ≥ 门槛（与相似组、预算各自独立记录）。
    var classificationGatePassed: Bool
    /// 门槛 ②：相似组 3/3 同组命中且跨组 0 误配（与分类率分开计，但同为发版门槛）。
    var similarGatePassed: Bool
    var withinBudget: Bool
    /// 总发版门槛 = ① classificationGatePassed && ② similarGatePassed && ③ withinBudget && ④ 夹具完整（见 RealVisionGate）。
    var releaseGatePassed: Bool
    var budgetSeconds: Int
    /// 含重试的总调用上限（规格 750/附录 A：约 150 次以内）。
    var callBudget: Int
    var durationSeconds: Double
    var apiCalls: Int
    /// 预算/中止原因："time"（25 分钟时限）/ "calls"（150 次调用上限）/ "progress-write"（进度写入失败中止）/ nil。
    var budgetStopReason: String?
    var concurrency: Int
    /// 运行中进度报告/状态写入失败次数；>0 即中止并判失败（不得静默继续）。
    var progressWriteFailures: Int
    var gateReasons: [String]
    var similar: RealVisionSimilarityReport
    var items: [RealVisionItemReport]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, commit, provider, model, baseURLSource, strict, partial, threshold,
             totalJudged, passedJudged, accuracy, classificationGatePassed, similarGatePassed, withinBudget,
             releaseGatePassed, budgetSeconds, callBudget, durationSeconds, apiCalls, budgetStopReason,
             concurrency, progressWriteFailures, gateReasons, similar, items
    }

    /// 显式编码全部字段（可空字段写 null 而非省略），供 verify/scan 严格校验「缺字段 = 失败」。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(generatedAt, forKey: .generatedAt)
        try c.encode(commit, forKey: .commit)
        try c.encode(provider, forKey: .provider)
        try c.encode(model, forKey: .model)
        try c.encode(baseURLSource, forKey: .baseURLSource)
        try c.encode(strict, forKey: .strict)
        try c.encode(partial, forKey: .partial)
        try c.encode(threshold, forKey: .threshold)
        try c.encode(totalJudged, forKey: .totalJudged)
        try c.encode(passedJudged, forKey: .passedJudged)
        try c.encode(accuracy, forKey: .accuracy)
        try c.encode(classificationGatePassed, forKey: .classificationGatePassed)
        try c.encode(similarGatePassed, forKey: .similarGatePassed)
        try c.encode(withinBudget, forKey: .withinBudget)
        try c.encode(releaseGatePassed, forKey: .releaseGatePassed)
        try c.encode(budgetSeconds, forKey: .budgetSeconds)
        try c.encode(callBudget, forKey: .callBudget)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(apiCalls, forKey: .apiCalls)
        if let budgetStopReason { try c.encode(budgetStopReason, forKey: .budgetStopReason) } else { try c.encodeNil(forKey: .budgetStopReason) }
        try c.encode(concurrency, forKey: .concurrency)
        try c.encode(progressWriteFailures, forKey: .progressWriteFailures)
        try c.encode(gateReasons, forKey: .gateReasons)
        try c.encode(similar, forKey: .similar)
        try c.encode(items, forKey: .items)
    }
}

struct RealVisionItemReport: Codable {
    var file: String
    var folder: String
    var expected: String
    var actual: String
    var pass: Bool
    var reasons: [String]
    /// 只进报告的观察项（指标未命中的细节、重试、delete_01 outer 等），不参与 pass。
    var notes: [String]
    var classifyAttempts: Int
    var recognizeAttempts: Int
    var expectedLayers: [String]
    var expectedColor: String?
    var expectedSeason: String?
    var expectedCount: Int?
    var actualCount: Int?
    var layerHit: Bool?
    var layerMatched: Int?
    var layerTotal: Int?
    var colorHit: Bool?
    var seasonHit: Bool?
    var countHit: Bool?
    var bboxValid: Bool?
    var outerHit: Bool?

    private enum CodingKeys: String, CodingKey {
        case file, folder, expected, actual, pass, reasons, notes, classifyAttempts, recognizeAttempts,
             expectedLayers, expectedColor, expectedSeason, expectedCount, actualCount,
             layerHit, layerMatched, layerTotal, colorHit, seasonHit, countHit, bboxValid, outerHit
    }

    /// 显式编码全部字段（可空指标写 null），字段集恒定，供 verify/scan 拒绝缺字段/未知字段。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(file, forKey: .file)
        try c.encode(folder, forKey: .folder)
        try c.encode(expected, forKey: .expected)
        try c.encode(actual, forKey: .actual)
        try c.encode(pass, forKey: .pass)
        try c.encode(reasons, forKey: .reasons)
        try c.encode(notes, forKey: .notes)
        try c.encode(classifyAttempts, forKey: .classifyAttempts)
        try c.encode(recognizeAttempts, forKey: .recognizeAttempts)
        try c.encode(expectedLayers, forKey: .expectedLayers)
        try encodeOptional(expectedColor, .expectedColor, &c)
        try encodeOptional(expectedSeason, .expectedSeason, &c)
        try encodeOptional(expectedCount, .expectedCount, &c)
        try encodeOptional(actualCount, .actualCount, &c)
        try encodeOptional(layerHit, .layerHit, &c)
        try encodeOptional(layerMatched, .layerMatched, &c)
        try encodeOptional(layerTotal, .layerTotal, &c)
        try encodeOptional(colorHit, .colorHit, &c)
        try encodeOptional(seasonHit, .seasonHit, &c)
        try encodeOptional(countHit, .countHit, &c)
        try encodeOptional(bboxValid, .bboxValid, &c)
        try encodeOptional(outerHit, .outerHit, &c)
    }

    private func encodeOptional<T: Encodable>(_ value: T?, _ key: CodingKeys, _ c: inout KeyedEncodingContainer<CodingKeys>) throws {
        if let value { try c.encode(value, forKey: key) } else { try c.encodeNil(forKey: key) }
    }
}

struct RealVisionSimilarityGroup: Codable {
    var group: String
    var a: String
    var b: String
    var aRecognized: Bool
    var bRecognized: Bool
    var similar: Bool
}

struct RealVisionSimilarityPair: Codable {
    var a: String
    var b: String
    var aRecognized: Bool
    var bRecognized: Bool
    var similar: Bool
    var falseMatch: Bool
    var indeterminate: Bool
}

struct RealVisionSimilarityReport: Codable {
    var totalGroups: Int
    var matchedGroups: Int
    var crossGroupPairs: Int
    var crossGroupFalseMatches: Int
    var passed: Bool
    /// true：与分类率同为发版门槛（规格 B10 / 附录 A / 发版清单）；strict=1 时不达标测试失败，strict=0 只出报告。
    var blocking: Bool
    var releaseGateNote: String
    var groups: [RealVisionSimilarityGroup]
    var crossPairs: [RealVisionSimilarityPair]
}

/// 本地状态文件（real-vision-status.json，不随 artifact 上传）：把 skip / 缺配置 / 运行中 / 完成 / 失败 与通过区分开，
/// 供 workflow 验证步骤判定「缺配置、缺报告、被跳过（skip）均失败」。
struct RealVisionStatus: Codable {
    var schemaVersion: Int
    /// "running" | "completed" | "skipped" | "misconfigured" | "failed"
    var status: String
    var reason: String?
    var commit: String
    var strict: Bool
    var partial: Bool
    var releaseGatePassed: Bool
    var classificationGatePassed: Bool
    var similarGatePassed: Bool
    var withinBudget: Bool
    var passedJudged: Int
    var totalJudged: Int
    var apiCalls: Int
    var durationSeconds: Double
    var generatedAt: String

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, status, reason, commit, strict, partial, releaseGatePassed, classificationGatePassed,
             similarGatePassed, withinBudget, passedJudged, totalJudged, apiCalls, durationSeconds, generatedAt
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(status, forKey: .status)
        if let reason { try c.encode(reason, forKey: .reason) } else { try c.encodeNil(forKey: .reason) }
        try c.encode(commit, forKey: .commit)
        try c.encode(strict, forKey: .strict)
        try c.encode(partial, forKey: .partial)
        try c.encode(releaseGatePassed, forKey: .releaseGatePassed)
        try c.encode(classificationGatePassed, forKey: .classificationGatePassed)
        try c.encode(similarGatePassed, forKey: .similarGatePassed)
        try c.encode(withinBudget, forKey: .withinBudget)
        try c.encode(passedJudged, forKey: .passedJudged)
        try c.encode(totalJudged, forKey: .totalJudged)
        try c.encode(apiCalls, forKey: .apiCalls)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(generatedAt, forKey: .generatedAt)
    }

    static func simple(status: String, reason: String, commit: String, strict: Bool, totalJudged: Int = 0) -> RealVisionStatus {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return RealVisionStatus(schemaVersion: 1, status: status, reason: reason, commit: commit, strict: strict,
                                partial: false, releaseGatePassed: false, classificationGatePassed: false,
                                similarGatePassed: false, withinBudget: false, passedJudged: 0,
                                totalJudged: totalJudged, apiCalls: 0, durationSeconds: 0,
                                generatedAt: formatter.string(from: Date()))
    }

    static func from(report: RealVisionReport, status: String, reason: String? = nil) -> RealVisionStatus {
        RealVisionStatus(schemaVersion: 1, status: status, reason: reason, commit: report.commit,
                         strict: report.strict, partial: report.partial,
                         releaseGatePassed: report.releaseGatePassed,
                         classificationGatePassed: report.classificationGatePassed,
                         similarGatePassed: report.similarGatePassed,
                         withinBudget: report.withinBudget,
                         passedJudged: report.passedJudged, totalJudged: report.totalJudged,
                         apiCalls: report.apiCalls, durationSeconds: report.durationSeconds,
                         generatedAt: report.generatedAt)
    }
}

/// 获批端点白名单（与 workflow guard 同步；只允许 provider 对应预设端点，不支持自定义/内网/明文地址）。
enum RealVisionEndpoints {
    static let approved: [String: String] = [
        "zhipu": "https://open.bigmodel.cn/api/paas/v4",
        "dashscope": "https://dashscope.aliyuncs.com/compatible-mode/v1",
        "ark": "https://ark.cn-beijing.volces.com/api/v3",
    ]

    /// 整串校验：只允许可打印 ASCII、无空白/换行/控制字符；最多允许 1 个末尾 `/`（其余字符必须与预设完全一致）。
    static func normalize(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 128 else { return nil }
        guard raw.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else { return nil }
        var text = raw
        if text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, !text.hasSuffix("/") else { return nil }
        return text
    }

    /// provider 必须在获批名单内（整串精确匹配）；override 为空用预设，非空须整串校验后与预设完全一致才获批。
    static func approvedBaseURL(for provider: String, override: String?) -> String? {
        guard let preset = approved[provider] else { return nil }
        let candidate: String
        if let override {
            guard let normalized = normalize(override) else { return nil }
            candidate = normalized
        } else {
            candidate = preset
        }
        return candidate == preset ? preset : nil
    }
}

/// 报告/备注中的模型派生文本统一脱敏：去控制字符与换行、折叠空白、限长；不保存模型原始响应。
enum RealVisionSanitize {
    static func text(_ raw: String, maxLength: Int = 80) -> String {
        var scalars: [Character] = []
        scalars.reserveCapacity(raw.count)
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let isControl = CharacterSet.controlCharacters.contains(scalar)
            let isLineBreak = scalar.value == 0x2028 || scalar.value == 0x2029
            if isControl || isLineBreak || scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                if !lastWasSpace { scalars.append(" "); lastWasSpace = true }
            } else {
                scalars.append(Character(scalar))
                lastWasSpace = false
            }
        }
        let collapsed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }

    /// 整串白名单：逐 Unicode 标量校验（不做 trim、不用可能放过尾部换行的正则），
    /// 拒绝空串、>64 字符、空白/换行/控制字符、非 ASCII、注入前后缀；首字符必须为字母数字，其余只允许字母数字与 `._:/-`。
    static func isSafeModelName(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 64 else { return false }
        func isAlnum(_ scalar: Unicode.Scalar) -> Bool {
            (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 65 && scalar.value <= 90) ||
            (scalar.value >= 97 && scalar.value <= 122)
        }
        let allowedPunctuation: Set<Unicode.Scalar> = [".", "_", ":", "/", "-"]
        guard isAlnum(scalars[0]) else { return false }
        return scalars.dropFirst().allSatisfy { isAlnum($0) || allowedPunctuation.contains($0) }
    }

    /// 整串校验：`local` 或 7–40 位小写十六进制（逐标量校验，拒绝换行/空白/额外字符）。
    static func isSafeCommit(_ value: String) -> Bool {
        if value == "local" { return true }
        let scalars = Array(value.unicodeScalars)
        guard scalars.count >= 7, scalars.count <= 40 else { return false }
        return scalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102) }
    }
}

// MARK: - 期望表（expected.md）与夹具定位

struct RealVisionExpectedRow: Equatable, Sendable {
    /// `wardrobe/外套_冬_黑_01.jpg`（relative path）
    var file: String
    var folder: String
    var name: String
    /// `item` / `look` / `multi`（判定项的期望 classify）
    var expectedKind: String
    /// 每个期望层组 = 允许的层集合（如 `["mid", "inner"]`；鞋包配饰 = ["shoes","bag","accessory"]）。
    /// wardrobe/similar 为 1 组；inspiration/group 与参考单品一一对应。
    var layerGroups: [[String]]
    /// 文件名色（原始标签，如 黑 / 米白 / 薄荷绿 / 牛仔蓝），`nil` 表示不适用（group）。
    var color: String?
    /// 文件名季节（夏 / 春秋 / 冬），`nil` 表示不适用（group）。
    var season: String?
    /// wardrobe/similar = 1；inspiration = 参考单品件数；group = 3。
    var count: Int?
    /// `wardrobe/xxx.jpg` / `similar/xxx.jpg`；wardrobe/similar 为空。
    var references: [String]
}

struct RealVisionError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

enum RealVisionFixtures {
    static let folderCounts: [String: Int] = ["wardrobe": 40, "inspiration": 20, "group": 6, "similar": 6]
    static let kindByFolder: [String: String] = ["wardrobe": "item", "inspiration": "look", "group": "multi", "similar": "item"]
    static let totalRows = 72

    /// 定位 RealVisionFixtures 目录：显式环境变量 → #filePath 同级 → Bundle 资源。
    static func locateRoot() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["FITD_REAL_VISION_FIXTURES_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        let sourceDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        candidates.append(sourceDir.appendingPathComponent("RealVisionFixtures", isDirectory: true))
        if let resourceURL = Bundle(for: RealVisionRegressionTests.self).resourceURL {
            candidates.append(resourceURL.appendingPathComponent("RealVisionFixtures", isDirectory: true))
            candidates.append(resourceURL)
        }
        for dir in candidates where fm.fileExists(atPath: dir.appendingPathComponent("expected.md").path) {
            return dir
        }
        return nil
    }

    /// 图片文件：优先 `文件夹/文件名`（源码目录 / 保留子目录的 Bundle）；回退到扁平 Bundle 资源。
    static func imageURL(root: URL, row: RealVisionExpectedRow) -> URL? {
        let fm = FileManager.default
        let direct = root.appendingPathComponent(row.file)
        if fm.fileExists(atPath: direct.path) { return direct }
        let flat = root.appendingPathComponent(row.name)
        if fm.fileExists(atPath: flat.path) { return flat }
        return nil
    }

    /// 解析 expected.md 的 7 列表格（只读 `expected.md`，不读清单.md 原文）。
    static func parseExpectedMarkdown(_ markdown: String) throws -> [RealVisionExpectedRow] {
        var rows: [RealVisionExpectedRow] = []
        var sawHeader = false
        for (offset, rawLine) in markdown.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("|"), line.hasSuffix("|") else { continue }
            var cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            if cells.first == "" { cells.removeFirst() }
            if cells.last == "" { cells.removeLast() }
            if cells.count == 7, cells[0] == "文件" {
                sawHeader = true
                continue
            }
            if !cells.isEmpty, cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0 == "-" || $0 == ":" } }) {
                continue
            }
            let lineNumber = offset + 1
            guard cells.count == 7 else {
                throw RealVisionError("expected.md 第 \(lineNumber) 行不是 7 列：\(line)")
            }
            let fileCell = cells[0]
            let parts = fileCell.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                throw RealVisionError("expected.md 第 \(lineNumber) 行文件列缺少 文件夹/文件名：\(fileCell)")
            }
            let folder = String(parts[0])
            let name = String(parts[1])
            guard let expectedKind = kindByFolder[folder] else {
                throw RealVisionError("expected.md 第 \(lineNumber) 行未知文件夹：\(fileCell)")
            }
            guard cells[1] == expectedKind else {
                throw RealVisionError("expected.md \(fileCell) 期望类别 \(cells[1]) 与文件夹 \(folder) 不符（应为 \(expectedKind)）")
            }
            let layerGroups: [[String]] = cells[2].split(separator: "、").map { token in
                token.split(whereSeparator: { $0 == "/" || $0 == "|" }).map(String.init)
            }.filter { !$0.isEmpty }
            guard !layerGroups.isEmpty else {
                throw RealVisionError("expected.md \(fileCell) 缺少期望层")
            }
            for group in layerGroups {
                guard !group.isEmpty else { throw RealVisionError("expected.md \(fileCell) 含空的期望层组") }
                for layer in group where !EngineLayers.all.contains(layer) {
                    throw RealVisionError("expected.md \(fileCell) 含非法层：\(layer)")
                }
            }
            let color = (cells[3].isEmpty || cells[3] == "—") ? nil : cells[3]
            let season = (cells[4].isEmpty || cells[4] == "—") ? nil : cells[4]
            guard let count = Int(cells[5]) else {
                throw RealVisionError("expected.md \(fileCell) 件数不是整数：\(cells[5])")
            }
            let references: [String] = (cells[6].isEmpty || cells[6] == "—") ? [] : cells[6]
                .split(separator: "、")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if folder == "inspiration" || folder == "group" {
                guard !references.isEmpty else {
                    throw RealVisionError("expected.md \(fileCell) 缺少参考单品")
                }
                guard references.count == layerGroups.count else {
                    throw RealVisionError("expected.md \(fileCell) 参考单品 \(references.count) 个与期望层组 \(layerGroups.count) 个不对齐")
                }
            } else {
                guard layerGroups.count == 1 else {
                    throw RealVisionError("expected.md \(fileCell) 单件应有 1 个期望层组，实际 \(layerGroups.count) 个")
                }
                guard references.isEmpty else {
                    throw RealVisionError("expected.md \(fileCell) 单件不应有参考单品")
                }
            }
            rows.append(RealVisionExpectedRow(file: fileCell,
                                             folder: folder,
                                             name: name,
                                             expectedKind: expectedKind,
                                             layerGroups: layerGroups,
                                             color: color,
                                             season: season,
                                             count: count,
                                             references: references))
        }
        guard sawHeader else { throw RealVisionError("expected.md 缺少表头「| 文件 | 期望类别 | ... |」") }
        guard rows.count == totalRows else {
            throw RealVisionError("expected.md 应有 \(totalRows) 行判定项，实际 \(rows.count) 行")
        }
        for (folder, expected) in folderCounts {
            let actual = rows.filter { $0.folder == folder }.count
            guard actual == expected else {
                throw RealVisionError("expected.md \(folder) 应有 \(expected) 行，实际 \(actual) 行")
            }
        }
        let files = Set(rows.map(\.file))
        guard files.count == rows.count else {
            throw RealVisionError("expected.md 存在重复文件（唯一 \(files.count) / 总 \(rows.count)）")
        }
        for row in rows {
            for ref in row.references where !files.contains(ref) {
                throw RealVisionError("expected.md \(row.file) 的参考单品 \(ref) 不在 72 张夹具内")
            }
        }
        return rows
    }
}

// MARK: - 附录 A：颜色 / 季节 / 层覆盖 / bbox 规则（只进报告）

enum RealVisionColorRule {
    /// 附录 A「文件名色 → 允许的最近预设」；`/` 分隔多个允许值。
    static let allowedNearest: [String: [String]] = [
        "黑": ["黑色"],
        "白": ["白色", "米白色"],
        "米白": ["米白色", "米色"],
        "米": ["米白色", "米色"],
        "灰": ["深灰色", "浅灰色", "银色"],
        "卡其": ["卡其色", "驼色"],
        "驼": ["卡其色", "驼色"],
        "棕": ["深棕色", "驼色"],
        "蓝": ["牛仔蓝", "浅蓝色", "藏青色"],
        "牛仔蓝": ["牛仔蓝", "浅蓝色", "藏青色"],
        "军绿": ["军绿色"],
        "绿": ["军绿色"],
        "酒红": ["酒红色"],
        "红": ["酒红色"],
    ]

    /// 附录 A：粉、薄荷绿、黄允许自定义色名含「粉」「薄荷」「黄」。
    static let customSubstrings: [String: String] = ["粉": "粉", "薄荷绿": "薄荷", "黄": "黄"]

    /// 期望色按 ColorEngine 归一，与模型输出的最近预设色比较：相等或 ColorEngine.groups 同组即通过；
    /// 另按附录 A 的允许表兜底（如 卡其色 允许 驼色、蓝色允许 藏青色）。只进报告。
    static func match(expectedRaw: String,
                      modelColorName: String,
                      modelColorHex: String) -> (pass: Bool, detail: String) {
        let safeName = RealVisionSanitize.text(modelColorName, maxLength: 40)
        let nearest = ColorEngine.nearest(hex: modelColorHex).name
        if let needle = customSubstrings[expectedRaw] {
            let hit = modelColorName.contains(needle)
            return (hit, "期望 \(expectedRaw)（自定义色名含「\(needle)」），实际 \(safeName)(\(modelColorHex))")
        }
        let normalizedExpected = ColorEngine.presetName(expectedRaw) ?? expectedRaw
        let allowed = allowedNearest[expectedRaw] ?? [normalizedExpected]
        let presetName = ColorEngine.presetName(modelColorName) ?? modelColorName
        var hit = allowed.contains(nearest) || allowed.contains(presetName)
        if !hit {
            hit = nearest == normalizedExpected || presetName == normalizedExpected
        }
        if !hit,
           let expectedGroup = ColorEngine.groups[normalizedExpected],
           let nearestGroup = ColorEngine.groups[nearest],
           expectedGroup == nearestGroup {
            hit = true
        }
        if !hit,
           let expectedGroup = ColorEngine.groups[normalizedExpected],
           let nameGroup = ColorEngine.groups[presetName],
           expectedGroup == nameGroup {
            hit = true
        }
        let detail = "期望 \(expectedRaw)→\(normalizedExpected)（允许最近预设 \(allowed.joined(separator: "/"))），" +
            "实际 \(safeName)(\(modelColorHex)) 最近预设=\(nearest)"
        return (hit, detail)
    }
}

enum RealVisionSeason {
    /// 附录 A：inspiration 季节来自文件名；识别契约 season 为 summer / winter / spring_autumn。
    static func apiCode(for raw: String) -> String? {
        switch raw {
        case "夏": return "summer"
        case "冬": return "winter"
        case "春秋": return "spring_autumn"
        default: return nil
        }
    }
}

enum RealVisionMetrics {
    /// bbox 合法性（与 sanitizePieces 的 cleanBBox 同口径）：4 个有限数，左上角在 [0,1)，宽高在 (0,1]，右下角不越界。
    static func validBBox(_ box: [Double]) -> Bool {
        guard box.count == 4 else { return false }
        let x = box[0], y = box[1], width = box[2], height = box[3]
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return false }
        guard x >= 0, x < 1, y >= 0, y < 1, width > 0, width <= 1, height > 0, height <= 1 else { return false }
        return x + width <= 1.000_001 && y + height <= 1.000_001
    }

    /// 每个期望层组是否被某个识别件/槽位的层集合覆盖。
    static func coverage(groups: [[String]], actual: [[String]]) -> (matched: Int, total: Int, misses: [String]) {
        var matched = 0
        var misses: [String] = []
        for (index, group) in groups.enumerated() {
            let hit = actual.contains { layers in !Set(layers).isDisjoint(with: Set(group)) }
            if hit {
                matched += 1
            } else {
                misses.append("第 \(index + 1) 项[\(group.joined(separator: "/"))]")
            }
        }
        return (matched, groups.count, misses)
    }

    static func validBaseURLHost(_ baseURL: String) -> String? {
        var text = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty,
              let url = URL(string: text),
              let host = url.host, !host.isEmpty,
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return host
    }
}

// MARK: - 单张样本调用（真 CloudVisionClient，并发下执行）

/// 预算检查决策：每次模型调用前调用 `beginCall`；调用后 `endCall`；`remaining` 用于把本次请求 timeout 设为剩余预算。
enum RealVisionCallDecision: Equatable, Sendable {
    case allowed
    case timeLimitReached
    case callLimitReached
    /// 因运行完整性（如进度/状态写入失败）被中止，携带中止原因。
    case aborted(String)
}

/// 线程安全（actor）的调用/时限预算：逐次调用前检查 elapsed 与 calls，调用后再检查 elapsed；支持外部中止。
/// 规格 750/附录 A：整轮 ≤25 分钟、含重试总调用约 ≤150 次；重试只 1 次且同样占用调用额度；超限即拒绝后续调用并记录原因。
actor RealVisionBudget {
    let startedAt: Date
    let timeLimit: TimeInterval
    let maxCalls: Int
    private(set) var callsUsed = 0
    /// "time" | "calls" | "progress-write" | nil
    private(set) var stopReason: String?

    init(startedAt: Date, timeLimit: TimeInterval, maxCalls: Int) {
        self.startedAt = startedAt
        self.timeLimit = timeLimit
        self.maxCalls = maxCalls
    }

    func beginCall(now: Date) -> RealVisionCallDecision {
        if let reason = stopReason {
            switch reason {
            case "time": return .timeLimitReached
            case "calls": return .callLimitReached
            default: return .aborted(reason)
            }
        }
        if now.timeIntervalSince(startedAt) >= timeLimit {
            stopReason = "time"
            return .timeLimitReached
        }
        if callsUsed >= maxCalls {
            stopReason = "calls"
            return .callLimitReached
        }
        callsUsed += 1
        return .allowed
    }

    func endCall(now: Date) {
        if stopReason == nil && now.timeIntervalSince(startedAt) >= timeLimit {
            stopReason = "time"
        }
    }

    /// 当前剩余预算秒数；已被停止或超出时限时为 0。请求 timeout 必须取该剩余值（不得用固定值）。
    func remaining(now: Date) -> TimeInterval {
        guard stopReason == nil else { return 0 }
        return max(0, timeLimit - now.timeIntervalSince(startedAt))
    }

    /// 因非预算原因（如进度报告写入失败）中止后续调用。
    func abort(reason: String) {
        if stopReason == nil { stopReason = reason }
    }

    func snapshot() -> (callsUsed: Int, stopReason: String?) {
        (callsUsed, stopReason)
    }
}

/// 拒绝 3xx：任何重定向都视为失败，密钥不会跟随重定向到其它 host。
private final class RealVisionNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 单次请求的客户端 + 清理闭包（用完立即 invalidate，避免按请求建 session 泄漏）。
struct RealVisionAttemptClient: Sendable {
    let client: CloudVisionClient
    let finish: @Sendable () -> Void
}

enum RealVisionAttemptClients {
    /// 每次请求按「剩余预算」建独立 URLSession：request/resource timeout 均取剩余秒数（下限 0.05s），
    /// 在途请求不得超过总 1500s/25 分钟；拒绝重定向；调用后立即 finishTasksAndInvalidate。
    static func make(config: VisionConfig, timeout: TimeInterval) -> RealVisionAttemptClient {
        let effectiveTimeout = max(0.05, timeout)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = effectiveTimeout
        configuration.timeoutIntervalForResource = effectiveTimeout
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration,
                                 delegate: RealVisionNoRedirectDelegate(),
                                 delegateQueue: nil)
        return RealVisionAttemptClient(client: CloudVisionClient(config: config, session: session)) {
            session.finishTasksAndInvalidate()
        }
    }
}

struct RealVisionSampleOutcome: Sendable {
    var actualKind: String
    var classifyAttempts: Int
    var recognizeAttempts: Int
    var garment: RecognizedGarment?
    var look: RecognizedLook?
    var pieces: [RecognizedPiece]?
    var budgetStopped: Bool
    /// "time" | "calls" | nil
    var budgetStopReason: String?
    var fixtureMissing: Bool
}

enum RealVisionRunner {
    typealias ClientFactory = @Sendable (TimeInterval) -> RealVisionAttemptClient

    /// 对一张图：最多 2 次 classify（首次 unknown/失败重试 1 次）+ 最多 2 次对应识别（首次 nil 重试 1 次）。
    /// 每次调用前 `budget.beginCall(now:)` 检查时限/次数，再取 `budget.remaining(now:)` 作为本次请求 timeout；
    /// 调用后 `budget.endCall(now:)` 再检查时限；重试同样计入调用次数。在途请求 timeout ≤ 剩余预算。
    /// 全部经真实 `CloudVisionClient`（同一套提示词与 sanitize*），不用 Fake。
    static func runSample(row: RealVisionExpectedRow,
                          root: URL,
                          clientFactory: ClientFactory,
                          budget: RealVisionBudget) async -> RealVisionSampleOutcome {
        guard let url = RealVisionFixtures.imageURL(root: root, row: row),
              let data = try? Data(contentsOf: url),
              !data.isEmpty else {
            return RealVisionSampleOutcome(actualKind: "missing-fixture",
                                           classifyAttempts: 0,
                                           recognizeAttempts: 0,
                                           garment: nil,
                                           look: nil,
                                           pieces: nil,
                                           budgetStopped: false,
                                           budgetStopReason: nil,
                                           fixtureMissing: true)
        }

        var budgetStopped = false
        var stopReason: String?

        func markBudgetStop(_ decision: RealVisionCallDecision) -> Bool {
            switch decision {
            case .allowed:
                return false
            case .timeLimitReached:
                budgetStopped = true
                stopReason = "time"
                return true
            case .callLimitReached:
                budgetStopped = true
                stopReason = "calls"
                return true
            case .aborted(let reason):
                budgetStopped = true
                stopReason = reason
                return true
            }
        }

        /// 每次尝试前：检查预算并用剩余预算秒数创建本次请求的客户端（timeout = 剩余预算）。
        func beginAttempt() async -> RealVisionAttemptClient? {
            let decision = await budget.beginCall(now: Date())
            if markBudgetStop(decision) { return nil }
            let remaining = await budget.remaining(now: Date())
            guard remaining > 0 else {
                budgetStopped = true
                stopReason = "time"
                return nil
            }
            return clientFactory(remaining)
        }

        var kind: ClassifyKind = .unknown
        var classifyAttempts = 0
        classifyLoop: for _ in 1...2 {
            guard let attempt = await beginAttempt() else { break classifyLoop }
            classifyAttempts += 1
            kind = await attempt.client.classify(imageData: data)
            attempt.finish()
            await budget.endCall(now: Date())
            if kind != .unknown { break classifyLoop }
        }
        let classifyExecuted = classifyAttempts > 0

        var garment: RecognizedGarment?
        var look: RecognizedLook?
        var pieces: [RecognizedPiece]?
        var recognizeAttempts = 0
        if classifyExecuted {
            switch row.expectedKind {
            case "item":
                recognizeLoop: for _ in 1...2 {
                    guard let attempt = await beginAttempt() else { break recognizeLoop }
                    recognizeAttempts += 1
                    garment = await attempt.client.recognizeSingle(imageData: data)
                    attempt.finish()
                    await budget.endCall(now: Date())
                    if garment != nil { break recognizeLoop }
                }
            case "look":
                recognizeLoop: for _ in 1...2 {
                    guard let attempt = await beginAttempt() else { break recognizeLoop }
                    recognizeAttempts += 1
                    look = await attempt.client.recognizeLook(imageData: data)
                    attempt.finish()
                    await budget.endCall(now: Date())
                    if look != nil { break recognizeLoop }
                }
            case "multi":
                recognizeLoop: for _ in 1...2 {
                    guard let attempt = await beginAttempt() else { break recognizeLoop }
                    recognizeAttempts += 1
                    pieces = await attempt.client.recognizeMulti(imageData: data)
                    attempt.finish()
                    await budget.endCall(now: Date())
                    if pieces != nil { break recognizeLoop }
                }
            default:
                break
            }
        }

        return RealVisionSampleOutcome(actualKind: classifyExecuted ? kind.rawValue : "budget-stopped",
                                       classifyAttempts: classifyAttempts,
                                       recognizeAttempts: recognizeAttempts,
                                       garment: garment,
                                       look: look,
                                       pieces: pieces,
                                       budgetStopped: budgetStopped,
                                       budgetStopReason: stopReason,
                                       fixtureMissing: false)
    }
}

// MARK: - 结果分析（判定项 + 只进报告的指标 + 相似组单列）

enum RealVisionAnalyzer {
    static func analyze(row: RealVisionExpectedRow, outcome: RealVisionSampleOutcome) -> RealVisionItemReport {
        var reasons: [String] = []
        var notes: [String] = []
        let budgetLabel: String
        switch outcome.budgetStopReason {
        case "time": budgetLabel = "25 分钟时限"
        case "calls": budgetLabel = "150 次调用上限"
        case "progress-write": budgetLabel = "进度/状态写入失败中止"
        default: budgetLabel = "预算"
        }
        let pass: Bool
        if outcome.fixtureMissing {
            reasons.append("夹具图片文件缺失")
            pass = false
        } else if outcome.actualKind == "pending" {
            reasons.append("运行中：尚未执行（部分结果）")
            pass = false
        } else if outcome.actualKind == "budget-stopped" {
            reasons.append("预算耗尽（\(budgetLabel)），classify 未执行")
            pass = false
        } else if outcome.actualKind != row.expectedKind {
            reasons.append("classify 期望 \(row.expectedKind)，实际 \(outcome.actualKind)")
            pass = false
        } else {
            pass = true
        }
        if outcome.classifyAttempts > 1 {
            notes.append("classify 首次未拿到结果，重试 \(outcome.classifyAttempts - 1) 次后实际=\(outcome.actualKind)")
        }
        if outcome.recognizeAttempts > 1 {
            notes.append("识别调用重试 \(outcome.recognizeAttempts - 1) 次")
        }
        if outcome.budgetStopped && outcome.actualKind != "budget-stopped" && outcome.actualKind != "pending" {
            notes.append("预算耗尽（\(budgetLabel)）：识别调用部分/全部未执行（已调用 \(outcome.recognizeAttempts) 次）")
        }

        let expectedCount: Int? = row.count
        var actualCount: Int?
        var layerHit: Bool?
        var layerMatched: Int?
        var layerTotal: Int?
        var colorHit: Bool?
        var seasonHit: Bool?
        var countHit: Bool?
        var bboxValid: Bool?
        var outerHit: Bool?

        let shouldAnalyzeMetrics = !outcome.fixtureMissing && outcome.actualKind != "pending" && outcome.actualKind != "budget-stopped"
        if shouldAnalyzeMetrics {
            switch row.expectedKind {
            case "item":
                if let garment = outcome.garment {
                    let allowed = row.layerGroups.first ?? []
                    let hit = !Set(garment.layers).isDisjoint(with: Set(allowed))
                    layerHit = hit
                    layerMatched = hit ? 1 : 0
                    layerTotal = 1
                    if !hit {
                        notes.append("层未命中：期望 \(allowed.joined(separator: "/"))，实际 [\(garment.layers.joined(separator: ","))]")
                    }
                    if let rawColor = row.color {
                        let result = RealVisionColorRule.match(expectedRaw: rawColor,
                                                               modelColorName: garment.colorName,
                                                               modelColorHex: garment.colorHex)
                        colorHit = result.pass
                        if !result.pass { notes.append("色系未命中：\(result.detail)") }
                    }
                    actualCount = 1
                } else {
                    layerHit = false
                    layerMatched = 0
                    layerTotal = 1
                    if row.color != nil { colorHit = false }
                    actualCount = 0
                    notes.append(outcome.budgetStopped && outcome.recognizeAttempts == 0
                                 ? "预算耗尽（\(budgetLabel)）：recognizeSingle 未执行"
                                 : "recognizeSingle 无输出（重试后仍为空）")
                }
            case "look":
                if let look = outcome.look {
                    let coverage = RealVisionMetrics.coverage(groups: row.layerGroups,
                                                              actual: look.slots.map { [$0.layer] })
                    layerHit = coverage.matched == coverage.total
                    layerMatched = coverage.matched
                    layerTotal = coverage.total
                    if !(layerHit ?? false) {
                        notes.append("参考单品层覆盖 \(coverage.matched)/\(coverage.total)，未覆盖：\(coverage.misses.joined(separator: "、"))")
                    }
                    if let rawColor = row.color {
                        let anyHit = look.slots.contains { slot in
                            RealVisionColorRule.match(expectedRaw: rawColor,
                                                      modelColorName: slot.colorName,
                                                      modelColorHex: slot.colorHex).pass
                        }
                        colorHit = anyHit
                        if !anyHit {
                            let actualColors = look.slots.map {
                                "\(RealVisionSanitize.text($0.colorName, maxLength: 24))(\($0.colorHex))"
                            }.joined(separator: "、")
                            notes.append("主题色未命中：期望 \(rawColor)，实际槽位色 [\(actualColors)]")
                        }
                    }
                    if let rawSeason = row.season, let expectedCode = RealVisionSeason.apiCode(for: rawSeason) {
                        let actualSeason = look.season ?? "nil"
                        seasonHit = look.season == expectedCode
                        if !(seasonHit ?? false) {
                            notes.append("季节未命中：期望 \(rawSeason)→\(expectedCode)，实际 \(actualSeason)")
                        }
                    }
                    let referenceCount = row.count ?? row.references.count
                    actualCount = look.slots.count
                    countHit = look.slots.count == referenceCount
                    if !(countHit ?? false) {
                        notes.append("槽位数与参考单品数不符：参考 \(referenceCount) 件，实际 \(look.slots.count) 个槽位")
                    }
                } else {
                    layerHit = false
                    layerMatched = 0
                    layerTotal = row.layerGroups.count
                    if row.color != nil { colorHit = false }
                    if row.season != nil { seasonHit = false }
                    actualCount = 0
                    countHit = false
                    notes.append(outcome.budgetStopped && outcome.recognizeAttempts == 0
                                 ? "预算耗尽（\(budgetLabel)）：recognizeLook 未执行"
                                 : "recognizeLook 无输出（重试后仍为空）")
                }
            case "multi":
                if let pieces = outcome.pieces {
                    let coverage = RealVisionMetrics.coverage(groups: row.layerGroups,
                                                              actual: pieces.map { $0.layers })
                    layerHit = coverage.matched == coverage.total
                    layerMatched = coverage.matched
                    layerTotal = coverage.total
                    if !(layerHit ?? false) {
                        notes.append("层覆盖 \(coverage.matched)/\(coverage.total)，未覆盖：\(coverage.misses.joined(separator: "、"))")
                    }
                    actualCount = pieces.count
                    countHit = pieces.count == row.count
                    if !(countHit ?? false) {
                        notes.append("件数不符：期望 \(row.count ?? 0) 件，实际 \(pieces.count) 件")
                    }
                    let boxesValid = pieces.allSatisfy { RealVisionMetrics.validBBox($0.bbox) }
                    bboxValid = boxesValid
                    if !boxesValid {
                        let boxes = pieces.map { piece in
                            "[" + piece.bbox.map { String(format: "%.3f", $0) }.joined(separator: ",") + "]"
                        }.joined(separator: " ")
                        notes.append("bbox 非法：\(boxes)")
                    }
                    if row.file == "group/delete_01.jpg" {
                        let hasOuter = pieces.contains { $0.layers.contains("outer") }
                        outerHit = hasOuter
                        notes.append(hasOuter ? "delete_01 含 outer ✓（只进报告）" : "⚠️ delete_01 未识别出 outer（只进报告）")
                    }
                } else {
                    layerHit = false
                    layerMatched = 0
                    layerTotal = row.layerGroups.count
                    actualCount = 0
                    countHit = false
                    bboxValid = false
                    notes.append(outcome.budgetStopped && outcome.recognizeAttempts == 0
                                 ? "预算耗尽（\(budgetLabel)）：recognizeMulti 未执行"
                                 : "recognizeMulti 无输出（重试后仍为空）")
                    if row.file == "group/delete_01.jpg" {
                        outerHit = false
                        notes.append("⚠️ delete_01 未识别出 outer（无输出，只进报告）")
                    }
                }
            default:
                break
            }
        }

        return RealVisionItemReport(file: row.file,
                                    folder: row.folder,
                                    expected: row.expectedKind,
                                    actual: outcome.actualKind,
                                    pass: pass,
                                    reasons: reasons,
                                    notes: notes,
                                    classifyAttempts: outcome.classifyAttempts,
                                    recognizeAttempts: outcome.recognizeAttempts,
                                    expectedLayers: row.layerGroups.map { $0.joined(separator: "/") },
                                    expectedColor: row.color,
                                    expectedSeason: row.season,
                                    expectedCount: expectedCount,
                                    actualCount: actualCount,
                                    layerHit: layerHit,
                                    layerMatched: layerMatched,
                                    layerTotal: layerTotal,
                                    colorHit: colorHit,
                                    seasonHit: seasonHit,
                                    countHit: countHit,
                                    bboxValid: bboxValid,
                                    outerHit: outerHit)
    }

    /// 门槛 ② 相似组配对：3 组 A/B 各用 `recognizeSingle` 的模型输出构造 `SimilaritySubject`，
    /// 经 `SimilarityEngine.isSimilar` 判同组命中与跨组误配（须 3/3 且跨组 0 误配；与分类率同为发版门槛）。
    static func similarityReport(rows: [RealVisionExpectedRow],
                                 outcomes: [RealVisionSampleOutcome]) -> RealVisionSimilarityReport {
        var order: [String] = []
        var filesByKey: [String: [String: String]] = [:]
        var garmentsByFile: [String: RecognizedGarment] = [:]
        for (index, row) in rows.enumerated() where row.folder == "similar" {
            guard let parsed = similarKeyAndSuffix(for: row.file) else { continue }
            if !order.contains(parsed.key) { order.append(parsed.key) }
            filesByKey[parsed.key, default: [:]][parsed.suffix] = row.file
            if let garment = outcomes[index].garment {
                garmentsByFile[row.file] = garment
            }
        }

        func subject(for file: String) -> SimilaritySubject? {
            guard let garment = garmentsByFile[file] else { return nil }
            return SimilaritySubject(recognized: garment, id: file)
        }

        var groups: [RealVisionSimilarityGroup] = []
        var matchedGroups = 0
        for key in order {
            let aFile = filesByKey[key]?["A"] ?? ""
            let bFile = filesByKey[key]?["B"] ?? ""
            let aGarment = garmentsByFile[aFile]
            let bGarment = garmentsByFile[bFile]
            var similar = false
            if let a = subject(for: aFile), let b = subject(for: bFile) {
                similar = SimilarityEngine.isSimilar(a, b)
            }
            if similar { matchedGroups += 1 }
            groups.append(RealVisionSimilarityGroup(group: key,
                                                    a: aFile,
                                                    b: bFile,
                                                    aRecognized: aGarment != nil,
                                                    bRecognized: bGarment != nil,
                                                    similar: similar))
        }

        var crossPairs: [RealVisionSimilarityPair] = []
        var falseMatches = 0
        if order.count >= 2 {
            for i in 0..<(order.count - 1) {
                for j in (i + 1)..<order.count {
                    let keyA = order[i]
                    let keyB = order[j]
                    for tagA in ["A", "B"] {
                        for tagB in ["A", "B"] {
                            let fileA = filesByKey[keyA]?[tagA] ?? ""
                            let fileB = filesByKey[keyB]?[tagB] ?? ""
                            let recognizedA = garmentsByFile[fileA] != nil
                            let recognizedB = garmentsByFile[fileB] != nil
                            var similar = false
                            if let a = subject(for: fileA), let b = subject(for: fileB) {
                                similar = SimilarityEngine.isSimilar(a, b)
                            }
                            let falseMatch = similar
                            if falseMatch { falseMatches += 1 }
                            crossPairs.append(RealVisionSimilarityPair(a: fileA,
                                                                       b: fileB,
                                                                       aRecognized: recognizedA,
                                                                       bRecognized: recognizedB,
                                                                       similar: similar,
                                                                       falseMatch: falseMatch,
                                                                       indeterminate: !(recognizedA && recognizedB)))
                        }
                    }
                }
            }
        }

        let expectedGroups = 3
        let passed = order.count == expectedGroups && matchedGroups == expectedGroups && falseMatches == 0
        let note = "相似组配对与分类率同为发版门槛（规格 B10 / 附录 A / 第 8 节发版清单，两项都要过）：" +
            "同组 3/3 命中且跨组 0 误配；strict=1 时任一不达标测试失败（XCTFail / 非零退出），strict=0 只出报告；规则由 SimilarityTests 锁定。"
        return RealVisionSimilarityReport(totalGroups: order.count,
                                          matchedGroups: matchedGroups,
                                          crossGroupPairs: crossPairs.count,
                                          crossGroupFalseMatches: falseMatches,
                                          passed: passed,
                                          blocking: true,
                                          releaseGateNote: note,
                                          groups: groups,
                                          crossPairs: crossPairs)
    }

    /// `similar/外套_冬_黑_01_相似A.jpg` → ("外套_冬_黑_01", "A")。
    static func similarKeyAndSuffix(for file: String) -> (key: String, suffix: String)? {
        guard file.hasPrefix("similar/") else { return nil }
        var stem = String(file.dropFirst("similar/".count))
        if stem.hasSuffix(".jpg") { stem = String(stem.dropLast(4)) }
        for suffix in ["_相似A", "_相似B"] where stem.hasSuffix(suffix) {
            let key = String(stem.dropLast(suffix.count))
            let tag = suffix.hasSuffix("A") ? "A" : "B"
            return (key, tag)
        }
        return nil
    }
}

// MARK: - 发版门槛判定（① 分类 ≥95% 且 ② 相似组 3/3 同组 + 跨组 0 误配 且 ③ 时限/调用预算 且 ④ 夹具完整 且 ⑤ 运行完整性）

struct RealVisionGateResult: Equatable, Sendable {
    var classificationGatePassed: Bool
    var similarGatePassed: Bool
    var withinBudget: Bool
    var releaseGatePassed: Bool
    var gateReasons: [String]
    var failureMessage: String?

    /// strict=1 且总 gate 未过 → 测试失败（XCTFail / 非零退出）；strict=0 → 只出报告不判红。
    func shouldFail(strict: Bool) -> Bool {
        strict && !releaseGatePassed
    }
}

enum RealVisionGate {
    /// B10 / 附录 A / 第 8 节 —— 严格总结果同时要求以下五项（缺一不可）：
    /// ① 分类正确率 ≥95% 向上取整（72 项中 ≥69，判定项数必须为 72）；
    /// ② 相似组：3 组 A/B 同组命中 3/3 且跨组 12 对 0 误配（`similarity.passed`，同组/跨组分开计）；
    /// ③ 时限与调用预算：整轮 ≤25 分钟且含重试总调用 ≤150 次（`withinBudget`，且 stopReason/耗时/调用数三重核对）；
    /// ④ 夹具完整：72 张夹具缺失数为 0。
    /// ⑤ 运行完整性：进度报告/状态写入失败次数为 0（写失败即中止，不得静默继续）。
    /// 总 gate = ① && ② && ③ && ④ && ⑤；只进报告的指标（层/色/季节/槽位/bbox/delete_01 outer）不参与本函数。
    static func evaluate(passedJudged: Int,
                         totalJudged: Int,
                         threshold: Int,
                         accuracy: Double,
                         similarity: RealVisionSimilarityReport,
                         fixturesMissing: Int = 0,
                         apiCalls: Int = 0,
                         callBudget: Int = 150,
                         budgetStopReason: String? = nil,
                         withinBudget: Bool,
                         durationSeconds: Double,
                         budgetSeconds: Int,
                         progressWriteFailures: Int = 0) -> RealVisionGateResult {
        var reasons: [String] = []
        // ① 分类正确率
        let expectedTotal = RealVisionFixtures.totalRows
        let classificationPassed = totalJudged == expectedTotal && passedJudged >= threshold
        if !classificationPassed {
            if totalJudged != expectedTotal {
                reasons.append("① 判定项数量 \(totalJudged)≠\(expectedTotal)")
            } else {
                reasons.append("① 分类正确率 \(passedJudged)/\(totalJudged)（\(String(format: "%.2f", accuracy * 100))%）" +
                    "低于发版门槛 \(threshold)/\(totalJudged)（95% 向上取整）")
            }
        }
        // ② 相似组：同组 3/3 命中 + 跨组 0 误配（分开计数、同属门槛 ②）
        let similarPassed = similarity.passed
        if !similarPassed {
            var parts: [String] = []
            if similarity.totalGroups != 3 {
                parts.append("相似组数 \(similarity.totalGroups)≠3")
            }
            if similarity.matchedGroups < 3 || similarity.matchedGroups != similarity.totalGroups {
                parts.append("同组命中 \(similarity.matchedGroups)/\(similarity.totalGroups)（要求 3/3）")
            }
            if similarity.crossGroupFalseMatches > 0 {
                parts.append("跨组误配 \(similarity.crossGroupFalseMatches)/\(similarity.crossGroupPairs)（要求 0）")
            }
            let detail = parts.isEmpty
                ? "同组命中 \(similarity.matchedGroups)/\(similarity.totalGroups)，跨组误配 \(similarity.crossGroupFalseMatches)/\(similarity.crossGroupPairs)"
                : parts.joined(separator: "；")
            reasons.append("② 相似组配对未达标：\(detail)")
        }
        // ③ 时限 + 调用次数预算（三重核对，避免只依赖调用方传入的 withinBudget）
        let timeExceeded = budgetStopReason == "time" || durationSeconds > Double(budgetSeconds)
        let callsExceeded = budgetStopReason == "calls" || apiCalls > callBudget || callBudget <= 0
        let budgetOK = withinBudget && !timeExceeded && !callsExceeded
        if !budgetOK {
            var parts: [String] = []
            if timeExceeded {
                parts.append("整轮耗时 \(String(format: "%.1f", durationSeconds))s 超出 \(budgetSeconds)s（25 分钟）时限")
            }
            if callsExceeded {
                parts.append("模型调用 \(apiCalls)/\(callBudget) 次超出含重试上限 \(callBudget) 次")
            }
            if parts.isEmpty {
                parts.append("存在未执行样本或预算被中断（耗时 \(String(format: "%.1f", durationSeconds))s / \(budgetSeconds)s，调用 \(apiCalls)/\(callBudget) 次）")
            }
            reasons.append("③ 预算不合规：\(parts.joined(separator: "；"))")
        }
        // ④ 夹具完整
        let fixturesOK = fixturesMissing <= 0
        if !fixturesOK {
            reasons.append("④ 夹具不完整：缺失 \(fixturesMissing) 张")
        }
        // ⑤ 运行完整性：进度/状态写入失败不得静默继续
        let progressOK = progressWriteFailures <= 0
        if !progressOK {
            reasons.append("⑤ 运行完整性：进度报告/状态写入失败 \(progressWriteFailures) 次，已中止运行")
        }
        let releasePassed = classificationPassed && similarPassed && budgetOK && fixturesOK && progressOK
        let failureMessage = reasons.isEmpty
            ? nil
            : "真模型回归未达发版门槛（① 分类 且 ② 相似组 且 ③ 预算 且 ④ 夹具完整 且 ⑤ 运行完整性）：\(reasons.joined(separator: "；"))"
        return RealVisionGateResult(classificationGatePassed: classificationPassed,
                                    similarGatePassed: similarPassed,
                                    withinBudget: budgetOK,
                                    releaseGatePassed: releasePassed,
                                    gateReasons: reasons,
                                    failureMessage: failureMessage)
    }
}

// MARK: - 报告/状态读写（白名单脱敏、密钥泄漏自检、增量进度）

enum RealVisionReportIO {
    static let reportJSONName = "real-vision-report.json"
    static let reportMDName = "real-vision-report.md"
    static let statusJSONName = "real-vision-status.json"

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func markdown(_ report: RealVisionReport) -> String {
        RealVisionMarkdown.render(report: report)
    }

    /// 报告含密钥时返回 true（拒绝写出）。
    static func containsSecret(report: RealVisionReport, secret: String) -> Bool {
        guard !secret.isEmpty else { return false }
        guard let data = try? encoder().encode(report),
              let json = String(data: data, encoding: .utf8) else { return true }
        return json.contains(secret) || markdown(report).contains(secret)
    }

    static func writeReport(_ report: RealVisionReport, to directory: URL, apiKey: String) throws {
        if containsSecret(report: report, secret: apiKey) {
            throw RealVisionError("报告内容包含密钥，拒绝写出")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder().encode(report)
        try data.write(to: directory.appendingPathComponent(reportJSONName), options: .atomic)
        let md = markdown(report)
        try Data(md.utf8).write(to: directory.appendingPathComponent(reportMDName), options: .atomic)
    }

    /// 写出状态文件；失败抛出（调用方不得静默忽略，需明确报错并留存）。
    static func writeStatus(_ status: RealVisionStatus, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder().encode(status)
        try data.write(to: directory.appendingPathComponent(statusJSONName), options: .atomic)
    }
}

// MARK: - Markdown 报告

enum RealVisionMarkdown {
    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func mark(_ value: Bool?) -> String {
        guard let value else { return "—" }
        return value ? "✓" : "✗"
    }

    static func render(report: RealVisionReport) -> String {
        var lines: [String] = []
        lines.append("# FITD V2.4 真模型识别回归报告（B10 / 附录 A）")
        lines.append("")
        lines.append("- 报告口径：仅含白名单脱敏字段（相对夹具路径、枚举/布尔/计数、脱敏短备注）；不含本机路径、用户目录、密钥、原始日志或模型原文。")
        lines.append("- 生成时间（UTC）：\(report.generatedAt)；提交：`\(report.commit)`；partial=`\(report.partial ? "true" : "false")`")
        lines.append("- 运行参数：provider=`\(report.provider)`，model=`\(report.model)`，baseURL 来源=`\(report.baseURLSource)`，strict=`\(report.strict ? "1" : "0")`，并发=\(report.concurrency)")
        lines.append("- 判定项：72 张图各 1 项 `classify`（wardrobe/similar→item，inspiration→look，group→multi）")
        if report.partial {
            let completed = report.items.filter { $0.actual != "pending" }.count
            lines.append("- 状态：**运行中的部分报告（partial=true）**，已完成 \(completed)/\(report.totalJudged) 项；最终判定以完整报告为准。")
        }
        lines.append("- 门槛 ① 分类正确率：通过 **\(report.passedJudged)/\(report.totalJudged)**（正确率 \(String(format: "%.2f", report.accuracy * 100))%）；发版门槛 **≥ \(report.threshold)/\(report.totalJudged)**（95% 向上取整）→ \(report.classificationGatePassed ? "✅ 达标" : "❌ 未达标")")
        let similarLabel = report.similar.passed ? "✅ 达标（同组 3/3、跨组 0 误配）" : "🔴 未达标（须同组 3/3 且跨组 0 误配）"
        lines.append("- 门槛 ② 相似组配对（与分类率分开计，同为发版门槛）：同组命中 **\(report.similar.matchedGroups)/\(report.similar.totalGroups)**，跨组误配 **\(report.similar.crossGroupFalseMatches)/\(report.similar.crossGroupPairs)** → \(similarLabel)")
        let stopLabel: String
        switch report.budgetStopReason {
        case "time": stopLabel = "time（25 分钟时限）"
        case "calls": stopLabel = "calls（150 次调用上限）"
        case "progress-write": stopLabel = "progress-write（进度/状态写入失败中止）"
        default: stopLabel = "—"
        }
        lines.append("- 门槛 ③ 时限与调用预算：耗时 **\(String(format: "%.1f", report.durationSeconds))s** / 时限 \(report.budgetSeconds)s；调用 **\(report.apiCalls)/\(report.callBudget)** 次（含重试）；耗尽原因=`\(stopLabel)` → \(report.withinBudget ? "✅ 合规" : "❌ 不合规")")
        lines.append("- 门槛 ⑤ 运行完整性：进度/状态写入失败 **\(report.progressWriteFailures)** 次（>0 即中止并判失败）→ \(report.progressWriteFailures == 0 ? "✅ 合规" : "❌ 不合规")")
        let gateVerdict = report.releaseGatePassed
            ? "测试通过"
            : (report.strict ? "测试失败（XCTFail / 非零退出）" : "只出报告，不判红")
        lines.append("- 总发版门槛（① 分类 且 ② 相似组 且 ③ 预算 且 ④ 夹具完整 且 ⑤ 运行完整性）：\(report.releaseGatePassed ? "✅ 通过" : "❌ 未通过")；strict=`\(report.strict ? "1" : "0")` → \(gateVerdict)")
        if !report.gateReasons.isEmpty {
            lines.append("- 未达门槛原因：\(cell(report.gateReasons.joined(separator: "；")))")
        }
        lines.append("")
        lines.append("> 只进报告、不拦发版：层命中、色系、季节、槽位/件数、bbox 合法性、`delete_01` outer。")
        lines.append("")
        lines.append("## 相似组配对（发版门槛 ②，与分类率分开计）")
        lines.append("")
        lines.append("> \(report.similar.releaseGateNote)")
        lines.append("")
        lines.append("| 组 | A | B | A 识别 | B 识别 | 同组命中 |")
        lines.append("|---|---|---|---|---|---|")
        for group in report.similar.groups {
            lines.append("| \(cell(group.group)) | `\(cell(group.a))` | `\(cell(group.b))` | \(group.aRecognized ? "✓" : "✗") | \(group.bRecognized ? "✓" : "✗") | \(group.similar ? "✅ 命中" : "🔴 未命中") |")
        }
        lines.append("")
        lines.append("跨组配对（\(report.similar.crossGroupPairs) 对）：误配 \(report.similar.crossGroupFalseMatches) 对。")
        lines.append("")
        lines.append("| A | B | A 识别 | B 识别 | 误配 |")
        lines.append("|---|---|---|---|---|")
        for pair in report.similar.crossPairs {
            lines.append("| `\(cell(pair.a))` | `\(cell(pair.b))` | \(pair.aRecognized ? "✓" : "✗") | \(pair.bRecognized ? "✓" : "✗") | \(pair.falseMatch ? "🔴 误配" : (pair.indeterminate ? "— 无输出" : "✓ 无误配")) |")
        }
        lines.append("")
        lines.append("## 逐张判定（72 项 classify）")
        lines.append("")
        lines.append("| 文件 | 期望 | 实际 | 判定 | 原因 |")
        lines.append("|---|---|---|---|---|")
        for item in report.items {
            let verdict = item.pass ? "✅" : "❌"
            let reason = item.reasons.isEmpty ? "—" : cell(item.reasons.joined(separator: "；"))
            lines.append("| `\(cell(item.file))` | \(cell(item.expected)) | \(cell(item.actual)) | \(verdict) | \(reason) |")
        }
        lines.append("")
        lines.append("## 其余指标（只进报告，不拦发版）")
        lines.append("")
        lines.append("| 文件 | 层命中 | 色系 | 季节 | 件数/槽位 | bbox | 备注 |")
        lines.append("|---|---|---|---|---|---|---|")
        for item in report.items {
            let layer: String
            if let hit = item.layerHit {
                layer = "\(hit ? "✓" : "✗") \(item.layerMatched ?? 0)/\(item.layerTotal ?? 0)"
            } else {
                layer = "—"
            }
            let count: String
            if let hit = item.countHit {
                count = "\(hit ? "✓" : "✗") \(item.actualCount ?? 0)/\(item.expectedCount ?? 0)"
            } else {
                count = "—"
            }
            lines.append("| `\(cell(item.file))` | \(layer) | \(mark(item.colorHit)) | \(mark(item.seasonHit)) | \(count) | \(mark(item.bboxValid)) | \(item.notes.isEmpty ? "—" : cell(item.notes.joined(separator: "；"))) |")
        }
        lines.append("")
        lines.append("## 判错逐张清单")
        lines.append("")
        let failed = report.items.filter { !$0.pass }
        if failed.isEmpty {
            lines.append("无。")
        } else {
            for item in failed {
                lines.append("- ❌ `\(item.file)`：期望 `\(item.expected)`，实际 `\(item.actual)`；原因：\(item.reasons.joined(separator: "；"))")
            }
        }
        lines.append("")
        lines.append("## 运行预算")
        lines.append("")
        lines.append("- 整轮耗时：\(String(format: "%.1f", report.durationSeconds))s；时限 \(report.budgetSeconds)s（≤25 分钟）；是否合规：\(report.withinBudget ? "是" : "否")；耗尽原因：`\(stopLabel)`")
        lines.append("- 模型调用：\(report.apiCalls)/\(report.callBudget) 次（含重试；规格约 ≤150 次；重试只 1 次并计入次数）")
        lines.append("- 并发：\(report.concurrency) 路；单次失败重试 1 次；逐次调用前后检查时限/次数，请求 timeout 取剩余预算，运行中增量写 partial 报告")
        lines.append("- 进度/状态写入失败：\(report.progressWriteFailures) 次（写失败即中止并判失败，不静默继续）")
        lines.append("- 重跑命令：`xcodebuild test -project FITD.xcodeproj -scheme FITD -only-testing:FITDTests/RealVisionRegressionTests -destination \"platform=iOS Simulator,id=<UDID>\"`")
        lines.append("")
        return lines.joined(separator: "\n")
    }
}

// MARK: - 测试用例

final class RealVisionRegressionTests: XCTestCase {
    /// 发版门槛 ①：95% 向上取整（72 × 0.95 = 68.4 → 69）。
    private static let targetAccuracy = 0.95
    /// 门槛 ③：整轮 ≤25 分钟；CI workflow timeout-minutes: 30 兜底。
    private static let budgetSeconds: TimeInterval = 25 * 60
    /// 门槛 ③：含重试总调用 ≤150 次（规格 750/附录 A：72 次分类 + 约 72 次识别，余量给单次重试）。
    private static let callBudget = 150
    private static let defaultConcurrency = 3
    private static let schemaVersion = 3

    private func envValue(_ name: String) -> String? {
        guard let value = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    /// 不 trim 的原始值：用于 model / baseURL / commit / provider 的整串校验（保留尾随空白/换行以便拒绝）。
    private func envRaw(_ name: String) -> String? {
        guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else { return nil }
        return value
    }

    private func timestampNow() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    private func reportDirectory(_ env: [String: String]) -> URL {
        if let explicit = env["FITD_REAL_VISION_REPORT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: true)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("real-vision-report", isDirectory: true)
    }

    // MARK: 主回归测试（真模型；无 key 跳过；strict=1 总 gate 未过 → XCTFail）

    func testRealVisionRegression() async throws {
        let env = ProcessInfo.processInfo.environment
        let commit = envRaw("FITD_REAL_VISION_COMMIT") ?? "local"
        let strictRaw = envValue("FITD_REAL_VISION_STRICT") ?? "1"
        let strict = !["0", "false", "no"].contains(strictRaw.lowercased())
        let provider = envRaw("FITD_REAL_VISION_PROVIDER") ?? "zhipu"
        let model = envRaw("FITD_REAL_VISION_MODEL") ?? VisionProviderPreset.preset(for: provider)?.model ?? ""
        let envBaseURL = envRaw("FITD_REAL_VISION_BASE_URL")
        let approvedBaseURL = RealVisionEndpoints.approvedBaseURL(for: provider, override: envBaseURL)
        let concurrencyRaw = envValue("FITD_REAL_VISION_CONCURRENCY") ?? "\(Self.defaultConcurrency)"
        let concurrency = min(3, max(2, Int(concurrencyRaw) ?? Self.defaultConcurrency))
        let reportDir = reportDirectory(env)

        func errorDetail(_ error: Error) -> String {
            if let realVisionError = error as? RealVisionError { return realVisionError.message }
            let ns = error as NSError
            return "\(ns.domain) code=\(ns.code)"
        }

        /// 写状态并明确报错（不静默）；返回错误描述（成功为 nil）。
        func writeStatusOrReport(_ status: RealVisionStatus, failurePrefix: String) -> String? {
            do {
                try RealVisionReportIO.writeStatus(status, to: reportDir)
                return nil
            } catch {
                let message = "\(failurePrefix)：\(errorDetail(error))"
                print("❌ " + message)
                return message
            }
        }

        func failConfiguration(_ reason: String, commitValue: String) {
            let status = RealVisionStatus.simple(status: "misconfigured", reason: reason, commit: commitValue, strict: strict)
            let statusError = writeStatusOrReport(status, failurePrefix: "misconfigured 状态写入失败")
            print("❌ " + reason)
            XCTFail(statusError == nil ? reason : "\(reason)；\(statusError ?? "")")
        }

        func failAsset(_ reason: String) {
            let status = RealVisionStatus.simple(status: "failed", reason: reason, commit: commit, strict: strict)
            let statusError = writeStatusOrReport(status, failurePrefix: "failed 状态写入失败")
            print("❌ " + reason)
            XCTFail(statusError == nil ? reason : "\(reason)；\(statusError ?? "")")
        }

        // 1) 密钥与配置：
        //    - 无 key：写 status=skipped + 输出 skip: no secret + XCTSkip（日常 CI 可跳；
        //      发版 workflow 的验证步骤会把 skip/缺报告判为失败，绝不算发版通过）。
        //    - 有 key 但配置缺项 / 非获批端点 / 非法 model 或 commit：写 status=misconfigured + XCTFail（缺配置即失败）。
        let safeCommitForStatus = RealVisionSanitize.isSafeCommit(commit) ? commit : "invalid"
        guard let apiKey = envValue("FITD_VISION_API_KEY") ?? envValue("FITD_REAL_VISION_KEY") else {
            let status = RealVisionStatus.simple(status: "skipped", reason: "skip: no secret",
                                                 commit: safeCommitForStatus, strict: strict)
            if let statusError = writeStatusOrReport(status, failurePrefix: "skip 状态写入失败") {
                XCTFail(statusError)
            }
            print("skip: no secret")
            throw XCTSkip("skip: no secret")
        }
        guard RealVisionSanitize.isSafeCommit(commit) else {
            failConfiguration("配置错误：FITD_REAL_VISION_COMMIT 必须是 7–40 位小写十六进制（CI 传 github.sha）或 local（整串校验）",
                              commitValue: "invalid")
            return
        }
        guard RealVisionEndpoints.approved[provider] != nil else {
            failConfiguration("配置错误：FITD_REAL_VISION_PROVIDER 不在获批集合（仅 zhipu/dashscope/ark，整串校验）", commitValue: commit)
            return
        }
        guard let baseURL = approvedBaseURL else {
            failConfiguration("配置错误：FITD_REAL_VISION_BASE_URL 不是所选 provider 的获批预设端点（整串校验，拒绝自定义/内网/明文/前后缀/空白）",
                              commitValue: commit)
            return
        }
        guard RealVisionSanitize.isSafeModelName(model) else {
            failConfiguration("配置错误：FITD_REAL_VISION_MODEL 不符合整串白名单（仅字母数字与 ._:/-，1–64 字符，无空白/换行/注入）",
                              commitValue: commit)
            return
        }
        let baseURLSource = envBaseURL == nil ? "preset" : "env-approved"

        // 2) 读取夹具期望表（只读 expected.md；缺夹具 / 行数不对属于测试资产问题，直接失败）。
        guard let fixturesRoot = RealVisionFixtures.locateRoot() else {
            failAsset("找不到真模型回归夹具 RealVisionFixtures/expected.md；请确认 ios/FITDTests/RealVisionFixtures 已随仓库检出")
            return
        }
        let rows: [RealVisionExpectedRow]
        do {
            let markdown = try String(contentsOf: fixturesRoot.appendingPathComponent("expected.md"), encoding: .utf8)
            rows = try RealVisionFixtures.parseExpectedMarkdown(markdown)
        } catch {
            let detail = (error as? RealVisionError)?.message ?? "expected.md 无法读取"
            failAsset("expected.md 解析失败：\(detail)")
            return
        }

        let threshold = Int((Double(rows.count) * Self.targetAccuracy).rounded(.up))
        let config = VisionConfig(enabled: true, provider: provider, baseURL: baseURL, model: model, apiKey: apiKey)
        let startedAt = Date()
        let budget = RealVisionBudget(startedAt: startedAt, timeLimit: Self.budgetSeconds, maxCalls: Self.callBudget)
        let clientFactory: RealVisionRunner.ClientFactory = { timeout in
            RealVisionAttemptClients.make(config: config, timeout: timeout)
        }

        print("== FITD V2.4 真模型识别回归（B10 / 附录 A）==")
        print("provider=\(provider) model=\(model) baseURL来源=\(baseURLSource) strict=\(strict ? "1" : "0") 并发=\(concurrency) 时限=\(Int(Self.budgetSeconds))s 调用上限=\(Self.callBudget) commit=\(commit)")
        print("夹具=RealVisionFixtures 判定项=\(rows.count) 门槛=\(threshold)/\(rows.count)（① 分类）+ ② 相似组 3/3 同组 & 跨组 0 误配 + ③ 预算 + ④ 夹具 + ⑤ 运行完整性")

        /// 由当前 outcomes 组装报告；partial=true 时用于增量进度（未完成项标 pending、releaseGatePassed=false、partial=true）。
        func buildReportSnapshot(partial: Bool,
                                 outcomes: [RealVisionSampleOutcome?],
                                 duration: TimeInterval,
                                 callsUsed: Int,
                                 stopReason: String?,
                                 progressWriteFailures: Int) -> (report: RealVisionReport, gate: RealVisionGateResult) {
            let resolved: [RealVisionSampleOutcome] = outcomes.map { outcome in
                outcome ?? RealVisionSampleOutcome(actualKind: partial ? "pending" : "budget-stopped",
                                                   classifyAttempts: 0,
                                                   recognizeAttempts: 0,
                                                   garment: nil,
                                                   look: nil,
                                                   pieces: nil,
                                                   budgetStopped: true,
                                                   budgetStopReason: stopReason ?? (partial ? nil : "time"),
                                                   fixtureMissing: false)
            }
            let items = rows.indices.map { index in
                RealVisionAnalyzer.analyze(row: rows[index], outcome: resolved[index])
            }
            let passedJudged = items.filter(\.pass).count
            let accuracy = rows.isEmpty ? 0 : Double(passedJudged) / Double(rows.count)
            let attempted = resolved.reduce(0) { $0 + $1.classifyAttempts + $1.recognizeAttempts }
            let apiCalls = max(attempted, callsUsed)
            let missingFixtures = rows.indices.compactMap { index -> String? in
                resolved[index].fixtureMissing ? rows[index].file : nil
            }
            let similarity = RealVisionAnalyzer.similarityReport(rows: rows, outcomes: resolved)
            let anyBudgetStopped = resolved.contains { $0.budgetStopped }
            let withinBudget = !partial && duration <= Self.budgetSeconds && apiCalls <= Self.callBudget &&
                stopReason == nil && !anyBudgetStopped
            let gate: RealVisionGateResult
            if partial {
                let completed = resolved.filter { $0.actualKind != "pending" }.count
                gate = RealVisionGateResult(classificationGatePassed: false,
                                            similarGatePassed: false,
                                            withinBudget: false,
                                            releaseGatePassed: false,
                                            gateReasons: ["运行中：部分结果（已完成 \(completed)/\(rows.count)），最终判定以最终报告为准"],
                                            failureMessage: "运行中：部分结果（尚未完成最终判定）")
            } else {
                gate = RealVisionGate.evaluate(passedJudged: passedJudged,
                                               totalJudged: rows.count,
                                               threshold: threshold,
                                               accuracy: accuracy,
                                               similarity: similarity,
                                               fixturesMissing: missingFixtures.count,
                                               apiCalls: apiCalls,
                                               callBudget: Self.callBudget,
                                               budgetStopReason: stopReason,
                                               withinBudget: withinBudget,
                                               durationSeconds: duration,
                                               budgetSeconds: Int(Self.budgetSeconds),
                                               progressWriteFailures: progressWriteFailures)
            }
            let report = RealVisionReport(schemaVersion: Self.schemaVersion,
                                          generatedAt: self.timestampNow(),
                                          commit: commit,
                                          provider: provider,
                                          model: model,
                                          baseURLSource: baseURLSource,
                                          strict: strict,
                                          partial: partial,
                                          threshold: threshold,
                                          totalJudged: rows.count,
                                          passedJudged: passedJudged,
                                          accuracy: accuracy,
                                          classificationGatePassed: gate.classificationGatePassed,
                                          similarGatePassed: gate.similarGatePassed,
                                          withinBudget: gate.withinBudget,
                                          releaseGatePassed: gate.releaseGatePassed,
                                          budgetSeconds: Int(Self.budgetSeconds),
                                          callBudget: Self.callBudget,
                                          durationSeconds: (duration * 1000).rounded() / 1000,
                                          apiCalls: apiCalls,
                                          budgetStopReason: stopReason,
                                          concurrency: concurrency,
                                          progressWriteFailures: progressWriteFailures,
                                          gateReasons: gate.gateReasons,
                                          similar: similarity,
                                          items: items)
            return (report, gate)
        }

        // 初始进度：全部 pending，status=running（若进程被杀，报告目录仍有 partial 报告 + 状态可查）。
        // 写入失败必须明确报错并中止，不得静默继续发起模型调用。
        let initial = buildReportSnapshot(partial: true,
                                          outcomes: Array(repeating: nil, count: rows.count),
                                          duration: 0, callsUsed: 0, stopReason: nil, progressWriteFailures: 0)
        do {
            try RealVisionReportIO.writeReport(initial.report, to: reportDir, apiKey: apiKey)
            try RealVisionReportIO.writeStatus(RealVisionStatus.from(report: initial.report, status: "running"), to: reportDir)
        } catch {
            let reason = "初始进度/状态写入失败（报告目录不可写或 I/O 错误：\(errorDetail(error))）；未发起任何模型调用"
            print("❌ " + reason)
            XCTFail(reason)
            return
        }

        // 3) 72 张图并发 2–3 路调用真模型：每张最多 1 次 classify + 1 次对应识别，单次失败重试 1 次；
        //    每次调用前后经 RealVisionBudget 检查（≤25 分钟、含重试 ≤150 次），每次请求 timeout 取剩余预算；
        //    每完成一张即增量写 partial 报告与 running 状态；任一进度写入失败即中止并明确报错（不静默继续）。
        var outcomes: [RealVisionSampleOutcome?] = Array(repeating: nil, count: rows.count)
        var progressWriteFailures = 0
        var progressWriteFailed = false
        await withTaskGroup(of: (Int, RealVisionSampleOutcome).self) { group in
            var nextIndex = 0
            let initialCount = min(concurrency, rows.count)
            for _ in 0..<initialCount {
                let index = nextIndex
                nextIndex += 1
                let row = rows[index]
                group.addTask {
                    let outcome = await RealVisionRunner.runSample(row: row, root: fixturesRoot,
                                                                   clientFactory: clientFactory, budget: budget)
                    return (index, outcome)
                }
            }
            while let pair = await group.next() {
                outcomes[pair.0] = pair.1
                if !progressWriteFailed {
                    let snap = await budget.snapshot()
                    let elapsed = Date().timeIntervalSince(startedAt)
                    let progress = buildReportSnapshot(partial: true, outcomes: outcomes, duration: elapsed,
                                                       callsUsed: snap.callsUsed, stopReason: snap.stopReason,
                                                       progressWriteFailures: progressWriteFailures)
                    do {
                        try RealVisionReportIO.writeReport(progress.report, to: reportDir, apiKey: apiKey)
                        try RealVisionReportIO.writeStatus(RealVisionStatus.from(report: progress.report, status: "running"), to: reportDir)
                    } catch {
                        progressWriteFailures += 1
                        progressWriteFailed = true
                        print("❌ 进度报告/状态写入失败（第 \(progressWriteFailures) 次：\(errorDetail(error))）；已中止后续模型调用")
                        await budget.abort(reason: "progress-write")
                    }
                }
                if nextIndex < rows.count && !progressWriteFailed {
                    let index = nextIndex
                    nextIndex += 1
                    let row = rows[index]
                    group.addTask {
                        let outcome = await RealVisionRunner.runSample(row: row, root: fixturesRoot,
                                                                       clientFactory: clientFactory, budget: budget)
                        return (index, outcome)
                    }
                }
            }
        }

        let finalDuration = Date().timeIntervalSince(startedAt)
        let finalSnap = await budget.snapshot()
        let final = buildReportSnapshot(partial: false, outcomes: outcomes, duration: finalDuration,
                                        callsUsed: finalSnap.callsUsed, stopReason: finalSnap.stopReason,
                                        progressWriteFailures: progressWriteFailures)
        let report = final.report
        let gate = final.gate
        let resolved: [RealVisionSampleOutcome] = rows.indices.map { index in
            outcomes[index] ?? RealVisionSampleOutcome(actualKind: "budget-stopped",
                                                       classifyAttempts: 0,
                                                       recognizeAttempts: 0,
                                                       garment: nil,
                                                       look: nil,
                                                       pieces: nil,
                                                       budgetStopped: true,
                                                       budgetStopReason: finalSnap.stopReason ?? "time",
                                                       fixtureMissing: false)
        }
        let missingFixtures = rows.indices.compactMap { index -> String? in
            resolved[index].fixtureMissing ? rows[index].file : nil
        }
        let similarity = report.similar
        let items = report.items

        // 5) 控制台逐行打印：判定结果 + 判错原因 + 相似组（不发路径/模型原文）。
        print("== 逐张判定（\(rows.count) 项 classify）==")
        for item in items {
            if item.pass {
                print("✅ \(item.file) 期望=\(item.expected) 实际=\(item.actual)")
                for note in item.notes where note.contains("delete_01") {
                    print("   ℹ️ \(item.file) 报告项：\(note)")
                }
            } else {
                print("❌ \(item.file) 期望=\(item.expected) 实际=\(item.actual) 原因=\(item.reasons.joined(separator: "；"))")
                for note in item.notes {
                    print("   ↳ \(item.file) 报告项：\(note)")
                }
            }
        }
        print("== 相似组配对（发版门槛 ②，与分类率分开计）==")
        for group in similarity.groups {
            let mark = group.similar ? "✅" : "🔴"
            print("\(mark) 同组 \(group.group)：A=\(group.a) B=\(group.b) 命中=\(group.similar ? "是" : "否") " +
                "A识别=\(group.aRecognized ? "是" : "否") B识别=\(group.bRecognized ? "是" : "否")")
        }
        for pair in similarity.crossPairs where pair.falseMatch {
            print("🔴 跨组误配：\(pair.a) ↔ \(pair.b)")
        }
        let similarVerdict = similarity.passed
            ? "✅ 达标（同组 3/3、跨组 0 误配）"
            : "🔴 未达标（同为发版门槛：须同组 3/3 且跨组 0 误配；strict=1 时测试失败）"
        print("相似组：同组命中 \(similarity.matchedGroups)/\(similarity.totalGroups)，跨组误配 \(similarity.crossGroupFalseMatches)/\(similarity.crossGroupPairs) → \(similarVerdict)")
        print("门槛 ① 分类：\(report.passedJudged)/\(report.totalJudged) 通过（\(String(format: "%.2f", report.accuracy * 100))%），门槛 ≥ \(report.threshold)/\(report.totalJudged) → \(gate.classificationGatePassed ? "✅ 达标" : "❌ 未达标")")
        print("门槛 ② 相似组：同组命中 \(similarity.matchedGroups)/\(similarity.totalGroups)、跨组误配 \(similarity.crossGroupFalseMatches) → \(gate.similarGatePassed ? "✅ 达标" : "🔴 未达标")")
        print("门槛 ③ 预算：耗时 \(String(format: "%.1f", finalDuration))s/\(Int(Self.budgetSeconds))s，调用 \(report.apiCalls)/\(report.callBudget) 次（含重试）→ \(gate.withinBudget ? "✅ 合规" : "❌ 不合规")")
        print("门槛 ⑤ 运行完整性：进度/状态写入失败 \(report.progressWriteFailures) 次 → \(report.progressWriteFailures == 0 ? "✅ 合规" : "❌ 不合规")")
        print("总发版门槛（① 且 ② 且 ③ 且 ④ 夹具完整 且 ⑤ 运行完整性）：\(gate.releaseGatePassed ? "✅ 通过" : "❌ 未通过")（strict=\(strict ? "1" : "0")）")

        // 6) 写出最终 JSON + Markdown 报告与状态（先写报告再判失败，保证失败时也有 artifact 可看）；
        //    任何写入失败都必须明确报错（不静默），且不得进入通过路径。
        var finalWriteErrors: [String] = []
        do {
            try RealVisionReportIO.writeReport(report, to: reportDir, apiKey: apiKey)
        } catch {
            finalWriteErrors.append("最终报告写入失败（\(errorDetail(error))）")
        }
        if finalWriteErrors.isEmpty {
            do {
                try RealVisionReportIO.writeStatus(RealVisionStatus.from(report: report, status: "completed"), to: reportDir)
            } catch {
                finalWriteErrors.append("completed 状态写入失败（\(errorDetail(error))）")
            }
        } else {
            do {
                try RealVisionReportIO.writeStatus(RealVisionStatus.from(report: report, status: "failed",
                                                                          reason: "final report write failed"), to: reportDir)
            } catch {
                finalWriteErrors.append("failed 状态写入失败（\(errorDetail(error))）")
            }
        }
        if !finalWriteErrors.isEmpty {
            let message = "报告/状态写入失败，无法留存最终结果：" + finalWriteErrors.joined(separator: "；")
            print("❌ " + message)
            XCTFail(message)
            return
        }
        print("报告已写入 real-vision-report.json、real-vision-report.md、real-vision-status.json（目录由 FITD_REAL_VISION_REPORT_DIR 指定）")

        // 7) 判定退出码：夹具缺失始终失败；发版门槛（① 分类、② 相似组 3/3 + 跨组 0 误配、③ 时限 ≤25min 且调用 ≤150、
        //    ④ 夹具完整、⑤ 运行完整性）任一不达标：strict=1 → XCTFail（非零退出）；strict=0 → 只出报告，不判红。
        if !missingFixtures.isEmpty {
            let message = "夹具图片文件缺失（\(missingFixtures.count) 张）：\(missingFixtures.joined(separator: "、"))"
            print("❌ " + message)
            XCTFail(message)
            return
        }
        if !gate.releaseGatePassed {
            let message = gate.failureMessage ?? "真模型回归未达发版门槛"
            if gate.shouldFail(strict: strict) {
                print("❌ " + message + "（strict=1 → 测试失败）")
                XCTFail(message)
            } else {
                print("⚠️ " + message + "（strict=0 → 只出报告，不判红）")
            }
        } else {
            print("✅ 真模型回归五项要求全部达标（① 分类 \(report.passedJudged)/\(report.totalJudged) ≥ \(report.threshold)；" +
                "② 相似组 \(similarity.matchedGroups)/\(similarity.totalGroups) 同组命中、跨组误配 \(similarity.crossGroupFalseMatches)；" +
                "③ 耗时 \(String(format: "%.1f", finalDuration))s ≤ \(Int(Self.budgetSeconds))s 且调用 \(report.apiCalls) ≤ \(report.callBudget)；" +
                "④ 夹具 72/72 完整；⑤ 进度/状态写入失败 0 次）")
        }
    }

    // MARK: - 离线门槛 / 端点 / 预算 / 报告回归（不联网、无需密钥；日常 CI 与发版 workflow 都会执行）
    // 覆盖负例：分类全对 + 相似 0/3、跨组误配、分类低于门槛、超时、超调用预算、夹具缺失、相似组数≠3；
    // 每个门槛负例都断言 strict=1 判红、strict=0 只出报告不判红。

    private func makeSimilarityReport(matchedGroups: Int,
                                      crossFalseMatches: Int,
                                      totalGroups: Int = 3,
                                      crossPairs: Int = 12) -> RealVisionSimilarityReport {
        let computedPassed = totalGroups == 3 && matchedGroups == 3 && crossFalseMatches == 0
        return RealVisionSimilarityReport(totalGroups: totalGroups,
                                          matchedGroups: matchedGroups,
                                          crossGroupPairs: crossPairs,
                                          crossGroupFalseMatches: crossFalseMatches,
                                          passed: computedPassed,
                                          blocking: true,
                                          releaseGateNote: "离线测试用相似组报告",
                                          groups: [],
                                          crossPairs: [])
    }

    private func evaluateGate(passedJudged: Int = 72,
                              similarity: RealVisionSimilarityReport,
                              fixturesMissing: Int = 0,
                              apiCalls: Int = 144,
                              callBudget: Int = 150,
                              budgetStopReason: String? = nil,
                              withinBudget: Bool = true,
                              durationSeconds: Double = 120,
                              budgetSeconds: Int = 1500,
                              progressWriteFailures: Int = 0) -> RealVisionGateResult {
        let total = RealVisionFixtures.totalRows
        let threshold = Int((Double(total) * Self.targetAccuracy).rounded(.up))
        return RealVisionGate.evaluate(passedJudged: passedJudged,
                                       totalJudged: total,
                                       threshold: threshold,
                                       accuracy: Double(passedJudged) / Double(total),
                                       similarity: similarity,
                                       fixturesMissing: fixturesMissing,
                                       apiCalls: apiCalls,
                                       callBudget: callBudget,
                                       budgetStopReason: budgetStopReason,
                                       withinBudget: withinBudget,
                                       durationSeconds: durationSeconds,
                                       budgetSeconds: budgetSeconds,
                                       progressWriteFailures: progressWriteFailures)
    }

    private func makeItemReport(file: String = "wardrobe/外套_冬_黑_01.jpg",
                                folder: String = "wardrobe",
                                expected: String = "item",
                                actual: String = "item",
                                pass: Bool = true,
                                reasons: [String] = [],
                                notes: [String] = []) -> RealVisionItemReport {
        RealVisionItemReport(file: file, folder: folder, expected: expected, actual: actual,
                             pass: pass, reasons: reasons, notes: notes,
                             classifyAttempts: 1, recognizeAttempts: 1,
                             expectedLayers: ["outer"], expectedColor: "黑", expectedSeason: "冬",
                             expectedCount: 1, actualCount: 1,
                             layerHit: true, layerMatched: 1, layerTotal: 1,
                             colorHit: true, seasonHit: nil, countHit: nil, bboxValid: nil, outerHit: nil)
    }

    private func makeReport(strict: Bool,
                            partial: Bool,
                            similarity: RealVisionSimilarityReport,
                            gate: RealVisionGateResult,
                            items: [RealVisionItemReport],
                            commit: String = "abc1234",
                            provider: String = "zhipu",
                            model: String = "glm-4v-flash") -> RealVisionReport {
        RealVisionReport(schemaVersion: Self.schemaVersion,
                         generatedAt: "2026-12-17T00:00:00Z",
                         commit: commit,
                         provider: provider,
                         model: model,
                         baseURLSource: "preset",
                         strict: strict,
                         partial: partial,
                         threshold: 69,
                         totalJudged: 72,
                         passedJudged: 72,
                         accuracy: 1.0,
                         classificationGatePassed: gate.classificationGatePassed,
                         similarGatePassed: gate.similarGatePassed,
                         withinBudget: gate.withinBudget,
                         releaseGatePassed: gate.releaseGatePassed,
                         budgetSeconds: 1500,
                         callBudget: 150,
                         durationSeconds: 120,
                         apiCalls: 144,
                         budgetStopReason: nil,
                         concurrency: 3,
                         progressWriteFailures: 0,
                         gateReasons: gate.gateReasons,
                         similar: similarity,
                         items: items)
    }

    func testOfflineGateBothPassStrictGreen() {
        let gate = evaluateGate(passedJudged: 72,
                                similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0))
        XCTAssertTrue(gate.classificationGatePassed)
        XCTAssertTrue(gate.similarGatePassed)
        XCTAssertTrue(gate.withinBudget)
        XCTAssertTrue(gate.releaseGatePassed)
        XCTAssertTrue(gate.gateReasons.isEmpty)
        XCTAssertNil(gate.failureMessage)
        XCTAssertFalse(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
    }

    func testOfflineGateClassificationAllCorrectSimilarZeroOfThreeStrictRed() {
        let gate = evaluateGate(passedJudged: 72,
                                similarity: makeSimilarityReport(matchedGroups: 0, crossFalseMatches: 0))
        XCTAssertTrue(gate.classificationGatePassed)
        XCTAssertFalse(gate.similarGatePassed)
        XCTAssertFalse(gate.releaseGatePassed)
        XCTAssertTrue(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
        XCTAssertEqual(gate.gateReasons.count, 1)
        XCTAssertTrue(gate.gateReasons[0].contains("② 相似组配对未达标"))
        XCTAssertTrue(gate.gateReasons[0].contains("同组命中 0/3"))
        XCTAssertTrue((gate.failureMessage ?? "").contains("② 相似组配对未达标"))
    }

    func testOfflineGateCrossGroupFalseMatchStrictRed() {
        let gate = evaluateGate(passedJudged: 72,
                                similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 1))
        XCTAssertTrue(gate.classificationGatePassed)
        XCTAssertFalse(gate.similarGatePassed)
        XCTAssertFalse(gate.releaseGatePassed)
        XCTAssertTrue(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
        XCTAssertEqual(gate.gateReasons.count, 1)
        XCTAssertTrue(gate.gateReasons[0].contains("跨组误配 1/12（要求 0）"))
        XCTAssertTrue(gate.gateReasons[0].contains("② 相似组配对未达标"))
    }

    func testOfflineGateClassificationBelowThresholdStrictRed() {
        let gate = evaluateGate(passedJudged: 68,
                                similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0))
        XCTAssertFalse(gate.classificationGatePassed)
        XCTAssertTrue(gate.similarGatePassed)
        XCTAssertFalse(gate.releaseGatePassed)
        XCTAssertTrue(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
        XCTAssertEqual(gate.gateReasons.count, 1)
        XCTAssertTrue(gate.gateReasons[0].contains("① 分类正确率 68/72"))
    }

    func testOfflineGateCallBudgetExceededStrictRed() {
        let gate = evaluateGate(passedJudged: 72,
                                similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0),
                                apiCalls: 151, callBudget: 150, budgetStopReason: "calls", withinBudget: false)
        XCTAssertTrue(gate.classificationGatePassed)
        XCTAssertTrue(gate.similarGatePassed)
        XCTAssertFalse(gate.withinBudget)
        XCTAssertFalse(gate.releaseGatePassed)
        XCTAssertTrue(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
        XCTAssertEqual(gate.gateReasons.count, 1)
        XCTAssertTrue(gate.gateReasons[0].contains("③ 预算不合规"))
        XCTAssertTrue(gate.gateReasons[0].contains("151/150"))
    }

    func testOfflineGateTimeBudgetExceededStrictRed() {
        let gate = evaluateGate(passedJudged: 72,
                                similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0),
                                apiCalls: 144, callBudget: 150, budgetStopReason: "time", withinBudget: false,
                                durationSeconds: 1600, budgetSeconds: 1500)
        XCTAssertTrue(gate.classificationGatePassed)
        XCTAssertTrue(gate.similarGatePassed)
        XCTAssertFalse(gate.withinBudget)
        XCTAssertFalse(gate.releaseGatePassed)
        XCTAssertTrue(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
        XCTAssertEqual(gate.gateReasons.count, 1)
        XCTAssertTrue(gate.gateReasons[0].contains("③ 预算不合规"))
        XCTAssertTrue(gate.gateReasons[0].contains("1600.0s"))
        XCTAssertTrue(gate.gateReasons[0].contains("25 分钟"))
    }

    func testOfflineGateFixturesMissingAndGroupCountStrictRed() {
        let fixtureGate = evaluateGate(passedJudged: 72,
                                       similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0),
                                       fixturesMissing: 2)
        XCTAssertFalse(fixtureGate.releaseGatePassed)
        XCTAssertTrue(fixtureGate.shouldFail(strict: true))
        XCTAssertFalse(fixtureGate.shouldFail(strict: false))
        XCTAssertTrue(fixtureGate.gateReasons.contains { $0.contains("④ 夹具不完整：缺失 2 张") })

        let groupGate = evaluateGate(passedJudged: 72,
                                     similarity: makeSimilarityReport(matchedGroups: 2, crossFalseMatches: 0,
                                                                      totalGroups: 2, crossPairs: 0))
        XCTAssertFalse(groupGate.similarGatePassed)
        XCTAssertFalse(groupGate.releaseGatePassed)
        XCTAssertTrue(groupGate.shouldFail(strict: true))
        XCTAssertFalse(groupGate.shouldFail(strict: false))
        XCTAssertTrue(groupGate.gateReasons[0].contains("相似组数 2≠3"))
        XCTAssertTrue(groupGate.gateReasons[0].contains("同组命中 2/2"))
    }

    func testOfflineBudgetActorChecksBeforeAndAfterCall() async {
        let start = Date(timeIntervalSince1970: 1_000)
        let callBudget = RealVisionBudget(startedAt: start, timeLimit: 10, maxCalls: 2)
        let first = await callBudget.beginCall(now: start)
        let second = await callBudget.beginCall(now: start.addingTimeInterval(2))
        let third = await callBudget.beginCall(now: start.addingTimeInterval(3))
        XCTAssertEqual(first, .allowed)
        XCTAssertEqual(second, .allowed)
        XCTAssertEqual(third, .callLimitReached)
        let callSnap = await callBudget.snapshot()
        XCTAssertEqual(callSnap.callsUsed, 2)
        XCTAssertEqual(callSnap.stopReason, "calls")

        let timeBudget = RealVisionBudget(startedAt: start, timeLimit: 10, maxCalls: 10)
        let allowed = await timeBudget.beginCall(now: start.addingTimeInterval(1))
        XCTAssertEqual(allowed, .allowed)
        let remainingAtOne = await timeBudget.remaining(now: start.addingTimeInterval(1))
        XCTAssertTrue(abs(remainingAtOne - 9) < 0.0001)
        let remainingAtFour = await timeBudget.remaining(now: start.addingTimeInterval(4))
        XCTAssertTrue(abs(remainingAtFour - 6) < 0.0001)
        await timeBudget.endCall(now: start.addingTimeInterval(11))
        let timeSnap = await timeBudget.snapshot()
        XCTAssertEqual(timeSnap.callsUsed, 1)
        XCTAssertEqual(timeSnap.stopReason, "time")
        let remainingAfterStop = await timeBudget.remaining(now: start.addingTimeInterval(6))
        XCTAssertTrue(abs(remainingAfterStop) < 0.0001)
        let refused = await timeBudget.beginCall(now: start.addingTimeInterval(12))
        XCTAssertEqual(refused, .timeLimitReached)

        // 外部中止（进度写入失败）：后续调用被拒绝并携带原因；剩余预算归零；不再增加调用计数。
        let abortBudget = RealVisionBudget(startedAt: start, timeLimit: 100, maxCalls: 5)
        let firstAllowed = await abortBudget.beginCall(now: start.addingTimeInterval(1))
        XCTAssertEqual(firstAllowed, .allowed)
        let remainingBeforeAbort = await abortBudget.remaining(now: start.addingTimeInterval(1))
        XCTAssertTrue(abs(remainingBeforeAbort - 99) < 0.0001)
        await abortBudget.abort(reason: "progress-write")
        let remainingAfterAbort = await abortBudget.remaining(now: start.addingTimeInterval(2))
        XCTAssertTrue(abs(remainingAfterAbort) < 0.0001)
        let aborted = await abortBudget.beginCall(now: start.addingTimeInterval(2))
        XCTAssertEqual(aborted, .aborted("progress-write"))
        let abortSnap = await abortBudget.snapshot()
        XCTAssertEqual(abortSnap.callsUsed, 1)
        XCTAssertEqual(abortSnap.stopReason, "progress-write")
    }

    func testOfflineApprovedEndpointsAndInputSanitization() {
        XCTAssertEqual(RealVisionEndpoints.approved["zhipu"], VisionProviderPreset.zhipu.baseURL)
        XCTAssertEqual(RealVisionEndpoints.approved["dashscope"], VisionProviderPreset.bailian.baseURL)
        XCTAssertEqual(RealVisionEndpoints.approved["ark"], VisionProviderPreset.doubao.baseURL)
        XCTAssertEqual(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: nil), VisionProviderPreset.zhipu.baseURL)
        XCTAssertEqual(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4/"),
                       VisionProviderPreset.zhipu.baseURL)
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://evil.example.com/v1"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "http://open.bigmodel.cn/api/paas/v4"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4?x=1"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "dashscope", override: VisionProviderPreset.zhipu.baseURL))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "unknown", override: nil))
        // baseURL 整串校验：拒绝换行/前后缀/空白/多斜杠/路径/查询/片段/明文
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4\n"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: " https://open.bigmodel.cn/api/paas/v4"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4 "))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4//"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4/extra"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4#frag"))
        XCTAssertNil(RealVisionEndpoints.approvedBaseURL(for: "zhipu", override: "https://open.bigmodel.cn/api/paas/v4\nhttps://evil.example.com"))
        XCTAssertTrue(RealVisionSanitize.isSafeModelName("glm-4v-flash"))
        XCTAssertTrue(RealVisionSanitize.isSafeModelName("qwen-vl-plus"))
        XCTAssertTrue(RealVisionSanitize.isSafeModelName("doubao-1-5-vision-pro-32k-250115"))
        XCTAssertTrue(RealVisionSanitize.isSafeModelName("ep-2024:1/2_x.y"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName(""))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("bad model/example/invalid"))
        // model 整串校验：拒绝换行/注入/前后缀/空白/非 ASCII/超长
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("glm-4v-flash\n"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("glm-4v-flash\nrm -rf /"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName(" glm-4v-flash"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("glm-4v-flash "))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("glm-4v-flash;rm"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("glm-4v-flash@example.invalid"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName("模型"))
        XCTAssertFalse(RealVisionSanitize.isSafeModelName(String(repeating: "a", count: 65)))
        XCTAssertTrue(RealVisionSanitize.isSafeModelName(String(repeating: "a", count: 64)))
        XCTAssertTrue(RealVisionSanitize.isSafeCommit("abc1234"))
        XCTAssertTrue(RealVisionSanitize.isSafeCommit("local"))
        XCTAssertTrue(RealVisionSanitize.isSafeCommit(String(repeating: "a", count: 40)))
        XCTAssertFalse(RealVisionSanitize.isSafeCommit("not-a-sha"))
        XCTAssertFalse(RealVisionSanitize.isSafeCommit("ABC1234"))
        XCTAssertFalse(RealVisionSanitize.isSafeCommit("abc1234\n"))
        XCTAssertFalse(RealVisionSanitize.isSafeCommit(" abc1234"))
        XCTAssertFalse(RealVisionSanitize.isSafeCommit("abc123"))
        XCTAssertFalse(RealVisionSanitize.isSafeCommit("local\n"))
        XCTAssertEqual(RealVisionSanitize.text("a\nb\tc"), "a b c")
        XCTAssertLessThanOrEqual(RealVisionSanitize.text(String(repeating: "长", count: 200), maxLength: 20).count, 21)
    }

    func testOfflineGateProgressWriteFailureStrictRed() {
        let gate = evaluateGate(passedJudged: 72,
                                similarity: makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0),
                                progressWriteFailures: 1)
        XCTAssertTrue(gate.classificationGatePassed)
        XCTAssertTrue(gate.similarGatePassed)
        XCTAssertTrue(gate.withinBudget)
        XCTAssertFalse(gate.releaseGatePassed)
        XCTAssertTrue(gate.shouldFail(strict: true))
        XCTAssertFalse(gate.shouldFail(strict: false))
        XCTAssertTrue(gate.gateReasons.contains { $0.contains("⑤ 运行完整性") })
        XCTAssertTrue((gate.failureMessage ?? "").contains("⑤ 运行完整性"))
    }

    func testOfflineReportWhitelistAndStrictSemantics() throws {
        let failSimilarity = makeSimilarityReport(matchedGroups: 0, crossFalseMatches: 0)
        let failGate = evaluateGate(passedJudged: 72, similarity: failSimilarity)
        let passSimilarity = makeSimilarityReport(matchedGroups: 3, crossFalseMatches: 0)
        let passGate = evaluateGate(passedJudged: 72, similarity: passSimilarity)
        let items = [makeItemReport(),
                     makeItemReport(file: "inspiration/灵感_夏_蓝_01.jpg", folder: "inspiration",
                                    expected: "look", actual: "look")]

        // strict=1 + 相似失败：报告分列两道门槛，总 gate 未过，Markdown 写明测试失败。
        let strictFail = makeReport(strict: true, partial: false, similarity: failSimilarity, gate: failGate, items: items)
        let jsonData = try RealVisionReportIO.encoder().encode(strictFail)
        let json = String(data: jsonData, encoding: .utf8) ?? ""
        for key in ["\"classificationGatePassed\"", "\"similarGatePassed\"", "\"releaseGatePassed\"",
                    "\"partial\"", "\"commit\"", "\"callBudget\"", "\"budgetStopReason\"", "\"progressWriteFailures\"",
                    "\"similar\"", "\"items\""] {
            XCTAssertTrue(json.contains(key), "JSON 缺少字段 \(key)")
        }
        for forbidden in ["modelSummary", "\"aSummary\"", "\"bSummary\"", "模型输出"] {
            XCTAssertFalse(json.contains(forbidden), "报告不应包含非白名单字段/模型原文：\(forbidden)")
        }
        let decoded = try JSONDecoder().decode(RealVisionReport.self, from: jsonData)
        XCTAssertEqual(decoded.schemaVersion, 3)
        XCTAssertNil(decoded.budgetStopReason)
        XCTAssertEqual(decoded.progressWriteFailures, 0)
        XCTAssertTrue(decoded.classificationGatePassed)
        XCTAssertFalse(decoded.similarGatePassed)
        XCTAssertFalse(decoded.releaseGatePassed)
        XCTAssertTrue(decoded.similar.blocking)
        let mdStrict = RealVisionMarkdown.render(report: strictFail)
        XCTAssertTrue(mdStrict.contains("白名单脱敏字段"))
        XCTAssertTrue(mdStrict.contains("门槛 ① 分类正确率"))
        XCTAssertTrue(mdStrict.contains("门槛 ② 相似组配对"))
        XCTAssertTrue(mdStrict.contains("门槛 ③ 时限与调用预算"))
        XCTAssertTrue(mdStrict.contains("门槛 ⑤ 运行完整性"))
        XCTAssertTrue(mdStrict.contains("总发版门槛（① 分类 且 ② 相似组 且 ③ 预算 且 ④ 夹具完整 且 ⑤ 运行完整性）：❌ 未通过"))
        XCTAssertTrue(mdStrict.contains("strict=`1` → 测试失败（XCTFail / 非零退出）"))
        XCTAssertTrue(mdStrict.contains("② 相似组配对未达标"))
        XCTAssertFalse(mdStrict.contains("模型输出（摘要）"))
        XCTAssertFalse(mdStrict.contains("不拦测试"))

        // strict=0 + 相似失败：报告仍标未通过，但只出报告不判红。
        let nonStrictFail = makeReport(strict: false, partial: false, similarity: failSimilarity, gate: failGate, items: items)
        let mdNonStrict = RealVisionMarkdown.render(report: nonStrictFail)
        XCTAssertTrue(mdNonStrict.contains("总发版门槛（① 分类 且 ② 相似组 且 ③ 预算 且 ④ 夹具完整 且 ⑤ 运行完整性）：❌ 未通过"))
        XCTAssertTrue(mdNonStrict.contains("strict=`0` → 只出报告，不判红"))

        // 两项都过：总 gate 通过。
        let strictPass = makeReport(strict: true, partial: false, similarity: passSimilarity, gate: passGate, items: items)
        let mdPass = RealVisionMarkdown.render(report: strictPass)
        XCTAssertTrue(mdPass.contains("总发版门槛（① 分类 且 ② 相似组 且 ③ 预算 且 ④ 夹具完整 且 ⑤ 运行完整性）：✅ 通过"))
        XCTAssertTrue(mdPass.contains("strict=`1` → 测试通过"))

        // partial 报告：标明运行中，且 releaseGatePassed=false（校验步骤会拒绝 partial）。
        let partialGate = RealVisionGateResult(classificationGatePassed: false, similarGatePassed: false,
                                               withinBudget: false, releaseGatePassed: false,
                                               gateReasons: ["运行中：部分结果"], failureMessage: "运行中")
        var partialReport = makeReport(strict: true, partial: true, similarity: failSimilarity, gate: partialGate, items: items)
        partialReport.passedJudged = 0
        let mdPartial = RealVisionMarkdown.render(report: partialReport)
        XCTAssertTrue(mdPartial.contains("partial=true"))
        XCTAssertTrue(mdPartial.contains("总发版门槛（① 分类 且 ② 相似组 且 ③ 预算 且 ④ 夹具完整 且 ⑤ 运行完整性）：❌ 未通过"))

        // 密钥泄漏自检：报告/备注出现密钥（构造样例）时 containsSecret=true 且 writeReport 拒绝写出。
        let leakItem = makeItemReport(pass: false, reasons: ["样例"], notes: ["leaked offline-test-key-12345"])
        let leakReport = makeReport(strict: true, partial: false, similarity: passSimilarity, gate: passGate, items: [leakItem])
        XCTAssertTrue(RealVisionReportIO.containsSecret(report: leakReport, secret: "offline-test-key-12345"))
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rv-offline-secret-" + UUID().uuidString.lowercased(), isDirectory: true)
        XCTAssertThrowsError(try RealVisionReportIO.writeReport(leakReport, to: dir, apiKey: "offline-test-key-12345"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(RealVisionReportIO.reportJSONName).path))

        // 正常写出 + 读回（不泄漏时）。
        let okDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rv-offline-ok-" + UUID().uuidString.lowercased(), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: okDir) }
        try RealVisionReportIO.writeReport(strictPass, to: okDir, apiKey: "offline-test-key-12345")
        XCTAssertTrue(FileManager.default.fileExists(atPath: okDir.appendingPathComponent(RealVisionReportIO.reportJSONName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: okDir.appendingPathComponent(RealVisionReportIO.reportMDName).path))
        let readBack = try JSONDecoder().decode(RealVisionReport.self,
                                                from: try Data(contentsOf: okDir.appendingPathComponent(RealVisionReportIO.reportJSONName)))
        XCTAssertTrue(readBack.releaseGatePassed)
        XCTAssertFalse(RealVisionReportIO.containsSecret(report: readBack, secret: "offline-test-key-12345"))
        // 状态写入失败必须抛错（不得静默）；用「路径已被文件占用」模拟不可写。
        let blockedPath = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rv-offline-blocked-" + UUID().uuidString.lowercased())
        defer { try? FileManager.default.removeItem(at: blockedPath) }
        try Data("block".utf8).write(to: blockedPath)
        let status = RealVisionStatus.from(report: strictPass, status: "completed")
        XCTAssertThrowsError(try RealVisionReportIO.writeStatus(status, to: blockedPath))
    }
}
