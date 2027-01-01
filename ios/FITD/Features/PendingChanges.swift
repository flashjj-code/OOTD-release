import Foundation

/// 已提交的数据保留在原数据源，界面只叠加每个对象最后一次待写的值。
struct PendingChanges<Value> {
    private var entries = [String: (UUID, Value)]()
    subscript(_ key: String) -> Value? { entries[key]?.1 }
    var isEmpty: Bool { entries.isEmpty }
    mutating func begin(_ key: String, _ value: Value) -> UUID {
        let token = UUID()
        entries[key] = (token, value)
        return token
    }
    @discardableResult mutating func finish(_ key: String, _ token: UUID) -> Bool {
        guard entries[key]?.0 == token else { return false }
        entries[key] = nil
        return true
    }
}
