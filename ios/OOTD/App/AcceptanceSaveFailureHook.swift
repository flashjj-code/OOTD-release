import Foundation

/// 验收模式专用的「保存失败注入」钩子（P7 U13）。
///
/// P7 的 `U13 第二件写入失败后重试` 通过启动环境变量约定：
/// - `OOTD_ACCEPTANCE_SAVE_FAIL_KIND` = `stage`（落盘中途失败）或 `insert`（插库失败）；
/// - `OOTD_ACCEPTANCE_SAVE_FAIL_AT` = 0 起的件下标，缺省 1（第二件）。
///
/// 只有 **DEBUG 模拟器 + 验收模式**（`AcceptanceFixture.scenario != nil`）才读取这两个变量，
/// 且**本次启动第一次保存才生效**：第一次 `consume()` 后即作废，失败重试不会再被注入。
/// 正常使用、未设置变量、非验收启动一律返回 nil，对线上零影响。
enum AcceptanceSaveFailureHook {
    static let kindKey = IngestFlowRules.saveFailureKindKey
    static let atKey = IngestFlowRules.saveFailureAtKey

    #if DEBUG && targetEnvironment(simulator)
    /// 本次启动是否已经取过一次注入（不论环境变量是否配置，第一次保存即消耗）。
    @MainActor private static var consumed = false
    #endif

    /// 取一次注入（一次性）：返回 `nil` 表示本次保存不注入。
    @MainActor
    static func consume() -> CaptureService.FaultInjection? {
        #if DEBUG && targetEnvironment(simulator)
        return resolve(environment: ProcessInfo.processInfo.environment,
                       isAcceptanceMode: AcceptanceFixture.scenario != nil,
                       consumed: &consumed)
        #else
        return nil
        #endif
    }

    /// 可注入版本（生产由 `consume()` 传真实环境与本进程状态；单测用它锁「仅验收模式 + 一次性」语义）。
    ///
    /// 语义：无论是否配置环境变量，**第一次调用就消耗**（`consumed = true`），
    /// 保证失败重试、后续保存都不会再被注入。
    @MainActor
    static func resolve(environment: [String: String],
                        isAcceptanceMode: Bool,
                        consumed: inout Bool) -> CaptureService.FaultInjection? {
        guard !consumed else { return nil }
        consumed = true
        guard let spec = IngestFlowRules.saveFailureInjection(kind: environment[kindKey],
                                                              at: environment[atKey],
                                                              isAcceptanceMode: isAcceptanceMode)
        else { return nil }
        return fault(from: spec)
    }

    /// 解析结果 → `CaptureService` 注入（纯映射，单测直接锁 step/下标）。
    static func fault(from spec: IngestFlowRules.AcceptanceSaveFailureSpec) -> CaptureService.FaultInjection {
        switch spec.step {
        case .stage:
            return CaptureService.FaultInjection(step: .stage, index: spec.pieceIndex)
        case .insert:
            return CaptureService.FaultInjection(step: .insert, index: spec.pieceIndex)
        }
    }
}
