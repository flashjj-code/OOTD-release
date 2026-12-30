import Foundation

enum BatchAnchor {
    // 行相对于内容顶端的变化才是插入高度，列表本身的位移属于用户。
    static func restore(old: [String:CGRect], new: [String:CGRect], pinned: CGFloat,
                        height: CGFloat) -> (id:String, delta:CGFloat)? {
        let visible = old.filter { $0.key != "stack" && $0.value.maxY > pinned &&
            $0.value.minY < height && new[$0.key] != nil }
        guard let (id, rect) = visible.min(by: { $0.value.minY < $1.value.minY }),
              let current = new[id] else { return nil }
        let delta = (current.minY - (new["stack"]?.minY ?? 0)) - (rect.minY - (old["stack"]?.minY ?? 0))
        return abs(delta) > 0.5 ? (id,delta) : nil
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
    private var origins = [[String:CGRect]]()
    private var visible = true
    var pending: Bool { !origins.isEmpty }
    var canCorrect: Bool { visible && pending }

    mutating func setVisible(_ value: Bool) { visible = value }

    mutating func update(_ frames: [String:CGRect], sections next: [BatchSection]) {
        guard frames["stack"] != nil else { return }
        if sections != next, let stack = last["stack"], stack.minY < -0.5 {
            // 每次内容变化记下前一帧。普通滚动或同一次重排的中间帧只更新 last。
            origins.append(last)
        }
        sections = next
        last = frames
    }

    mutating func cancel() { origins.removeAll() }

    mutating func consume(height: CGFloat, offsetY: CGFloat, adjustedTop: CGFloat,
                          interacting: Bool = false, pinned: CGFloat = 48) -> CGFloat? {
        let distance = offsetY + adjustedTop
        // 回弹越过顶端时继续等。停在真实顶端才丢弃整批补偿，下一次滚动不再补。
        guard canCorrect, !interacting, distance >= -0.5 else { return nil }
        defer { cancel() }
        guard distance > 0.5 else { return nil }
        var shift: CGFloat = 0
        for (before, after) in zip(origins, origins.dropFirst() + [last]) {
            // 下一张完成时用户可能已滑进其他分区。先扣除尚未应用的补偿，再选可见行。
            let visible = before.mapValues { $0.offsetBy(dx:0,dy:-shift) }
            shift += BatchAnchor.restore(old:visible, new:after, pinned:pinned, height:height)?.delta ?? 0
        }
        return abs(shift) > 0.5 ? shift : nil
    }
}

/// 清单已显示却找不到外层滚动视图时，只等半秒就放行，宁可不保位也要显示结果。
struct BatchWait {
    private var since: ContinuousClock.Instant?

    mutating func expired(missing: Bool, at now: ContinuousClock.Instant) -> Bool {
        guard missing else { since = nil; return false }
        let start = since ?? now
        since = start
        return now - start >= .milliseconds(500)
    }
}

enum SplitLayout {
    // 初稿框数 − 当前框数 − 已保存数 = 删掉的原框 − 仍保留或已存的新框。
    static func remaining(expected: Int, initial: Int, boxes: Int, saved: Int) -> Int {
        let removed = max(0, initial - boxes - saved)
        return max(0, expected - removed - saved)
    }

    static func title(expected: Int, boxes: Int, localize: (String, Int?) -> String = chineseCopy) -> String {
        if boxes == 0 { return localize(expected == 0 ? "识别失败" : "还没有框", nil) }
        return localize("识别出 %@ 件", max(expected, boxes))
    }

    static func hint(expected: Int, boxes: Int, localize: (String, Int?) -> String = chineseCopy) -> String? {
        if boxes > 12 { return localize("最多 12 件", nil) }
        return expected > boxes ? localize("还差 %@ 件没框", expected - boxes) : nil
    }

    private static func chineseCopy(_ key: String, _ count: Int?) -> String {
        guard let count else { return key }
        return key.replacingOccurrences(of: "%@", with: String(count))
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
