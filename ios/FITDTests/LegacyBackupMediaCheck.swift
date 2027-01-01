import Foundation
#if canImport(OOTD)
@testable import OOTD
#endif

enum LegacyBackupMediaCheck {
    enum Failure: Error, Equatable {
        case paths(missing: Set<String>, extra: Set<String>)
        case bytes(String)
    }

    static func references(in data: BackupData) -> Set<String> {
        let items = data.wardrobeItems.flatMap {
            [$0.originalImagePath, $0.previewImagePath, $0.thumbImagePath, $0.cutoutImagePath ?? ""]
        }
        let looks = data.looks.flatMap { [$0.coverImagePath, $0.previewImagePath, $0.thumbImagePath] }
        return Set((items + looks).filter { !$0.isEmpty })
    }

    static func verify(root: URL, against original: URL, paths: Set<String>) throws {
        let media = root.appendingPathComponent("Media", isDirectory: true)
        var actual = Set<String>()
        if FileManager.default.fileExists(atPath: media.path) {
            try listFiles(in: media, relative: "Media", into: &actual)
        }
        guard actual == paths else {
            throw Failure.paths(missing: paths.subtracting(actual), extra: actual.subtracting(paths))
        }
        for path in paths.sorted() {
            let restored = try Data(contentsOf: root.appendingPathComponent(path))
            let expected = try Data(contentsOf: original.appendingPathComponent(path))
            guard restored == expected else { throw Failure.bytes(path) }
        }
    }

    private static func listFiles(in folder: URL, relative: String, into files: inout Set<String>) throws {
        let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        for child in children {
            let path = relative + "/" + child.lastPathComponent
            if try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try listFiles(in: child, relative: path, into: &files)
            } else {
                files.insert(path)
            }
        }
    }

    // Mutate only the isolated second restore. The originals are read-only.
    static func checkNegativeCases(root: URL, original: URL, paths: Set<String>) throws -> [Failure] {
        guard let path = paths.sorted().first else {
            throw Failure.paths(missing: [], extra: [])
        }
        let destination = root.appendingPathComponent(path)
        let bytes = try Data(contentsOf: destination)
        defer { try? bytes.write(to: destination, options: .atomic) }

        try FileManager.default.removeItem(at: destination)
        let missing = try rejection(root: root, original: original, paths: paths)
        var incorrect = bytes
        incorrect.append(0)
        try incorrect.write(to: destination, options: .atomic)
        let wrong = try rejection(root: root, original: original, paths: paths)
        try bytes.write(to: destination, options: .atomic)
        try verify(root: root, against: original, paths: paths)
        return [missing, wrong].compactMap { $0 }
    }

    private static func rejection(root: URL, original: URL, paths: Set<String>) throws -> Failure? {
        do {
            try verify(root: root, against: original, paths: paths)
            return nil
        } catch let failure as Failure {
            return failure
        }
    }
}
