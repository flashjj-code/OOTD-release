import Foundation

/// 验收夹具取图（纯 Foundation，本机 harness 会直接编译它跑证据）。
///
/// 复审 ⑤：**目录/文件异常必须明确失败**——不许静默回退条纹占位图，也不许换成别的前缀图。
/// 6.5 锁定的三张：`multi` = `group_01.jpg`（group/add_03）、`multi-delete` = `group_02.jpg`
/// （group/delete_01）、`border` = `border_01.jpg`。
enum FixtureLibrary {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case missingDirectory(String)
        case notADirectory(String)
        case noFixtures(prefix: String)
        case missingFile(String)
        case unreadableFile(String)

        var description: String {
            switch self {
            case let .missingDirectory(path): return "验收夹具目录不可用：\(path)"
            case let .notADirectory(path): return "验收夹具路径不是目录：\(path)"
            case let .noFixtures(prefix): return "验收夹具目录里没有 \(prefix)*.jpg"
            case let .missingFile(name): return "缺少验收夹具 \(name)（6.5 指定的锁图，不能换成别的图）"
            case let .unreadableFile(name): return "验收夹具 \(name) 读不到或为空"
            }
        }
    }

    /// UI 测试通过 `launchEnvironment` 传进来的夹具目录。
    static let environmentKey = "OOTD_ACCEPTANCE_FIXTURES"

    /// 6.5 锁定的夹具文件名。
    static func pinnedNames(for scenario: String?) -> [String] {
        switch scenario {
        case "multi": return ["group_01.jpg"]
        case "multi-delete": return ["group_02.jpg"]
        case "border": return ["border_01.jpg"]
        default: return []
        }
    }

    /// 验收场景 → fixtures 文件名前缀（规格 6.5）。
    static func prefix(for scenario: String?) -> String {
        switch scenario {
        case "look", "retry", "slow": return "insp_"
        case "split", "split-retry", "multi", "multi-delete": return "group_"
        case "border": return "border_"
        default: return "item_"
        }
    }

    /// 读真实 JPEG 字节：锁图优先（缺文件直接失败），否则按前缀排序循环取用。
    static func photos(_ count: Int,
                       scenario: String?,
                       directory: String?,
                       fileManager: FileManager = .default) throws -> [Data] {
        guard count > 0 else { return [] }
        guard let directory = directory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !directory.isEmpty else {
            throw Failure.missingDirectory("\(environmentKey) 未设置")
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory, isDirectory: &isDirectory) else {
            throw Failure.missingDirectory(directory)
        }
        guard isDirectory.boolValue else { throw Failure.notADirectory(directory) }
        guard let entries = try? fileManager.contentsOfDirectory(atPath: directory) else {
            throw Failure.missingDirectory(directory + "（目录读不到）")
        }

        let pinned = pinnedNames(for: scenario)
        let names: [String]
        if pinned.isEmpty {
            let matched = entries
                .filter { $0.hasPrefix(prefix(for: scenario)) && $0.lowercased().hasSuffix(".jpg") }
                .sorted()
            guard !matched.isEmpty else { throw Failure.noFixtures(prefix: prefix(for: scenario)) }
            names = matched
        } else {
            for name in pinned where !entries.contains(name) { throw Failure.missingFile(name) }
            names = pinned
        }

        var result = [Data]()
        for index in 0..<count {
            let name = names[index % names.count]
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(name)),
                  !data.isEmpty else {
                throw Failure.unreadableFile(name)
            }
            result.append(data)
        }
        return result
    }
}