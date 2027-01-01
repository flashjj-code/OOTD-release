import Foundation

/// 位置在整次选图期间固定。任务凭据只在当前尝试有效，到期时先作废再取消。
struct LookQueue {
    enum Phase: Equatable {
        case waiting, loading, loadFailed, queued, recognizing, failed(String), ready
        var loadingImage: Bool { self == .waiting || self == .loading }
        var finished: Bool {
            switch self {
            case .loadFailed, .failed, .ready: return true
            default: return false
            }
        }
    }
    struct Row: Identifiable {
        let id: Int
        var phase = Phase.waiting
        var retries = 0
        var attempt: UUID?
    }
    var rows = [Row]()
    var loading: Bool { rows.contains { $0.phase.loadingImage } }
    var busy: Bool { rows.contains { !$0.phase.finished } }
    var completed: Int {
        let load = loading
        return rows.filter { load ? !$0.phase.loadingImage : $0.phase.finished }.count
    }
    subscript(_ id: Int) -> Phase? {
        rows.first { $0.id == id }?.phase
    }
    mutating func set(_ id: Int, _ phase: Phase) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].phase = phase
        rows[i].attempt = nil
    }
    mutating func retry(_ id: Int) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        switch rows[i].phase {
        case .loadFailed: rows[i].phase = .waiting
        case .failed: rows[i].phase = .queued
        default: return
        }
        rows[i].retries = 0
    }
    mutating func take(width: Int) -> Row? {
        let load = loading
        let running: Phase = load ? .loading : .recognizing
        guard rows.filter({ $0.phase == running }).count < (load ? 1 : width),
              let i = rows.firstIndex(where: { $0.phase == (load ? .waiting : .queued) }) else { return nil }
        rows[i].attempt = UUID()
        rows[i].phase = running
        return rows[i]
    }
    func owns(_ row: Row) -> Bool {
        row.attempt != nil && rows.contains { $0.id == row.id && $0.attempt == row.attempt }
    }
    mutating func interrupt(networkFailure: String = "识别失败［网络］") {
        for i in rows.indices where rows[i].attempt != nil {
            let load = rows[i].phase == .loading
            rows[i].attempt = nil
            if rows[i].retries < 2 {
                rows[i].retries += 1
                rows[i].phase = load ? .waiting : .queued
            } else {
                rows[i].phase = load ? .loadFailed : .failed(networkFailure)
            }
        }
    }
}
