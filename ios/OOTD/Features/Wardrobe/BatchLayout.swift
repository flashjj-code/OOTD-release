import Foundation

enum BatchAnchor {
    // scrollTo 把行与视窗的同一比例点对齐。反算比例，保留被吸顶条遮住的部分。
    static func restore(old: [String:CGRect], new: [String:CGRect], pinned: CGFloat,
                        height: CGFloat) -> (id:String, alignment:CGFloat)? {
        let visible = old.filter { $0.value.maxY > pinned && $0.value.minY < height && new[$0.key] != nil }
        guard let (id, rect) = visible.min(by: { $0.value.minY < $1.value.minY }),
              let current = new[id], abs(current.minY - rect.minY) > 0.5,
              abs(height - current.height) > 0.5 else { return nil }
        return (id, rect.minY / (height - current.height))
    }
}

/// 只比较会改变分区内容的值，滚动、吸顶和候选勾选不产生校正请求。
struct BatchSection: Equatable {
    let rows: Int
    let manual: Bool
    let extras: [String]
}

struct BatchPosition {
    private var last = [String:CGRect]()
    private var sections = [BatchSection]()
    private var origin: [String:CGRect]?
    var pending: Bool { origin != nil }

    mutating func update(_ frames: [String:CGRect], sections next: [BatchSection]) {
        guard frames["stack"] != nil else { return }
        if sections != next, origin == nil, let stack = last["stack"], stack.minY < -0.5 {
            // 同一轮重排可能有中间帧，始终以内容改变前的最后一帧为准。
            origin = last.filter { $0.key != "stack" }
        }
        sections = next
        last = frames
    }

    mutating func cancel() { origin = nil }

    mutating func consume(height: CGFloat) -> (id:String, alignment:CGFloat)? {
        guard let origin else { return nil }
        self.origin = nil
        return BatchAnchor.restore(old:origin, new:last, pinned:48, height:height)
    }
}

enum SplitLayout {
    static func remaining(expected: Int, removed: Int) -> Int { max(0, expected - removed) }

    static func title(expected: Int, boxes: Int) -> String {
        if boxes == 0 { return expected == 0 ? "识别失败" : "还没有框" }
        return "识别出 \(expected > 0 ? expected : boxes) 件"
    }

    static func hint(expected: Int, boxes: Int) -> String? {
        if boxes > 12 { return "最多 12 件" }
        return expected > boxes ? "还差 \(expected - boxes) 件没框" : nil
    }

    static func canConfirm(_ count: Int) -> Bool { (1...12).contains(count) }

    static func order(_ boxes: [CGRect], selected: Int) -> [Int] {
        boxes.indices.sorted { a,b in
            if a == selected || b == selected { return b == selected && a != b }
            return boxes[a].width * boxes[a].height > boxes[b].width * boxes[b].height
        }
    }

    static func next(_ boxes: [CGRect], selected: Int, point: CGPoint, moved: Bool) -> Int {
        guard !moved else { return selected }
        let hits = boxes.indices.filter { boxes[$0].contains(point) }
        guard let position = hits.firstIndex(of: selected) else { return selected }
        return hits[(position + 1) % hits.count]
    }
}
