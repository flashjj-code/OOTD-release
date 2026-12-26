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
    private(set) var possibleOmissions = Set<Int>()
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
        repeat {
            async let first: Void = drain()
            async let second: Void = drain()
            _ = await (first, second)
            // 两个子任务退出与父任务恢复之间，仍可能有人点了单张重试。
        } while !Task.isCancelled && states.contains(.waiting)
    }

    // 在主执行器上取号并标记，任一张完成就能接下一张。
    private func drain() async {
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
        let service: any VisionService
        if let cloud = self.service as? CloudVisionClient { service = cloud.forBatchPhoto() }
        else { service = self.service }
        var pieces = await service.recognizeMulti(imageData: images[index])
        if pieces == nil, !Task.isCancelled, let cloud = service as? CloudVisionClient,
           cloud.usesPresetRouting, cloud.lastFailureStage == .timeout {
            pieces = await cloud.recognizeMulti(imageData: images[index])
        }
        guard !Task.isCancelled else { states[index] = prior; return }
        guard let pieces else {
            states[index] = .failed(service.lastFailureStage)
            return
        }
        let preset = (service as? CloudVisionClient)?.usesPresetRouting == true
        let list = Self.photoList(pieces, organize:preset)
        guard !list.pieces.isEmpty else {
            states[index] = .failed(service.lastFailureStage)
            return
        }
        if list.possibleOmissions { possibleOmissions.insert(index) }
        states[index] = .ready(list.pieces.map { piece in
            let ranked = PhotoCandidateRanking.rank(piece, items: items, rawColor: piece.rawColorName, preset: preset)
            return Row(piece: piece, candidates: ranked.prefix(15).map { $0.item.id })
        })
    }

    /// 只整理手选清单，不改识别原件数。披肩等有服饰含义的词保留。
    static func photoList(_ pieces:[RecognizedPiece], organize:Bool = true)
        -> (pieces:[RecognizedPiece], possibleOmissions:Bool) {
        let filtered = organize ? pieces.filter {
            !["毯子","毛毯","地毯","床单","沙发","椅子","桌子"].contains($0.styleType)
        } : pieces
        let rows = organize ? mergingPairs(filtered) : filtered
        // 合并前的两行都已识别。背景过滤和重复框仍沿用原提示规则。
        let missing = filtered.count < (rows.first?.sourceCount ?? 0)
        return (rows, missing || RecognizedPiece.hasLikelyDuplicate(rows))
    }

    private static func mergingPairs(_ pieces:[RecognizedPiece]) -> [RecognizedPiece] {
        var rows = pieces
        let groups = Dictionary(grouping:pieces.indices) { WardrobeCount.pairKind(pieces[$0].styleType) }
        var removed = Set<Int>()
        for (kind, indices) in groups where kind != nil && indices.count == 2 {
            let i = indices[0], j = indices[1]
            let a = rows[i], b = rows[j]
            let style = WardrobeCount.pairStyle(a.styleType)
            guard style == WardrobeCount.pairStyle(b.styleType),
                  !a.layers.isEmpty, a.layers == b.layers,
                  !a.colorName.isEmpty, a.colorName == b.colorName,
                  a.bbox.count == 4, b.bbox.count == 4 else { continue }
            let x = a.bbox, y = b.bbox
            // 只合并并排、大小相近、边缘相接的两只窄框，隔开或已有成双宽框时保留。
            let width = min(x[2],y[2]), height = min(x[3],y[3])
            let gap = max(x[0],y[0]) - min(x[0]+x[2],y[0]+y[2])
            guard width > 0, height > 0, max(x[2],y[2]) <= width * 1.4,
                  max(x[3],y[3]) <= height * 1.25, max(x[2],y[2]) < height * (kind == "earring" ? 1.1 : 0.8),
                  abs(x[1]-y[1]) <= height * 0.2, abs(gap) <= width * 0.25 else { continue }
            let left = min(x[0],y[0]), top = min(x[1],y[1])
            rows[i].bbox = [left,top,max(x[0]+x[2],y[0]+y[2])-left,max(x[1]+x[3],y[1]+y[3])-top]
            rows[i].styleType = style
            removed.insert(j)
        }
        return rows.indices.compactMap { removed.contains($0) ? nil : rows[$0] }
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
