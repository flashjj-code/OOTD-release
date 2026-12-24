import Foundation

/// 打包平铺图的品类，先看款式名结尾，认不出再看分层。
enum FlatlayKind: String, CaseIterable {
    case longCoat = "长外套", jacket = "短外套"
    case shirt = "衬衫", sweater = "毛衣", tee = "T恤"
    case dress = "连衣裙", trousers = "长裤", skirt = "半身裙", shorts = "短裤"
    case bag = "包", shoes = "鞋", hat = "帽子", small = "小配饰"

    /// 从上到下，先中先用。
    private static let suffixes: [(FlatlayKind, [String])] = [
        (.shoes, ["鞋", "靴", "靴子", "鞋子", "凉拖"]),
        (.bag, ["包", "包袋", "手袋", "购物袋"]),
        (.hat, ["帽", "帽子"]),
        (.small, ["围巾", "丝巾", "腰带", "手套", "眼镜", "墨镜", "项链", "耳环", "耳钉", "手链", "手表", "袜子"]),
        (.dress, ["连衣裙", "衬衫裙", "长袍", "连身裙", "背带裙", "吊带裙", "礼服裙", "连身裤", "连体裤", "背带裤"]),
        (.shorts, ["短裤"]),
        (.trousers, ["裤"]),
        (.skirt, ["裙"]),
        (.longCoat, ["大衣", "风衣", "长款羽绒服"]),
        (.jacket, ["外套", "夹克", "西装", "羽绒服", "棉服", "棉衣", "棉袄", "皮衣", "冲锋衣", "风壳", "开衫", "马甲"]),
        (.shirt, ["衬衫", "衬衣"]),
        (.sweater, ["毛衣", "针织衫", "卫衣"]),
        (.tee, ["T恤", "体恤", "POLO衫", "打底衫", "吊带", "背心", "针织短袖", "短袖针织"]),
    ]

    /// `style` 传已转成中文的款式名，`layer` 是主分层，只在款式名认不出时使用。
    static func of(style: String, layer: String) -> FlatlayKind {
        let name = style.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let match = suffixes.first(where: { $0.1.contains(where: name.hasSuffix) }) { return match.0 }
        switch layer {
        case "outer": return .jacket
        case "mid": return .sweater
        case "inner": return .tee
        case "bottom": return .trousers
        case "shoes": return .shoes
        case "bag": return .bag
        default: return .small
        }
    }

    /// 组、组内序、目标高、最大宽，以长大衣的高为 100。鞋按面积算，见 `fit`。
    fileprivate var spec: (group: Int, order: Int, height: Double, width: Double) {
        switch self {
        case .longCoat: return (0, 0, 100, 68)
        case .jacket: return (0, 1, 62, 54)
        case .shirt: return (1, 0, 65, 54)
        case .sweater: return (1, 0, 62, 54)
        case .tee: return (1, 1, 58, 54)
        case .dress: return (2, 0, 95, 56)
        case .trousers: return (2, 1, 90, 46)
        case .skirt: return (2, 2, 60, 48)
        case .shorts: return (2, 3, 45, 42)
        case .bag: return (3, 0, 40, 38)
        case .shoes: return (3, 1, 38, 38)
        case .hat: return (3, 2, 24, 28)
        case .small: return (3, 3, 22, 28)
        }
    }

    fileprivate func fit(width: Double, height: Double) -> (width: Double, height: Double) {
        let ratio = width / height
        if self == .shoes {
            // 每双占同样面积，侧拍和俯拍看起来才一样大。
            let w = (780 * ratio).squareRoot(), h = (780 / ratio).squareRoot()
            let k = min(1, 38 / max(w, h))
            return (w * k, h * k)
        }
        let k = min(spec.height / height, spec.width / width)
        return (width * k, height * k)
    }
}

/// 打包平铺图排版。宽固定 1280，高随内容，预览和导出共用同一份结果。
struct FlatlayLayout: Equatable {
    /// `width`、`height` 是裁掉透明边后的像素。
    struct Piece {
        let id: String
        let kind: FlatlayKind
        let width: Double
        let height: Double
    }

    static let width = 1280.0
    private static let margin = 72.0, gap = 10.0, maxScale = 8.0, ratio = 0.8

    let height: Double
    let boxes: [String: CGRect]

    private struct Column {
        let group: Int
        var width: Double
        var height: Double
        var items: [(id: String, width: Double, height: Double)]
    }

    init?(_ pieces: [Piece]) {
        guard !pieces.isEmpty, pieces.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return nil }
        let gap = Self.gap, inner = Self.width - 2 * Self.margin
        let sorted = pieces.enumerated().sorted { a, b in
            let x = a.element.kind.spec, y = b.element.kind.spec
            return (x.group, x.order, a.offset) < (y.group, y.order, b.offset)
        }.map(\.element)

        // 相邻同组的矮件叠成一列。
        var columns = [Column]()
        var area = 0.0
        for piece in sorted {
            let size = piece.kind.fit(width: piece.width, height: piece.height), group = piece.kind.spec.group
            area += size.width * size.height
            if let last = columns.last, last.group == group, last.height + gap + size.height <= (group == 3 ? 80 : 100) {
                let i = columns.count - 1
                columns[i].items.append((piece.id, size.width, size.height))
                columns[i].height += gap + size.height
                columns[i].width = max(last.width, size.width)
            } else {
                columns.append(Column(group: group, width: size.width, height: size.height,
                                      items: [(piece.id, size.width, size.height)]))
            }
        }

        let n = columns.count
        var sums = [0.0]
        for column in columns { sums.append(sums.last! + column.width) }
        func rowWidth(_ row: Range<Int>) -> Double {
            sums[row.upperBound] - sums[row.lowerBound] + gap * Double(row.count - 1)
        }
        func rowHeight(_ row: Range<Int>) -> Double { columns[row].map(\.height).max()! }

        // 试遍每种行宽，各自找代价最小的断行，再取留白最少且接近 4:5 的一种。
        let widest = columns.map(\.width).max()!
        var best: (cost: Double, rows: [Range<Int>], scale: Double, height: Double)?
        for i in 0..<n {
            for j in i + 1...n {
                let limit = rowWidth(i..<j)
                guard limit >= widest else { continue }
                var cost = [0.0] + Array(repeating: Double.infinity, count: n)
                var start = Array(repeating: 0, count: n + 1)
                for end in 1...n {
                    var top = 0.0
                    for begin in stride(from: end - 1, through: 0, by: -1) {
                        let used = rowWidth(begin..<end)
                        guard used <= limit + 0.01 else { break }
                        top = max(top, columns[begin].height)
                        let blank = (limit - used) / limit
                        let next = cost[begin] + (top + gap) * (1 + 0.5 * blank * blank)
                        if next < cost[end] { cost[end] = next; start[end] = begin }
                    }
                }
                var rows = [Range<Int>](), end = n
                while end > 0 { rows.insert(start[end]..<end, at: 0); end = start[end] }
                let scale = min(Self.maxScale, inner / limit)
                let tall = (rows.map(rowHeight).reduce(0, +) + gap * Double(rows.count - 1)) * scale + 2 * Self.margin
                let total = Self.width * tall / (scale * scale * area) * (1 + abs(log(Self.width / tall / Self.ratio)))
                if total < best?.cost ?? .infinity { best = (total, rows, scale, tall) }
            }
        }
        guard let best else { return nil }

        let scale = best.scale
        var boxes = [String: CGRect](), y = Self.margin
        for row in best.rows {
            let tall = rowHeight(row)
            // 有鞋包配饰的行底边对齐，其余顶边对齐。
            let low = columns[row].contains { $0.group == 3 }
            var x = (Self.width - rowWidth(row) * scale) / 2
            for column in columns[row] {
                var top = y + (low ? (tall - column.height) * scale : 0)
                for item in column.items {
                    boxes[item.id] = CGRect(x: x + (column.width - item.width) * scale / 2, y: top,
                                            width: item.width * scale, height: item.height * scale)
                    top += (item.height + gap) * scale
                }
                x += (column.width + gap) * scale
            }
            y += (tall + gap) * scale
        }
        self.height = best.height.rounded()
        self.boxes = boxes
    }
}
