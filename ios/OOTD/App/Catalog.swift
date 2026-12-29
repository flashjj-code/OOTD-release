import SwiftUI
import ImageIO

/// 本地数据门面：所有视图只跟它说话，它再从 `LocalStore` 取数、调引擎算派生结果。
@MainActor
final class Catalog: ObservableObject {
    let store: LocalStore
    let media: MediaStore
    let keychain: KeychainStore
    let cutouts: CutoutQueue
    let ingest: Ingest

    @Published var settings: LocalSettings
    @Published var season: String
    @Published var looks = [Look]()
    @Published var clothes = [Garment]()
    @Published var options = Options()
    @Published var needs: [Need]?
    @Published var tripPlan: PackingPlan?
    @Published var tripNights = 3
    @Published var tripSelection = TripSelection()
    var tripRevision = -1
    @Published var toast = ""
    @Published var tab = 0
    /// 底栏实测高度，不含底部安全区，随字号变化。底栏加在 NavigationStack 外面，页内滚动区收不到这段留白，由 `clearsTabBar` 补。
    /// 初值是普通字号的高度：上留白 10、内容 44、下留白 4。底栏隐藏时保留上次的值。
    @Published var tabBarHeight: CGFloat = 58
    @Published var closetSegment = "全部"
    @Published var route = [String]()
    @Published var closetRoute = [String]()
    @Published var revision = 0
    @Published private(set) var mediaGeneration = 0
    private var cutoutsByPreview = [String: String]()
    private var cutoutVersions = [String: Int]()
    private var countsSeason: String?
    private var countTask: Task<Void, Never>?
    @Published private(set) var importingBackup = false
    @Published private(set) var exportingBackup = false
    @Published var loaded = Set<Int>()
    @Published var offline = Set<Int>()
    @Published var exportURL: URL?
    @Published var showingIngest = false
    @Published var closetSelecting = false
    @Published var closetSelection = Set<String>()
    @Published var lookSelecting = false
    @Published var lookSelection = Set<String>()
    /// 最近删除清理/读取失败后的不可用状态：保持到一次成功清理（重试成功）才恢复。
    /// 用于 Closet 角标保持「最近删除 未知」、TrashView 保留错误态（③，不被 revision 刷新误清）。
    @Published var trashUnavailable = false
    /// 加号连线/去向提示状态（B9）：nil = 未触发，0 = 灵感库，1 = 衣橱。
    @Published var addingDestination: Int? = nil

    private var timer: Task<Void, Never>?
    private var storeObserver: NSObjectProtocol?
    private var addingLineTask: Task<Void, Never>?
    private let images = NSCache<NSString, UIImage>()

    /// 多选操作态：进入多选并已选中至少 1 件时为真。
    /// 常规双 Tab 底栏必须让位给多选操作栏（否则两个底栏会叠在同一条安全区里互相盖住）。
    var isBatchEditing: Bool { closetSelecting && !closetSelection.isEmpty }
    /// 灵感库选择态（含 N=0）：全局 Tab 底栏一律收起，把底部让给选择态「删除」底栏。
    var isLookBatchEditing: Bool { lookSelecting }
    /// 任一多选操作栏已替下全局底栏。
    var hasBatchBar: Bool { isBatchEditing || isLookBatchEditing }

    init(store: LocalStore, media: MediaStore) {
        self.store = store
        self.media = media
        let chain = KeychainStore()
        keychain = chain
        let loadedSettings = store.settings()
        settings = loadedSettings
        season = loadedSettings.season
        cutouts = CutoutQueue(store: store, media: media)
        ingest = Ingest(store: store, media: media, keychain: chain, settings: { store.settings() })
        cutouts.onItemChanged = { [weak self] id in self?.refreshCutout(id) }
        ingest.onSaved = { [weak self] count, savedSeasons in
            guard let self else { return }
            if !self.ingest.lookBatch { self.showingIngest = false }
            self.reload()
            let message = savedSeasons?.message(current: self.season)
                ?? AppLanguage.text("已放进衣橱 · %@ 件", String(count))
            self.notify(message + self.ingest.saveNoticeSuffix)
            self.ingest.saveNoticeSuffix = ""
        }
        // 显式改去向（灵感页点「拆多件」）时的 toast 说明（B9）。
        ingest.onToast = { [weak self] text in
            self?.notify(text)
        }
        // 本机「多件平铺」提示未达启用门槛时为 nil：不做提示，只保留手动拆多件出口。
        if LocalMultiFlatConfig.enabled {
            ingest.multiFlatDetector = VisionMultiFlatDetector()
        }
        // AI 写操作（App Intent）在主线程 post；前台 `Catalog` 收到后刷新。
        storeObserver = NotificationCenter.default.addObserver(forName: .ootdStoreChanged,
                                                               object: nil,
                                                               queue: .main) { [weak self] note in
            let id = note.object as? String
            Task { @MainActor [weak self] in
                if let id { self?.refreshCutout(id) }
                else { self?.reload() }
            }
        }
        reload()
    }

    // MARK: - 通知

    @Published var removing = Set<String>()
    private var writes = [@MainActor () -> Void]()

    /// 同步 SwiftData 写入前让界面先显示一次变化。一次收集的写入按点击顺序提交。
    func afterFeedback(_ write: @escaping @MainActor () -> Void) {
        writes.append(write)
        guard writes.count == 1 else { return }
        Task {
            await presentFeedback()
            let batch = writes
            writes.removeAll()
            for commit in batch { commit() }
        }
    }

    func notify(_ text: String, failure: Bool = false) {
        if failure { UIAccessibility.post(notification: .announcement, argument: text) }
        timer?.cancel()
        toast = text
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            self?.toast = ""
        }
    }

    // MARK: - 加号去向与连线（B9）

    /// 连线/高亮停留时长；验收与单测可改短，默认约 2 秒（规格 B9 第 3 点，口径见 `IngestFlowRules`）。
    var addingLineDuration: TimeInterval = IngestFlowRules.lineHold

    /// 当前页面对应的入库去向：灵感库页 = 灵感库，衣橱页 = 衣橱。
    var addDestination: IngestDestination { IngestFlowRules.destination(forTab: tab) }

    /// 打开入库 sheet：先锁定本次去向，并立刻收掉连线。
    func beginIngest(photoCount: Int = 0) {
        clearAddingDestination()
        ingest.begin(destination: addDestination, photoCount: photoCount)
        showingIngest = true
    }

    /// 点加号：置位连线/高亮，约 2 秒后自动清零（Menu 无展开/收起回调）。
    func flashAddingDestination() {
        let destination = IngestFlowRules.lineDestination(forTab: tab)
        addingDestination = destination
        addingLineTask?.cancel()
        let duration = max(0, addingLineDuration)
        addingLineTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000)) } catch { return }
            guard let self, self.addingDestination == destination else { return }
            self.addingDestination = nil
        }
    }

    /// 离开底栏/打开入库 sheet 时立即收线。
    func clearAddingDestination() {
        addingLineTask?.cancel()
        addingLineTask = nil
        if addingDestination != nil { addingDestination = nil }
    }

    // MARK: - 启动与刷新

    func start() async {
        media.cleanTemporary(now: Date())
        // 到期清理是尽力而为：失败不阻塞启动，但要记下不可用状态（角标未知/最近删除错误态），下次进入再重试。
        do {
            _ = try store.purgeExpiredTrash()
            trashUnavailable = false
        } catch {
            trashUnavailable = true
        }
        reload()
        cutouts.resumePending()
    }

    func reload() {
        refreshWardrobe()
        refreshLooks()
        revision += 1
    }

    func refreshWardrobe() {
        clothes = store.wardrobeItems().map(\.garment)
        loaded.insert(1)
        options = buildOptions()
    }

    func refreshLooks() {
        countTask?.cancel()
        let selected = season
        let records = store.looks(season: selected)
        func covers(_ counts: [String: Look.Counts]) -> [Look] {
            records.map { record in
                Look(id: record.id, thumb_image_path: record.thumbImagePath,
                     preview_image_path: record.previewImagePath,
                     counts: counts[record.id] ?? Look.Counts(hit: 0, alt: 0, miss: 0))
            }
        }
        let previous = countsSeason == selected ? Dictionary(uniqueKeysWithValues: looks.map { ($0.id, $0.counts) }) : [:]
        countsSeason = selected
        looks = covers(previous)
        loaded.insert(0)
        guard !records.isEmpty else { return }
        countTask = Task { [weak self] in
            await presentFeedback()
            guard let self, !Task.isCancelled, season == selected else { return }
            let items = store.engineItems()
            let work = Task.detached(priority: .userInitiated) {
                LocalStore.lookCounts(records: records, items: items, cancelled: { Task.isCancelled })
            }
            let counts = await withTaskCancellationHandler {
                await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled, season == selected else { return }
            looks = covers(counts)
        }
    }

    func deleteLooks(_ ids: [String]) -> Int {
        var failures = 0
        for id in ids {
            do {
                try store.deleteLook(id: id)
                lookSelection.remove(id)
            } catch { failures += 1 }
        }
        reload()
        return failures
    }

    func choose(_ value: String) {
        guard season != value else { return }
        lookSelecting = false
        lookSelection.removeAll()
        season = value
        settings.season = value
        store.saveSeason(value)
        needs = nil
        refreshLooks()
        revision += 1
    }

    /// 用户点底栏切换 Tab：复位两页选择态并清空已选，避免跨页残留旧选择。
    /// 只由底栏按钮（`BottomTab`）调用——程序化改 `tab`（截图/单测预置多选态）不应清掉选择状态。
    func selectTab(_ index: Int) {
        if tab == index && index == 0 { route = [] }
        if tab == index && index == 1 { closetRoute = [] }
        tab = index
        lookSelecting = false
        lookSelection.removeAll()
        closetSelecting = false
        closetSelection.removeAll()
    }

    func changed() {
        needs = nil
        reload()
    }

    func open(_ id: String) {
        if tab == 1 { closetRoute = [id] } else { route = [id] }
    }

    func lookThumb(_ id: String) -> String? {
        store.look(id: id)?.thumbImagePath
    }

    func item(_ id: String) -> Garment? {
        store.item(id: id)?.garment
    }

    // MARK: - 动态选项

    private func buildOptions() -> Options {
        var palette = [String: String]()
        for entry in ColorEngine.orderedPalette { palette[entry.name] = entry.hex }
        var styles = ["衬衫", "开衫", "卫衣", "针织衫", "休闲裤", "半身裙", "运动鞋", "帽子", "腰带"]
        for item in store.engineItems() where !styles.contains(item.styleType) {
            styles.append(item.styleType)
        }
        for slot in store.engineSlots() where !styles.contains(slot.styleType) {
            styles.append(slot.styleType)
        }
        var stylesByLayer = Self.layerStyleSuggestions.mapValues { $0 }
        for item in store.engineItems() {
            for layer in item.layers {
                appendHistorical(item.styleType, to: &stylesByLayer[layer])
            }
        }
        for slot in store.engineSlots() {
            appendHistorical(slot.styleType, to: &stylesByLayer[slot.layer])
        }
        return Options(styles: styles, stylesByLayer: stylesByLayer, palette: palette)
    }

    /// 每个功能层的基础款建议；buildOptions 再并入库内同层历史款式。
    static let layerStyleSuggestions: [String: [String]] = [
        "outer": ["大衣", "夹克", "风衣", "西装", "西装外套", "羽绒服", "棉服", "牛仔外套",
                  "皮衣", "冲锋衣", "风壳", "开衫", "马甲"],
        "mid": ["卫衣", "针织衫", "毛衣", "衬衫", "开衫", "马甲", "背心"],
        "inner": ["衬衫", "T恤", "长袖T恤", "打底衫", "吊带", "背心", "POLO衫", "针织衫"],
        "bottom": ["休闲裤", "牛仔裤", "西裤", "半身裙", "短裤", "阔腿裤", "运动裤", "连衣裙"],
        "shoes": ["运动鞋", "皮鞋", "靴子", "凉鞋", "乐福鞋", "德比鞋", "短靴", "芭蕾鞋", "拖鞋", "玛丽珍鞋"],
        "bag": ["托特包", "单肩包", "双肩包", "腰包", "斜挎包", "腋下包", "手提包", "水桶包", "帆布包"],
        "accessory": ["帽子", "腰带", "围巾", "丝巾", "手套", "棒球帽", "眼镜", "墨镜",
                      "项链", "耳环", "耳钉", "手链", "手表", "袜子"],
    ]

    /// 按功能层给款式建议：预计算进 Options，避免每次 body 重复遍历库内数据；
    /// 无层或层无候选时回退全量列表，保持旧数据兼容。
    func styles(for layers: [String]?) -> [String] {
        var result = [String]()
        for layer in layers ?? [] {
            for style in options.stylesByLayer[layer] ?? [] where !result.contains(style) {
                result.append(style)
            }
        }
        if result.isEmpty {
            return options.styles
        }
        return result
    }

    private func appendHistorical(_ value: String, to result: inout [String]?) {
        guard !value.isEmpty else { return }
        var list = result ?? []
        guard !list.contains(value) else { return }
        list.append(value)
        result = list
    }

    // MARK: - 图片

    private func refreshCutout(_ id: String) {
        guard let item = store.item(id: id) else { return }
        if !item.previewImagePath.isEmpty {
            cutoutsByPreview[item.previewImagePath] = item.cutoutImagePath
        }
        if let path = item.cutoutImagePath { cutoutVersions[path, default: 0] += 1 }
        if let i = clothes.firstIndex(where: { $0.id == id }) { clothes[i] = item.garment }
    }

    // 详情和出游持有生成时的快照，预览图路径仍可定位刚完成的抠图。
    func updatedPaths(_ paths: [String]) -> [String] {
        guard let first = paths.first, let path = cutoutsByPreview[first], first != path else { return paths }
        return [path] + paths
    }

    func imageKey(_ path: String) -> String {
        path + "#" + String(mediaGeneration) + "#" + String(cutoutVersions[path, default: 0])
    }

    func image(paths: [String], edge: Int = 800, scale: CGFloat? = nil) async -> UIImage? {
        let displayScale = scale ?? UIScreen.main.scale
        let maxEdge = edge <= 0 ? Int.max : Int(CGFloat(edge) * displayScale)
        for path in paths where !path.isEmpty && !path.contains("..") {
            let key = imageKey(path) + "#" + String(maxEdge)
            if let cached = images.object(forKey: key as NSString) { return cached }
            let url = media.url(for: path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = try? Data(contentsOf: url),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxEdge,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    return nil
                }
                return UIImage(cgImage: cgImage).rescaled(to: displayScale)
            }.value
            guard !Task.isCancelled, key == imageKey(path) + "#" + String(maxEdge) else { return nil }
            if let image {
                images.setObject(image, forKey: key as NSString)
                return image
            }
        }
        return nil
    }

    // MARK: - 灵感详情

    func detail(lookId: String) -> Detail? {
        guard let record = store.look(id: lookId) else { return nil }
        let items = Dictionary(uniqueKeysWithValues: store.wardrobeItems().map { ($0.id, $0) })
        let matchRows = store.matches(lookId: lookId)
        let slots = matchRows.map(\.slot)
        let matches = matchRows.map { row -> Match in
            let manuallySpecified = Candidate.manualIDs(in: slots, excluding: row.slot.id)
            func rank(_ candidate: MatchCandidate) -> Int {
                guard let item = items[candidate.id] else { return 2 }
                switch ColorEngine.status(row.slot.color, item.engine.color) {
                case MatchStatus.hit: return 0
                case MatchStatus.alt: return 1
                default: return 2
                }
            }
            let ordered = row.candidates.sorted { rank($0) < rank($1) }
            return Match(slot: row.slot.garment,
                  item: row.item.flatMap { items[$0.id]?.garment },
                  status: row.status,
                  isEquivalent: row.isEquivalent,
                  fitDifference: row.fitDifference,
                  candidates: ordered.map { candidate in
                      Candidate(id: candidate.id, occupied: candidate.occupied,
                                manuallySpecified: manuallySpecified.contains(candidate.id))
                  })
        }
        return Detail(season: record.season,
                      cover_image_path: record.coverImagePath,
                      preview_image_path: record.previewImagePath,
                      matches: matches)
    }

    func updateLookSeason(_ lookId: String, season value: String) throws {
        try store.updateLook(id: lookId, season: value)
        reload()
    }

    func deleteLook(_ lookId: String) throws {
        try store.deleteLook(id: lookId)
        reload()
    }

    func setOverride(slotId: String, itemId: String) throws {
        try store.setOverride(slotId: slotId, itemId: itemId)
        reload()
    }

    func setMissing(slotId: String) throws {
        try store.setMissing(slotId: slotId)
        reload()
    }

    func clearOverride(slotId: String) throws {
        try store.clearOverride(slotId: slotId)
        reload()
    }

    func saveLookSlots(lookId: String, season value: String, slots: [Garment]) throws {
        let drafts = slots.map { garment in
            SlotDraft(id: garment.slot_id ?? UUID().uuidString.lowercased(),
                      layer: garment.layer ?? "",
                      styleType: garment.style_type ?? "",
                      fit: garment.fit ?? "常规",
                      colorName: garment.color_name ?? "",
                      colorHex: garment.color_hex ?? "")
        }
        try store.replaceSlots(lookId: lookId, slots: drafts, season: value)
        reload()
    }

    // MARK: - 衣橱

    func relatedLooks(itemId: String) -> [RelatedLook] {
        store.relatedLooks(itemId: itemId)
    }

    func updateItem(_ id: String, garment: Garment) throws {
        var patch = ItemPatch()
        patch.styleType = garment.style_type
        patch.fit = garment.fit
        patch.layers = garment.layers
        patch.colorName = garment.color_name
        patch.colorHex = garment.color_hex
        try store.updateItem(id: id, patch: patch)
        reload()
    }

    @discardableResult
    func deleteItem(_ id: String) throws -> Int {
        try deleteItems([id])
    }

    /// 删除并返回**实际移出件数**（`LocalStore.deleteItems` 忽略缺失 id、按实际提交计数返回）；
    /// 读取/配对失败时抛出（不把读失败当空结果假成功），失败也 reload 让衣橱/回收站/角标同步。
    @discardableResult
    func deleteItems(_ ids: [String], source: String = TrashSource.app.rawValue) throws -> Int {
        do {
            let removed = try store.deleteItems(ids: ids, source: source)
            reload()
            return removed
        } catch {
            if (error as? AppFailure) == AppFailure.storage { trashUnavailable = true }
            reload()
            throw error
        }
    }

    // MARK: - 最近删除（回收站）

    /// 确认清单/拍合照匹配读取衣橱快照：读取失败抛出（错误提示），与「无匹配/空清单」区分（②）。
    func deleteCandidates() throws -> [WardrobeItem] { try store.wardrobeItemsForDeletion() }

    /// 回收站列表；查询失败抛出（调用方展示错误/重试，不当作空）。
    func trashItems() throws -> [TrashedItem] { try store.trashItems() }

    func trashCount() throws -> Int { try store.trashCount() }

    /// 衣橱页「最近删除」角标：清理/读失败后保持「未知」直到一次成功清理（重试成功）；
    /// 不可用时不把残留件数当已知显示（③）。
    func trashBadge() -> TrashBadge {
        if trashUnavailable { return .unknown }
        if let count = try? trashCount() { return .count(count) }
        return .unknown
    }

    /// 进衣橱 / 进最近删除时幂等清理到期项；查询/清理失败抛出，不吞成 0。
    /// **成功时即使零清理也 reload**：重试/进入时角标与列表必须同步（不能只在 purged>0 时刷新），
    /// 同时清除 `trashUnavailable`（只有成功清理/重试才恢复未知/错误态）。
    /// 失败时保持 `trashUnavailable = true` 并递增 revision 通知观察者；该状态不会被 reload/trashItems 清掉（③）。
    @discardableResult
    func purgeExpiredTrashIfNeeded() throws -> Int {
        do {
            let purged = try store.purgeExpiredTrash()
            trashUnavailable = false
            reload()
            return purged
        } catch {
            trashUnavailable = true
            revision += 1
            throw error
        }
    }

    /// 找回单品：只恢复单品本身（灵感手动指定不恢复）；找回后若抠图还是 pending 则重新入队。
    /// 失败（如跨到期 `notFound`、已存在 `exists`、存储异常）也 reload，保证最近删除列表与衣橱角标刷到最新；
    /// 存储/读失败时保持 `trashUnavailable`（角标未知/错误态），普通业务错误（不存在/已存在）不置不可用。
    func restoreTrashItem(_ id: String) throws {
        do {
            let restored = try store.restoreTrashItem(id: id)
            reload()
            if restored.cutoutStatus == CutoutQueue.Status.pending {
                cutouts.enqueue(itemId: restored.id)
            }
        } catch {
            if (error as? AppFailure) == AppFailure.storage { trashUnavailable = true }
            reload()
            throw error
        }
    }

    /// 彻底删除；`.notFound`（已被清理/跨到期）等失败也 reload，刷新最近删除列表与角标；
    /// 存储/读失败保持 `trashUnavailable`，普通 `.notFound` 不置不可用。
    func purgeTrashItem(_ id: String) throws {
        do {
            try store.purgeTrashItem(id: id)
            reload()
        } catch {
            if (error as? AppFailure) == AppFailure.storage { trashUnavailable = true }
            reload()
            throw error
        }
    }

    func batchUpdate(ids: [String], section: String, garment: Garment) throws {
        var patch = ItemPatch()
        switch section {
        case "颜色":
            patch.colorName = garment.color_name
            patch.colorHex = garment.color_hex
        case "版型":
            patch.fit = garment.fit
        default:
            patch.layers = garment.layers
        }
        try store.batchUpdate(ids: ids, patch: patch)
        reload()
    }

    // MARK: - 派生结果

    func scanNeeds() {
        let rows = store.needs(season: season)
        needs = rows.map {
            Need(layer: $0.layer,
                 color_name: $0.colorName,
                 style_type: $0.styleType,
                 color_hex: $0.colorHex,
                 lookCount: $0.lookCount,
                 lookIds: $0.lookIds)
        }
    }

    func planTrip(season value: String,
                  nights: Int,
                  tendency: TripTendency = .minimal,
                  themeColors: [String] = [],
                  selectedLookIds: Set<String>? = nil,
                  selection: TripSelection = TripSelection(),
                  ordered: [String]? = nil) async throws -> PackingPlan {
        let records = try store.aiItems()
        let looks = try store.aiLooks().filter { $0.season == value }
        let covers = looks.map(\.cover)
        let slots = looks.flatMap { $0.slots.map(\.engine) }
        let inventory = records.map(\.engine)
        let items = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let urls = items.mapValues { store.media.url(for: $0.thumbImagePath) }
        let result = await Task.detached(priority: .userInitiated) {
            let plan = PackingEngine.plan(season: value, nights: nights, covers: covers, slots: slots,
                                          items: inventory, tendency: tendency, selectedLookIds: selectedLookIds,
                                          themeColors: themeColors, selection: selection, ordered: ordered)
            return LocalStore.mergingTwins(plan, urls: urls)
        }.value
        try Task.checkCancellation()
        let entries = result.items.compactMap { row -> PackingPlan.Entry? in
            guard let item = items[row.item.id] else { return nil }
            return PackingPlan.Entry(item: item.garment,
                                     group: ClothingGroup(rawValue: row.group) ?? .accessories,
                                     lookCount: row.lookCount,
                                     lookIds: row.lookIds)
        }
        let outfits = result.looks.map { row in
            PackingPlan.Outfit(id: row.id,
                               thumb_image_path: row.thumbImagePath,
                               preview_image_path: row.previewImagePath,
                               itemIds: row.itemIds,
                               counts: Look.Counts(hit: row.counts.hit, alt: row.counts.alt, miss: row.counts.miss))
        }
        return PackingPlan(season: result.season,
                               nights: result.nights,
                               summary: PackingPlan.Summary(itemCount: result.summary.itemCount,
                                                            lookCount: result.summary.lookCount),
                               items: entries,
                               looks: outfits,
                               tendency: result.tendency,
                               themeColors: result.themeColors,
                               themeEmpty: result.themeEmpty,
                               skippedLookIds: result.skippedLookIds)
    }

    /// 出游页当前季度（`tripSeason`，可能与灵感库主季度不同）的全部灵感，供「自选搭配」sheet 使用。
    func tripLooks() -> [Look] {
        let season = settings.tripSeason
        let records = store.looks(season: season)
        let counts = store.lookCounts(season: season)
        return records.map { record in
            let value = counts[record.id] ?? Look.Counts(hit: 0, alt: 0, miss: 0)
            return Look(id: record.id,
                        thumb_image_path: record.thumbImagePath,
                        preview_image_path: record.previewImagePath,
                        counts: value)
        }
    }

    /// 衣橱里外套与下装的有效色系（B6 主题色色系圆点行数据源；`group` 为 `ColorEngine.group` 原值）。
    var tripThemeOptions: [ThemeColorOption] {
        TripTendencyScoring.themeColorOptions(items: store.engineItems())
    }

    #if DEBUG && targetEnvironment(simulator)
    var firstDeclutterRead: (@MainActor () async throws -> Void)?
    #endif

    func declutter() async throws -> DeclutterResult {
        #if DEBUG && targetEnvironment(simulator)
        let prepare = firstDeclutterRead
        firstDeclutterRead = nil
        let original = store.itemFetchFailureForTesting
        defer { if prepare != nil { store.itemFetchFailureForTesting = original } }
        try await prepare?()
        #endif
        return try await store.declutter(nowMs: Int64(Date().timeIntervalSince1970 * 1000))
    }

    // MARK: - 设置与备份

    func updateSettings(_ value: LocalSettings) {
        settings = value
        store.saveSettings(value)
        if seasons.contains(value.season) && value.season != season {
            season = value.season
            refreshLooks()
        }
        revision += 1
    }

    func testVision() async -> VisionTestResult {
        guard let service = VisionFactory.make(settings: settings, keychain: keychain) else {
            return .failed
        }
        return await service.testConnection()
    }

    func exportBackup() async -> Bool {
        guard !exportingBackup, !importingBackup, exportURL == nil else { return false }
        exportingBackup = true
        defer { exportingBackup = false }
        let service = BackupService(store: store, media: media)
        exportURL = try? await service.exportArchive()
        return exportURL != nil
    }

    func cancelExport() {
        if let url = exportURL { try? FileManager.default.removeItem(at: url) }
        exportURL = nil
    }

    func importBackup(url: URL) async -> Bool {
        guard !importingBackup, !exportingBackup, exportURL == nil else { return false }
        importingBackup = true
        defer { importingBackup = false }
        do {
            try await BackupService(store: store, media: media).restoreArchive(from: url)
            cutouts.invalidateAfterRestore()
            images.removeAllObjects()
            cutoutVersions.removeAll()
            cutoutsByPreview.removeAll()
            mediaGeneration += 1
            countsSeason = nil
            settings = store.settings()
            season = settings.season
            needs = nil
            tripPlan = nil
            reload()
            cutouts.resumePending()
            return true
        } catch {
            return false
        }
    }
}

@MainActor
struct Album: View {
    @StateObject var book: Catalog
    @Binding var settings: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(book: Catalog, settings: Binding<Bool>) {
        _book = StateObject(wrappedValue: book)
        _settings = settings
    }

    var body: some View {
        ZStack {
            NavigationStack(path: $book.route) {
                LibraryView(settings: $settings)
                    .navigationDestination(for: String.self) { LookDetail(id: $0) }
            }
            .opacity(book.tab == 0 ? 1 : 0)
            .allowsHitTesting(book.tab == 0)
            .accessibilityHidden(book.tab != 0)
            NavigationStack(path: $book.closetRoute) {
                Closet(settings: $settings).navigationDestination(for: String.self) { route in
                    // 最近删除页与现有详情页一致：压栈进入，底栏/加号随 closetRoute 非空隐藏。
                    if route == TrashView.route {
                        TrashView()
                    } else {
                        LookDetail(id: route)
                    }
                }
            }
            .opacity(book.tab == 1 ? 1 : 0)
            .allowsHitTesting(book.tab == 1)
            .accessibilityHidden(book.tab != 1)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 二级推送页（灵感详情）按剧本隐藏全局底栏；
            // 衣橱多选操作态（≥1 件选中）也隐藏，把底部安全区整条让给多选操作栏。
            if book.route.isEmpty && book.closetRoute.isEmpty && !book.hasBatchBar {
                HStack(alignment: .top, spacing: 0) {
                    tab(AppLanguage.text("灵感库"), 0)
                        .acceptanceTemporaryFiles(book.media)
                    AddPhotos()
                    tab(AppLanguage.text("衣橱"), 1)
                }
                .padding(.top, 10)
                .padding(.bottom, 4)
                .background {
                    GeometryReader { bar in
                        Color.clear.onChange(of: bar.size.height, initial: true) { _, height in
                            if book.tabBarHeight != height { book.tabBarHeight = height }
                        }
                    }
                }
                .background(Color.paper)
                .overlay(alignment: .top) { Hairline(inset: 26) }
                .overlayPreferenceValue(AddPhotosAnchorKey.self) { anchors in
                    GeometryReader { proxy in
                        // 复审 ③：缺锚点或减少动态效果时只高亮（value = highlight），真的画线才报 line。
                        let plusRect = anchors[.plus].map { proxy[$0] }
                        let targetRect = book.addingDestination.flatMap { destination in
                            anchors[.tab(destination)].map { proxy[$0] }
                        }
                        if let destination = book.addingDestination {
                            AddingLine(state: AddPhotosLineState(destination: destination,
                                                                 hasAnchors: plusRect != nil && targetRect != nil,
                                                                 reduceMotion: reduceMotion),
                                        // 原型的连线与加号圆心保持同一水平线，从圆圈左右边缘
                                        // 连接到目标文字的相邻边缘，不能连到上下边缘形成斜线。
                                        start: plusRect.flatMap { plus in
                                            targetRect.map { target in
                                                AddingLine.horizontalEndpoints(plus: plus, target: target,
                                                                                destination: destination).start
                                            }
                                        },
                                        end: plusRect.flatMap { plus in
                                            targetRect.map { target in
                                                AddingLine.horizontalEndpoints(plus: plus, target: target,
                                                                                destination: destination).end
                                            }
                                        })
                                .id(destination)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.22), value: book.addingDestination)
                }
            }
        }
        .overlay(alignment: .top) {
            if !book.toast.isEmpty {
                Text(book.toast).font(Magazine.sans(12)).tracking(0.6)
                    .foregroundStyle(Color.paper)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.ink)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $book.showingIngest, onDismiss: { book.ingest.reset(); book.reload() }) {
            UploadSheet()
                .environmentObject(book)
                .environmentObject(book.ingest)
        }
        .environmentObject(book)
        .environmentObject(book.ingest)
        .task { await book.start() }
        .onChange(of: phase) {
            if phase == .active { book.cutouts.resumePending() }
        }
        .onChange(of: book.tab) {
            book.clearAddingDestination()
            if book.tab == 0 { book.refreshLooks() }
            if book.tab == 1 { book.refreshWardrobe() }
        }
        .onChange(of: book.route) { book.clearAddingDestination() }
        .onChange(of: book.closetRoute) { book.clearAddingDestination() }
        .onChange(of: book.isBatchEditing) { book.clearAddingDestination() }
    }

    func tab(_ title: String, _ index: Int) -> some View {
        BottomTab(title: title, index: index, book: book)
    }
}

/// 让主线程有一帧显示等待态，再进入同步本机事务。
@MainActor func presentFeedback() async {
    try? await Task.sleep(for: .milliseconds(20))
}

@MainActor func feedbackAnimation() -> Animation? {
    UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.2)
}
