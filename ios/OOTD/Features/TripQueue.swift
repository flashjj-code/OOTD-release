/// 只把正在处理的移除交给打包引擎。预览还要隐藏排队中的封面。
struct TripQueue {
    enum Action: Equatable {
        case generate, replace, refresh, pick([String]), remove(Set<String>)

        func ordered(from current: [String]) -> [String]? {
            switch self {
            case .generate, .replace: return nil
            case .refresh: return current
            case .pick(let ids): return ids
            case .remove(let ids): return current.filter { !ids.contains($0) }
            }
        }
    }

    private(set) var active: Action?
    private var waiting = [String]()
    private(set) var failedRemovals = Set<String>()
    var failedAction: Action?

    var hasFailure: Bool { failedAction != nil || !failedRemovals.isEmpty }
    var canRemove: Bool {
        if case .remove = active { return true }
        return active == nil
    }

    func preview(from current: [String]) -> [String]? {
        switch active {
        case .pick(let ids): return ids
        case .remove(let ids): return current.filter { !ids.contains($0) && !waiting.contains($0) }
        default: return nil
        }
    }

    mutating func submit(_ action: Action, current: [String]) {
        if case .remove(let ids) = action {
            guard canRemove else { return }
            let visible = preview(from: current) ?? current
            let requested = visible.filter(ids.contains)
            guard !requested.isEmpty else { return }
            if active == nil { active = .remove(Set(requested)) }
            else { waiting.append(contentsOf: requested) }
        } else {
            guard active == nil else { return }
            failedAction = nil
            active = action
        }
    }

    /// 重试只排除仍在当前方案中的失败项，保留后来新增的封面及其顺序。
    mutating func retry(from current: [String]) -> Action? {
        guard active == nil else { return nil }
        failedRemovals.formIntersection(current)
        if let failedAction { return failedAction }
        return failedRemovals.isEmpty ? nil : .remove(failedRemovals)
    }

    mutating func finish(success: Bool, current: [String]) {
        guard let action = active else { return }
        active = nil
        if case .remove(let ids) = action {
            if success { failedRemovals.subtract(ids) }
            else { failedRemovals.formUnion(ids) }
        } else if success {
            failedRemovals.removeAll()
        } else {
            failedAction = action
        }
        failedRemovals.formIntersection(current)
        waiting.removeAll { !current.contains($0) }
        if !waiting.isEmpty { active = .remove([waiting.removeFirst()]) }
    }

    mutating func cancel() {
        active = nil
        waiting.removeAll()
    }
}
