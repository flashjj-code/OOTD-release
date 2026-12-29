import Foundation
import ImageIO
import UIKit

@MainActor
struct AIService {
    let store: LocalStore
    let settings: LocalSettings
    typealias Response = (AIObject, String)

    private func page<T>(_ rows: [T], _ limit: Int?, _ offset: Int?) throws -> ArraySlice<T> {
        let count = limit ?? 50, start = offset ?? 0
        guard (1...200).contains(count), start >= 0 else { throw AIFailure.invalid }
        return rows.dropFirst(start).prefix(count)
    }

    private func validate(_ ids: [String]) throws {
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw AIFailure.invalid }
    }

    func itemJSON(_ item: WardrobeItem) -> AIObject {
        ["id": item.id, "title": item.title, "styleType": item.styleType, "colorName": item.colorName,
         "colorHex": item.colorHex, "colorGroup": ColorEngine.group(item.engine.color),
         "layers": item.layers, "fit": item.fit]
    }

    func listWardrobe(layer: String?, colorGroup: String?, query: String?, limit: Int?, offset: Int?) throws -> Response {
        if let layer, !EngineLayers.all.contains(layer) { throw AIFailure.invalid }
        let all = try store.aiItems()
        let groups = Dictionary(grouping: all) { ColorEngine.group($0.engine.color) }
        let counts: [AIObject] = groups.keys.sorted().map { ["group": $0, "count": groups[$0]?.count ?? 0] }
        let keyword = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let filtered = all.filter { item in
            (layer.map { item.layers.contains($0) } ?? true) &&
            (colorGroup == nil || ColorEngine.group(item.engine.color) == colorGroup) &&
            (keyword.isEmpty || item.title.localizedCaseInsensitiveContains(keyword))
        }
        let items = try page(filtered, limit, offset).map(itemJSON)
        return (["items": items, "total": filtered.count, "colorGroups": counts], AppLanguage.text("衣橱共 %@ 件", String(filtered.count)))
    }

    struct Matched {
        let look: LookRecord
        let rows: [MatchRow]
        let hit: Int
        let miss: Int
        let themeCount: Int

        init(_ look: LookRecord, _ items: [EngineItem], theme: String? = nil) {
            self.look = look
            let matches = MatcherEngine.match(slots: look.slots.map(\.engine), items: items)
            rows = matches
            hit = matches.filter { $0.status == MatchStatus.hit }.count
            miss = matches.filter { $0.status == MatchStatus.miss }.count
            themeCount = theme.map { color in
                TripTendencyScoring.themeGroups(matches).filter { $0 == color }.count
            } ?? 0
        }

        func json(detail: [String: EngineItem]? = nil) -> AIObject {
            let slots = rows.map { row -> AIObject in
                let slot = row.slot
                var value: AIObject = ["layer": slot.layer, "styleType": slot.styleType, "colorName": slot.colorName]
                guard let detail else { return value }
                value["status"] = row.status
                value["itemId"] = row.item?.id
                value["source"] = slot.override == .auto ? "auto" : "manual"
                value["candidates"] = row.candidates.compactMap { candidate -> AIObject? in
                    guard let item = detail[candidate.id] else { return nil }
                    let manual = slot.override.manualId == item.id
                    let status = manual ? MatchStatus.hit : ColorEngine.status(slot.color, item.color)
                    return ["id": item.id, "title": item.colorName + item.styleType, "status": status,
                            "source": manual ? "manual" : (status == MatchStatus.alt ? "alt" : "auto")]
                }
                return value
            }
            return ["id": look.id, "season": look.season, "slots": slots,
                    "counts": ["hit": hit, "alt": rows.count - hit - miss, "miss": miss]]
        }

        var outfit: AIObject {
            let items = rows.map { row -> AIObject in
                let title = row.item.map { $0.colorName + $0.styleType } ?? (row.slot.colorName + row.slot.styleType)
                var value: AIObject = ["slotLayer": row.slot.layer, "title": title, "status": row.status]
                value["itemId"] = row.item?.id
                return value
            }
            return ["lookId": look.id, "season": look.season, "items": items, "missing": miss,
                    "explain": AppLanguage.text("命中 %@ 件，替代 %@ 件，缺 %@ 件", String(hit), String(rows.count - hit - miss), String(miss))]
        }
    }

    func listLooks(season: String?, onlyComplete: Bool?, limit: Int?, offset: Int?) throws -> Response {
        if let season, !seasons.contains(season) { throw AIFailure.invalid }
        let items = try store.aiItems().map(\.engine)
        let looks = try store.aiLooks().filter { season == nil || $0.season == season }
            .map { Matched($0, items) }.filter { onlyComplete != true || $0.miss == 0 }
        return (["looks": try page(looks, limit, offset).map { $0.json() }, "total": looks.count], AppLanguage.text("灵感共 %@ 套", String(looks.count)))
    }

    func getLook(_ id: String) throws -> Response {
        guard let look = try store.aiLooks().first(where: { $0.id == id }) else { throw AIFailure.missing }
        let items = try store.aiItems().map(\.engine)
        let detail = Matched(look, items).json(detail: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }))
        return (["look": detail], AppLanguage.text("已查看灵感详情"))
    }

    private func theme(_ tendency: String?, _ color: String?, _ items: [EngineItem]) throws -> String? {
        guard tendency == "theme" else { return nil }
        let groups = TripTendencyScoring.themeColorOptions(items: items).map(\.group).sorted()
        guard let color, groups.contains(color) else {
            throw AIFailure("invalid_parameter", AppLanguage.text("请选择衣橱中已有的色系"), groups: groups)
        }
        return color
    }

    func recommendOutfit(season: String?, limit: Int?, tendency: String?, themeColor: String?) throws -> Response {
        if let season, !seasons.contains(season) { throw AIFailure.invalid }
        if let tendency, !["minimal", "theme"].contains(tendency) { throw AIFailure.invalid }
        let count = limit ?? 3
        guard (1...5).contains(count) else { throw AIFailure.invalid }
        let items = try store.aiItems().map(\.engine)
        let color = try theme(tendency, themeColor, items)
        let looks = try store.aiLooks().filter { $0.season == (season ?? settings.season) }
        let ranked = looks.map { Matched($0, items, theme: color) }
            .filter { $0.miss < $0.rows.count && (color == nil || $0.themeCount > 0) }
            .sorted { a, b in
                if a.themeCount != b.themeCount { return a.themeCount > b.themeCount }
                if a.miss != b.miss { return a.miss < b.miss }
                if a.hit != b.hit { return a.hit > b.hit }
                return a.look.id < b.look.id
            }
        let outfits = ranked.prefix(count).map(\.outfit)
        let empty = color.map { AppLanguage.text("本季灵感里没有 %@", String($0)) } ?? (items.isEmpty ? AppLanguage.text("衣橱为空") : AppLanguage.text("本季没有能匹配的灵感"))
        return (["outfits": outfits], outfits.isEmpty ? empty : AppLanguage.text("推荐 %@ 套", String(outfits.count)))
    }

    func planTrip(season: String?, nights: Int, lookIds: [String]?, tendency: String?, themeColor: String?) throws -> Response {
        guard (1...14).contains(nights), let mode = TripTendency(rawValue: tendency ?? "minimal") else {
            throw AIFailure.invalid
        }
        let current = season ?? settings.season
        guard seasons.contains(current) else { throw AIFailure.invalid }
        let looks = try store.aiLooks().filter { $0.season == current }
        if let lookIds {
            try validate(lookIds)
            guard lookIds.count <= nights + 1 else { throw AIFailure.invalid }
            guard Set(lookIds).isSubset(of: Set(looks.map(\.id))) else { throw AIFailure.missing }
        }
        let items = try store.aiItems().map(\.engine)
        let color = try theme(tendency, themeColor, items)
        let plan = store.mergingTwins(PackingEngine.plan(season: current, nights: nights, covers: looks.map(\.cover),
                                      slots: looks.flatMap { $0.slots.map(\.engine) }, items: items,
                                      tendency: mode, selectedLookIds: lookIds.map { Set($0) }, themeColors: color.map { [$0] } ?? []))
        let grouped = Dictionary(grouping: plan.items, by: \.group)
        let groups = grouped.keys.sorted().map { group -> AIObject in
            let entries = (grouped[group] ?? []).map { row -> AIObject in
                ["id": row.item.id, "title": row.item.colorName + row.item.styleType, "lookCount": row.lookCount]
            }
            return ["group": group, "items": entries]
        }
        let summary = ["itemCount": plan.summary.itemCount, "lookCount": plan.summary.lookCount]
        return (["summary": summary, "groups": groups, "skippedLookIds": plan.skippedLookIds, "themeEmpty": plan.themeEmpty],
                plan.themeEmpty ? AppLanguage.text(AppLanguage.text("本季灵感里没有 %@"), AppLanguage.text(color ?? "")) : AppLanguage.text("出游带 %@ 件", String(plan.summary.itemCount)))
    }

    func findSimilar(_ ids: [String]) throws -> Response {
        try validate(ids)
        let all = try store.aiItems().map { SimilaritySubject(item: $0) }
        let results = try ids.map { id -> AIObject in
            guard let item = all.first(where: { $0.id == id }) else { throw AIFailure.missing }
            let similar = SimilarityEngine.similar(to: item, in: all).map { ["id": $0.id, "title": $0.color.colorName + $0.styleType] }
            return ["id": id, "title": item.color.colorName + item.styleType, "similar": similar]
        }
        return (["results": results], AppLanguage.text("已查看 %@ 件的相似款", String(ids.count)))
    }

    func listTrash() throws -> Response {
        let now = Date()
        let trash: [TrashedItem]
        do { trash = try store.trashItems() } catch { throw AIFailure.storage }
        let items = trash.filter { $0.autoPurgeAt > now }.map { item -> AIObject in
            ["id": item.id, "title": item.title, "deletedAt": isoString(item.deletedAt),
             "purgeAt": isoString(item.autoPurgeAt), "daysLeft": item.daysLeft(now: now), "source": item.source]
        }
        return (["items": items], AppLanguage.text("最近删除 %@ 件", String(items.count)))
    }

    func deleteWardrobeItems(_ ids: [String]) throws -> Response {
        try validate(ids)
        let missing = Set(ids).subtracting(try store.aiItems().map(\.id))
        guard missing.isEmpty else {
            throw AIFailure("not_found", AppLanguage.text("有 %@ 件在衣橱里找不到，一件都没有删", String(missing.count)))
        }
        try store.deleteItems(ids: ids, source: TrashSource.ai.rawValue)
        return (["recycled": ids, "count": ids.count], AppLanguage.text("已移除 %@ 件", String(ids.count)))
    }

    func restoreTrashItem(_ id: String) throws -> Response {
        let item = try store.restoreTrashItem(id: id)
        if item.cutoutStatus == "pending" { AIServiceProvider.enqueue(id, store: store) }
        return (["restoredId": id], AppLanguage.text("已找回 %@", String(item.title)))
    }

    func image(kind: String, id: String, size: String?) throws -> Data {
        guard ["look", "garment"].contains(kind), ["thumb", "preview"].contains(size ?? "thumb") else {
            throw AIFailure.invalid
        }
        let thumb = size == nil || size == "thumb"
        let missing = AIFailure("not_found", AppLanguage.text("找不到这张图"))
        let path: String
        if kind == "look" {
            guard let look = try store.aiLooks().first(where: { $0.id == id }) else { throw missing }
            path = thumb ? look.thumbImagePath : look.previewImagePath
        } else {
            guard let item = try store.aiItems().first(where: { $0.id == id }) else { throw missing }
            if item.cutoutStatus == "done", let cutout = item.cutoutImagePath, store.media.exists(cutout) {
                return try cutoutJPEG(url: store.media.url(for: cutout), edge: thumb ? 320 : 1200)
            } else {
                path = thumb ? item.thumbImagePath : item.previewImagePath
            }
        }
        guard !path.isEmpty, store.media.exists(path) else { throw missing }
        do {
            return try ImagePipeline.downsampledJPEG(url: store.media.url(for: path), edge: thumb ? 320 : 1200, quality: 0.85)
        } catch { throw AIFailure.storage }
    }

    // 先按 EXIF 方向降采样，再在目标像素尺寸上合成，避免 JPEG 丢弃 alpha 后出现黑底。
    private func cutoutJPEG(url: URL, edge: Int) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AIFailure.storage
        }
        let size = CGSize(width: image.width, height: image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor.white.setFill()
            context.fill(bounds)
            UIImage(cgImage: image).draw(in: bounds)
        }
    }
}
