import Foundation
import Observation

/// 只生成手选清单。最终移出仍由上层确认后提交。
@MainActor
@Observable
final class PhotoDeleteBatch {
    struct Row: Equatable {
        let piece: RecognizedPiece
        fileprivate(set) var candidates: [String]
        fileprivate(set) var selected: String?
    }
    enum State: Equatable {
        case waiting
        case recognizing
        case failed(VisionFailureStage)
        case ready([Row])
    }

    private var images: [Data]
    private let items: [WardrobeItem]
    private let service: VisionService
    private(set) var states: [State]
    private(set) var busy = false
    private(set) var extra: [[String]] = []
    private(set) var manual: [[String]] = []

    private(set) var total = 0
    private(set) var completed = 0
    private(set) var retried = Set<Int>()

    func showsManual(_ index: Int) -> Bool {
        switch states[index] {
        case .waiting, .recognizing: return retried.contains(index)
        case .ready, .failed: return true
        }
    }

    init?(images: [Data], items: [WardrobeItem], service: VisionService) {
        guard (1...5).contains(images.count) else { return nil }
        // 其它云端预设仍走既有 PhotoDeleteFlow，不能静默改变候选或选中策略。
        if let cloud = service as? CloudVisionClient, !cloud.usesPresetRouting { return nil }
        self.images = images
        self.items = items
        self.service = service
        extra = Array(repeating: [], count: images.count)
        manual = Array(repeating: [], count: images.count)
        states = Array(repeating: .waiting, count: images.count)
    }

    func run() async {
        guard !busy else { return }
        total = states.filter { $0 == .waiting }.count
        completed = 0
        busy = true
        defer { busy = false }
        while let index = states.firstIndex(of: .waiting) {
            guard !Task.isCancelled else { return }
            await recognize(index)
            if !Task.isCancelled { completed += 1 }
        }
    }

    func retry(_ index: Int, replacing image: Data? = nil) async {
        guard states.indices.contains(index), case .failed = states[index], !Task.isCancelled else { return }
        if let image { images[index] = image }
        retried.insert(index)
        if busy { total += 1 }
        states[index] = .waiting
        await run()
    }

    private func recognize(_ index: Int) async {
        let prior = states[index]
        states[index] = .recognizing
        guard !images[index].isEmpty else { states[index] = .failed(.parse); return }
        let pieces = await service.recognizeMulti(imageData: images[index])
        guard !Task.isCancelled else { states[index] = prior; return }
        guard let pieces, !pieces.isEmpty else {
            states[index] = .failed(service.lastFailureStage)
            return
        }
        states[index] = .ready(pieces.map { piece in
            let ranked = PhotoCandidateRanking.rank(piece, items: items, rawColor: piece.rawColorName)
            return Row(piece: piece, candidates: ranked.prefix(15).map { $0.item.id })
        })
    }

    func select(photo: Int, row: Int, itemID: String?) {
        guard states.indices.contains(photo), case .ready(var rows) = states[photo],
              rows.indices.contains(row) else { return }
        if let itemID, !rows[row].candidates.contains(itemID) { return }
        rows[row].selected = itemID
        states[photo] = .ready(rows)
    }

    func chooseFromCloset(photo: Int, row: Int?, itemID: String) {
        guard states.indices.contains(photo), items.contains(where: { $0.id == itemID }) else { return }
        if let row {
            guard case .ready(var rows) = states[photo], rows.indices.contains(row) else { return }
            let rest = rows[row].candidates.filter { $0 != itemID }
            rows[row].candidates = [itemID] + Array(rest.prefix(14))
            rows[row].selected = itemID
            states[photo] = .ready(rows)
        } else {
            extra[photo].removeAll { $0 == itemID }
            extra[photo].insert(itemID, at: 0)
            if !manual[photo].contains(itemID) { manual[photo].append(itemID) }
        }
    }

    func toggleExtra(photo: Int, itemID: String) {
        guard extra.indices.contains(photo), extra[photo].contains(itemID) else { return }
        if manual[photo].contains(itemID) { manual[photo].removeAll { $0 == itemID } }
        else { manual[photo].append(itemID) }
    }

    var selectedIDs: [String] {
        var seen = Set<String>()
        return states.indices.flatMap { index -> [String] in
            var ids = [String]()
            if case .ready(let rows) = states[index] { ids = rows.compactMap(\.selected) }
            return (ids + manual[index]).filter { seen.insert($0).inserted }
        }
    }
}
