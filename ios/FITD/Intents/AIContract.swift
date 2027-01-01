import Foundation

typealias AIObject = [String: Any]

struct AIFailure: LocalizedError {
    let code: String
    let message: String
    var groups: [String]?
    var errorDescription: String? { "[\(code)] \(message)" }

    init(_ code: String, _ message: String, groups: [String]? = nil) {
        self.code = code
        self.message = message
        self.groups = groups
    }

    static var invalid: Self { Self("invalid_parameter", AppLanguage.text("参数不正确")) }
    static var missing: Self { Self("not_found", AppLanguage.text("找不到指定记录")) }
    static var storage: Self { Self("storage_failed", AppLanguage.text("无法访问本地存储")) }
    static var vision: Self { Self("vision_failed", AppLanguage.text("识图失败")) }
    static var timeout: Self { Self("vision_failed", AppLanguage.text("识别超时")) }

    static func map(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        guard let error = error as? AppFailure else { return .storage }
        switch error {
        case .conflict, .invalid: return Self("invalid_parameter", error.message)
        case .exists: return Self("already_exists", error.message)
        case .notFound: return .missing
        case .network, .vision: return .vision
        case .storage: return .storage
        }
    }
}

struct AIContract {
    let json: String
    let message: String

    init(_ action: String, _ message: String, data: AIObject? = nil, error: String? = nil) throws {
        var object: AIObject = ["ok": error == nil, "apiVersion": 1, "intent": "ootd." + action, "message": message]
        object["data"] = data
        object["error"] = error
        self.message = message
        json = String(decoding: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
    }
}
