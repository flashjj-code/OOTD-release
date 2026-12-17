import Foundation

// MARK: - 去向与来源（纯值类型）

/// 入库去向：只由当前页面决定（灵感页 → 灵感库，衣橱页 → 衣橱）。
///
/// 唯一例外是用户在 sheet 里显式点「拆多件」：那时保存路径改到衣橱并有 toast 说明（B9）。
enum IngestDestination: String, Equatable, Sendable {
    case look
    case wardrobe

    /// 入库 sheet 顶部的小标题。
    var title: String { self == .look ? "存进灵感库" : "存进衣橱" }

    /// 保存去哪：拆多件（multi）一定进衣橱，其余跟随页面去向。
    func savesToWardrobe(mode: String) -> Bool { self == .wardrobe || mode == "multi" }
}

/// 「拆多件」开关的来源形态：关掉开关时回到来源，不能一律掉回单品（灵感页来的要回灵感表单）。
enum SplitOrigin: String, Equatable, Sendable {
    case look
    case quick
    case single

    /// 对应的入库表单形态（`Ingest.mode`）。
    var mode: String { rawValue }
}

// MARK: - 原稿快照

/// 拆多件往返的完整原稿快照（复审 ①/②）。
///
/// 只装「按形态记住的原稿」，不碰网络与界面；识别失败过的形态必须 `invalidate`，
/// 避免关掉再打开时还原一份失败/过期的脏数据（那样重试就永远拿不到新结果）。
struct SplitWorkspace<Draft> {
    private var snapshots: [String: [Draft]] = [:]

    func has(_ mode: String) -> Bool { snapshots[mode] != nil }

    func snapshot(_ mode: String) -> [Draft]? { snapshots[mode] }

    /// 记下某形态的完整原稿（同一形态再次进入时以最新编辑为准）。
    mutating func stash(_ drafts: [Draft], mode: String) {
        guard !mode.isEmpty else { return }
        snapshots[mode] = drafts
    }

    /// 丢掉某形态的缓存（例如拆多件识别失败后的脏快照）。
    mutating func invalidate(_ mode: String) {
        snapshots[mode] = nil
    }

    mutating func removeAll() {
        snapshots.removeAll()
    }

    var keys: Set<String> { Set(snapshots.keys) }
}

// MARK: - 拆多件开关规则

/// 拆多件开关的决策结果：`Ingest` 只负责执行，本机 harness 直接跑这些规则拿证据。
struct SplitSwitchPlan: Equatable {
    /// 目标形态（空 = 什么都不做）。
    var targetMode = ""
    /// 是否先把当前形态的原稿存快照。
    var stashCurrent = false
    /// 目标形态要不要现场识别（无缓存）。
    var needsRecognition = false
    /// 目标形态有缓存，直接还原（不重新识别、不覆盖编辑）。
    var useCachedSnapshot = false
    /// 需要丢掉的脏缓存 key（如失败过的 multi）。
    var invalidateSnapshot: String?
    /// 切换后的来源；nil = 清空（回到页面去向）。
    var origin: SplitOrigin?
    var toast: String?
    /// 非空 = 明确阻断，只提示、不改任何状态（例如识图未开启却要点拆多件）。
    var blockedNotice: String?
    var savesToWardrobe = false

    static let noop = SplitSwitchPlan()
}

/// 入库流程的纯规则（无 UI / 无存储依赖，harness 可直跑）。
enum IngestFlowRules {
    /// 识图未开启时的提示：**不算识别失败**，直接进手动表单、不弹窗（B9 第 6 点）。
    static let manualHint = "识图未开启，请在设置里开启识图"

    /// 连线/高亮停留时长（秒）：验收要求 0.3s 内出现、2.5s 内消失。
    static let lineHold: TimeInterval = 2
    static let lineAppearLimit: TimeInterval = 0.3
    static let lineDisappearLimit: TimeInterval = 2.5

    /// 加号所在页 → 去向（tab 0 = 灵感库，1 = 衣橱）。
    static func destination(forTab tab: Int) -> IngestDestination { tab == 1 ? .wardrobe : .look }

    /// 连线目标（0 = 灵感库，1 = 衣橱）与当前页一致；nil 仅代表没有底栏。
    static func lineDestination(forTab tab: Int) -> Int { tab == 1 ? 1 : 0 }

    /// sheet 顶部小标题：拆多件时保存去向是衣橱，标题也得跟着变。
    static func destinationTitle(destination: IngestDestination, mode: String) -> String {
        destination.savesToWardrobe(mode: mode)
            ? IngestDestination.wardrobe.title
            : IngestDestination.look.title
    }

    /// D06：识别中/保存中禁止关闭（关闭按钮的 disabled 条件）。
    static func canClose(preparing: Bool, saving: Bool) -> Bool { !preparing && !saving }

    /// 失败即弹「重新识别 / 放弃识别」，不看失败次数（复审 ③）。
    static func retryDialogTitle(recognitionFailed: Bool) -> String? {
        recognitionFailed ? "识别失败" : nil
    }

    /// 失败对话框的两个出口。
    static let retryDialogActions = ["重新识别", "放弃识别"]

    /// 放弃识别后进哪种手动表单。
    static func manualFormMode(destination: IngestDestination) -> String {
        destination == .look ? "look" : "quick"
    }

    /// 保存成功后哪些状态要清（来源/提示/快照）；失败时一个都不清（复审 ①）。
    struct SaveOutcome: Equatable {
        var clearSnapshots = false
        var clearOrigin = false
        var clearHint = false
        var keepsDraft = true
    }

    static func saveOutcome(success: Bool) -> SaveOutcome {
        if success {
            return SaveOutcome(clearSnapshots: true, clearOrigin: true, clearHint: true, keepsDraft: false)
        }
        return SaveOutcome(clearSnapshots: false, clearOrigin: false, clearHint: false, keepsDraft: true)
    }

    // MARK: - 验收失败注入（U13）

    /// 验收保存失败注入的解析结果（纯值类型，映射到 `CaptureService.FaultInjection` 由 App 侧完成）。
    struct AcceptanceSaveFailureSpec: Equatable {
        enum Step: String, Equatable {
            /// 落盘中途失败（第二件 stage 抛存储错误）。
            case stage
            /// 插库失败（第二件 insert 抛存储错误）。
            case insert
        }

        var step: Step
        /// 0 起的件下标：默认 1 = 第二件。
        var pieceIndex: Int
    }

    /// 环境变量名（与 P7 U13 的 `SaveFailureInjection` 约定一致）。
    static let saveFailureKindKey = "OOTD_ACCEPTANCE_SAVE_FAIL_KIND"
    static let saveFailureAtKey = "OOTD_ACCEPTANCE_SAVE_FAIL_AT"

    /// 纯解析：**只有验收模式**才可能注入；`kind` 只认 `stage`/`insert`（大小写不敏感、去空白）；
    /// `at` 缺省 1（第二件），非整数或负数视为非法、不注入。
    static func saveFailureInjection(kind: String?,
                                     at: String?,
                                     isAcceptanceMode: Bool) -> AcceptanceSaveFailureSpec? {
        guard isAcceptanceMode else { return nil }
        let normalized = (kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let step = AcceptanceSaveFailureSpec.Step(rawValue: normalized) else { return nil }
        let rawIndex = (at ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let index: Int
        if rawIndex.isEmpty {
            index = 1
        } else if let parsed = Int(rawIndex), parsed >= 0 {
            index = parsed
        } else {
            return nil
        }
        return AcceptanceSaveFailureSpec(step: step, pieceIndex: index)
    }

    /// 拆多件开关决策（纯函数）。
    ///
    /// - 从 multi 关掉：回到 `splitOrigin`；若拆多件识别失败过，丢掉 multi 缓存，下次开启必须重新识别；
    /// - 从 look/quick/single 打开：有缓存直接还原；没缓存但识图关着 → **明确阻断**（不改状态）；
    /// - 多张图形态不支持拆多件（`singlePhoto == false` → noop）。
    static func toggleSplit(mode currentMode: String,
                            splitOrigin: SplitOrigin?,
                            singlePhoto: Bool,
                            hasService: Bool,
                            multiRecognitionFailed: Bool,
                            hasCache: (String) -> Bool) -> SplitSwitchPlan {
        guard ["look", "quick", "single", "multi"].contains(currentMode) else { return .noop }

        if currentMode == "multi" {
            let origin = splitOrigin ?? (singlePhoto ? .quick : .single)
            let cached = hasCache(origin.mode)
            return SplitSwitchPlan(targetMode: origin.mode,
                                   stashCurrent: true,
                                   needsRecognition: !cached,
                                   useCachedSnapshot: cached,
                                   invalidateSnapshot: multiRecognitionFailed ? "multi" : nil,
                                   origin: nil,
                                   toast: origin == .look ? "将存为灵感" : nil,
                                   blockedNotice: nil,
                                   savesToWardrobe: origin != .look)
        }

        guard singlePhoto else { return .noop }
        if hasCache("multi") {
            return SplitSwitchPlan(targetMode: "multi",
                                   stashCurrent: true,
                                   needsRecognition: false,
                                   useCachedSnapshot: true,
                                   invalidateSnapshot: nil,
                                   origin: SplitOrigin(rawValue: currentMode),
                                   toast: "将存进衣橱",
                                   blockedNotice: nil,
                                   savesToWardrobe: true)
        }
        guard hasService else {
            return SplitSwitchPlan(blockedNotice: manualHint)
        }
        return SplitSwitchPlan(targetMode: "multi",
                               stashCurrent: true,
                               needsRecognition: true,
                               useCachedSnapshot: false,
                               invalidateSnapshot: nil,
                               origin: SplitOrigin(rawValue: currentMode),
                               toast: "将存进衣橱",
                               blockedNotice: nil,
                               savesToWardrobe: true)
    }
}

// MARK: - 连线形态

/// 底栏加号连线形态（复审 ③/④，纯值类型）：
/// **只有真的画出线才报 `line`**；缺锚点或系统开了「减少动态效果」一律报 `highlight`，
/// 两种形态共用同一个 `add-photos-line` 标识符。
struct AddPhotosLineState: Equatable {
    /// 0 = 灵感库，1 = 衣橱。
    var destination: Int
    /// 加号与目标标签的锚点是否都拿得到（拿不到就只能高亮）。
    var hasAnchors: Bool
    /// 系统「减少动态效果」是否开启。
    var reduceMotion: Bool

    var drawsLine: Bool { hasAnchors && !reduceMotion }
    var accessibilityValue: String { drawsLine ? "line" : "highlight" }
    var label: String { destination == 1 ? "将存入衣橱" : "将存入灵感库" }
}
