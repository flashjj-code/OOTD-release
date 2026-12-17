import Foundation
import AppIntents
import UniformTypeIdentifiers

enum SeasonOption: String, AppEnum {
    case summer, spring_autumn, winter
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "季节"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .summer: "夏",
        .spring_autumn: "春秋",
        .winter: "冬"
    ]
}

enum LayerOption: String, AppEnum {
    case outer, mid, inner, bottom, shoes, bag, accessory
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "功能层"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .outer: "外套",
        .mid: "中层",
        .inner: "内搭",
        .bottom: "下装",
        .shoes: "鞋",
        .bag: "包",
        .accessory: "配饰"
    ]
}

enum OutfitOption: String, AppEnum {
    case minimal, theme
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "穿搭倾向"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .minimal: "极简",
        .theme: "主题色"
    ]
}

enum TripOption: String, AppEnum {
    case minimal, versatile, theme
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "出游倾向"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .minimal: "极简",
        .versatile: "多面",
        .theme: "主题色"
    ]
}

enum ImageKindOption: String, AppEnum {
    case garment, look
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "图片类型"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .garment: "单品",
        .look: "灵感"
    ]
}

enum ImageSizeOption: String, AppEnum {
    case thumb, preview
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "图片尺寸"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .thumb: "缩略图",
        .preview: "预览图"
    ]
}

struct OOTDListWardrobeIntent: AppIntent {
    static var title: LocalizedStringResource = "查看衣橱"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "功能层") var layer: LayerOption?
    @Parameter(title: "色系") var colorGroup: String?
    @Parameter(title: "关键词") var query: String?
    @Parameter(title: "数量") var limit: Int?
    @Parameter(title: "偏移量") var offset: Int?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("listWardrobe") { service in
            try service.listWardrobe(layer: layer?.rawValue, colorGroup: colorGroup, query: query, limit: limit, offset: offset)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDListLooksIntent: AppIntent {
    static var title: LocalizedStringResource = "查看灵感库"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "季节") var season: SeasonOption?
    @Parameter(title: "只看齐全") var onlyComplete: Bool?
    @Parameter(title: "数量") var limit: Int?
    @Parameter(title: "偏移量") var offset: Int?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("listLooks") { service in
            try service.listLooks(season: season?.rawValue, onlyComplete: onlyComplete, limit: limit, offset: offset)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDGetLookIntent: AppIntent {
    static var title: LocalizedStringResource = "查看灵感详情"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "灵感 ID") var lookId: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("getLook") { service in
            try service.getLook(lookId)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDRecommendOutfitIntent: AppIntent {
    static var title: LocalizedStringResource = "推荐一套穿搭"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "季节") var season: SeasonOption?
    @Parameter(title: "数量") var limit: Int?
    @Parameter(title: "倾向") var tendency: OutfitOption?
    @Parameter(title: "主题色") var themeColor: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("recommendOutfit") { service in
            try service.recommendOutfit(season: season?.rawValue, limit: limit, tendency: tendency?.rawValue, themeColor: themeColor)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDPlanTripIntent: AppIntent {
    static var title: LocalizedStringResource = "出游带衣"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "季节") var season: SeasonOption?
    @Parameter(title: "晚数") var nights: Int
    @Parameter(title: "灵感 ID 列表") var lookIds: [String]?
    @Parameter(title: "倾向") var tendency: TripOption?
    @Parameter(title: "主题色") var themeColor: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("planTrip") { service in
            try service.planTrip(season: season?.rawValue, nights: nights, lookIds: lookIds, tendency: tendency?.rawValue, themeColor: themeColor)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDFindSimilarIntent: AppIntent {
    static var title: LocalizedStringResource = "查看相似款"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "单品 ID 列表") var itemIds: [String]

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("findSimilar") { service in
            try service.findSimilar(itemIds)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDListTrashIntent: AppIntent {
    static var title: LocalizedStringResource = "查看最近删除"
    static var openAppWhenRun: Bool = false


    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("listTrash") { service in
            try service.listTrash()
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDGetImageIntent: AppIntent {
    static var title: LocalizedStringResource = "查看图片"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "图片类型") var kind: ImageKindOption
    @Parameter(title: "ID") var id: String
    @Parameter(title: "图片尺寸") var size: ImageSizeOption?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        do {
            let service = try AIServiceProvider.service(write: false)
            let data = try service.image(kind: kind.rawValue, id: id, size: size?.rawValue)
            return .result(value: IntentFile(data: data, filename: "OOTD.jpg", type: .jpeg))
        } catch { throw AIFailure.map(error) }
    }
}

struct OOTDSaveInspirationIntent: AppIntent {
    static var title: LocalizedStringResource = "存为灵感"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "图片", supportedContentTypes: [.image]) var image: IntentFile
    @Parameter(title: "季节") var season: SeasonOption?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("saveInspiration", write: true) { service in
            try await service.saveInspiration(image.data, season: season?.rawValue)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDSaveWardrobeItemIntent: AppIntent {
    static var title: LocalizedStringResource = "存进衣橱"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "图片", supportedContentTypes: [.image]) var image: IntentFile
    @Parameter(title: "拆分多件") var split: Bool?
    @Parameter(title: "版型") var fit: String?
    @Parameter(title: "功能层") var layer: LayerOption?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("saveWardrobeItem", write: true) { service in
            try await service.saveWardrobeItem(image.data, split: split, fit: fit, layer: layer?.rawValue)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDDeleteWardrobeItemsIntent: AppIntent {
    static var title: LocalizedStringResource = "从衣橱移除"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "单品 ID 列表") var itemIds: [String]

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("deleteWardrobeItems", write: true) { service in
            try service.deleteWardrobeItems(itemIds)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}

struct OOTDRestoreTrashItemIntent: AppIntent {
    static var title: LocalizedStringResource = "找回单品"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "ID") var id: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AIServiceProvider.run("restoreTrashItem", write: true) { service in
            try service.restoreTrashItem(id)
        }
        return .result(value: result.json, dialog: "\(result.message)")
    }
}
