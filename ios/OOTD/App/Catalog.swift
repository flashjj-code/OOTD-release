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
    @Published var toast = ""
    @Published var tab = 0
    @Published var closetSegment = "全部"
    @Published var route = [String]()
    @Published var closetRoute = [String]()
    @Published var revision = 0
    @Published var imageRetry = 0
    @Published var loaded = Set<Int>()
    @Published var offline = Set<Int>()
    @Published var exportURL: URL?
    @Published var showingIngest = false
    @Published var closetSelecting = false
    @Published var closetSelection = Set<String>()
    /// 加号连线/去向提示状态（B9）：nil = 未触发，0 = 灵感库，1 = 衣橱。
    @Published var addingDestination: Int? = nil

    private var timer: Task<Void, Never>?
    private var storeObserver: NSObjectProtocol?
    private var addingLineTask: Task<Void, Never>?
    private let images = NSCache<NSString, UIImage>()

    /// 多选操作态：进入多选并已选中至少 1 件时为真。
    /// 常规双 Tab 底栏必须让位给多选操作栏（否则两个底栏会叠在同一条安全区里互相盖住）。
    var isBatchEditing: Bool { closetSelecting && !closetSelection.isEmpty }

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
        cutouts.onChange = { [weak self] in
            guard let self else { return }
            self.refreshWardrobe()
            self.imageRetry += 1
        }
        ingest.onSaved = { [weak self] count, isLook in
            guard let self else { return }
            self.showingIngest = false
            self.reload()
            self.notify(isLook ? "已存为灵感" : "已放进衣橱 · \(count) 件")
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
                                                               queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reload() }
        }
        reload()
    }

    // MARK: - 通知

    func notify(_ text: String) {
        timer?.cancel()
        toast = text
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            self?.toast = ""
        }
    }

    // MARK: - 加号去向与连线（B9）

    /// 当前页面对应的入库去向：灵感库页 = 灵感库，衣橱页 = 衣橱。
    var addDestination: IngestDestination { tab == 1 ? .wardrobe : .look }

    /// 打开入库 sheet：先锁定本次去向，并立刻收掉连线。
    func beginIngest() {
        clearAddingDestination()
        ingest.begin(destination: addDestination)
        showingIngest = true
    }

    /// 点加号：置位连线/高亮，约 2 秒后自动清零（Menu 无展开/收起回调）。
    func flashAddingDestination() {
        let destination = tab == 1 ? 1 : 0
        addingDestination = destination
        addingLineTask?.cancel()
        addingLineTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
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
        // 到期清理是尽力而为：查询失败不阻塞启动，下次进最近删除/衣橱再清。
        _ = try? store.purgeExpiredTrash()
        reload()
        cutouts.resumePending()
    }

    func reload() {
        options = buildOptions()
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
        let records = store.looks(season: season)
        let counts = store.lookCounts(season: season)
        looks = records.map { record in
            let value = counts[record.id] ?? Look.Counts(hit: 0, alt: 0, miss: 0)
            return Look(id: record.id,
                        thumb_image_path: record.thumbImagePath,
                        preview_image_path: record.previewImagePath,
                        counts: value)
        }
        loaded.insert(0)
    }

    func choose(_ value: String) {
        guard season != value else { return }
        season = value
        settings.season = value
        store.saveSeason(value)
        needs = nil
        refreshLooks()
        revision += 1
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

    func image(paths: [String], edge: Int = 800, scale: CGFloat? = nil) async -> UIImage? {
        let displayScale = scale ?? UIScreen.main.scale
        let maxEdge = edge <= 0 ? Int.max : Int(CGFloat(edge) * displayScale)
        for path in paths where !path.isEmpty && !path.contains("..") {
            let key = path + "#" + String(maxEdge)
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
        let matches = store.matches(lookId: lookId).map { row -> Match in
            Match(slot: row.slot.garment,
                  item: row.item.flatMap { items[$0.id]?.garment },
                  status: row.status,
                  isEquivalent: row.isEquivalent,
                  fitDifference: row.fitDifference,
                  candidates: row.candidates.map { Candidate(id: $0.id, occupied: $0.occupied) })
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

    func deleteItem(_ id: String) throws {
        try store.deleteItems(ids: [id])
        reload()
    }

    func deleteItems(_ ids: [String], source: String = TrashSource.app.rawValue) throws {
        try store.deleteItems(ids: ids, source: source)
        reload()
    }

    // MARK: - 最近删除（回收站）

    /// 回收站列表；查询失败抛出（调用方展示错误/重试，不当作空）。
    func trashItems() throws -> [TrashedItem] { try store.trashItems() }

    func trashCount() throws -> Int { try store.trashCount() }

    /// 进衣橱 / 进最近删除时幂等清理到期项；查询/清理失败抛出，不吞成 0。
    @discardableResult
    func purgeExpiredTrashIfNeeded() throws -> Int {
        let purged = try store.purgeExpiredTrash()
        if purged > 0 { reload() }
        return purged
    }

    /// 找回单品：只恢复单品本身（灵感手动指定不恢复）；找回后若抠图还是 pending 则重新入队。
    func restoreTrashItem(_ id: String) throws {
        let restored = try store.restoreTrashItem(id: id)
        reload()
        if restored.cutoutStatus == CutoutQueue.Status.pending {
            cutouts.enqueue(itemId: restored.id)
        }
    }

    func purgeTrashItem(_ id: String) throws {
        try store.purgeTrashItem(id: id)
        reload()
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
                  themeColor: String? = nil,
                  selectedLookIds: Set<String>? = nil) {
        let result = store.packing(season: value,
                                   nights: nights,
                                   tendency: tendency,
                                   themeColor: themeColor,
                                   selectedLookIds: selectedLookIds)
        let items = Dictionary(uniqueKeysWithValues: store.wardrobeItems().map { ($0.id, $0) })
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
        tripPlan = PackingPlan(season: result.season,
                               nights: result.nights,
                               summary: PackingPlan.Summary(itemCount: result.summary.itemCount,
                                                            lookCount: result.summary.lookCount),
                               items: entries,
                               looks: outfits,
                               tendency: result.tendency,
                               themeColor: result.themeColor,
                               themeEmpty: result.themeEmpty,
                               skippedLookIds: result.skippedLookIds)
    }

    /// 出游页当前季度（`tripSeason`，可能与灵感库主季度不同）的全部灵感，供「调整灵感」sheet 使用。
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

    /// 衣橱里实际有衣服的色系（B6 主题色色系圆点行数据源；`group` 为 `ColorEngine.group` 原值）。
    var tripThemeOptions: [ThemeColorOption] {
        TripTendencyScoring.themeColorOptions(items: store.engineItems())
    }

    func declutter() -> DeclutterResult {
        let total = store.allLooks().count
        let outcome = store.declutter(nowMs: Int64((Date().timeIntervalSince1970 * 1000).rounded()))
        let items = Dictionary(uniqueKeysWithValues: store.wardrobeItems().map { ($0.id, $0) })
        return DeclutterResult(coldStart: outcome.coldStart,
                               totalLooks: outcome.totalLooks,
                               minLooksRequired: outcome.minLooksRequired,
                               items: outcome.items.compactMap { items[$0.id]?.garment })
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

    func exportBackup() {
        do {
            let service = BackupService(store: store, media: media)
            exportURL = try service.export()
        } catch {
            notify(message(error))
        }
    }

    func finishExport() {
        if let url = exportURL {
            try? FileManager.default.removeItem(at: url)
        }
        exportURL = nil
        notify("已导出备份")
    }

    func importBackup(url: URL) {
        do {
            let service = BackupService(store: store, media: media)
            try service.import(from: url)
            settings = store.settings()
            season = settings.season
            reload()
            notify("已恢复备份")
        } catch {
            notify("导入失败")
        }
    }
}

@MainActor
struct Album: View {
    @StateObject var book: Catalog
    @Binding var settings: Bool
    @Environment(\.scenePhase) private var phase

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
                Closet().navigationDestination(for: String.self) { route in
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
            if book.route.isEmpty && book.closetRoute.isEmpty && !book.isBatchEditing {
                HStack(alignment: .top, spacing: 0) {
                    tab("灵感库", 0)
                        .anchorPreference(key: AddPhotosAnchorKey.self, value: .bounds) { [.tab(0): $0] }
                        .acceptanceTemporaryFiles(book.media)
                    AddPhotos()
                    tab("衣橱", 1)
                        .anchorPreference(key: AddPhotosAnchorKey.self, value: .bounds) { [.tab(1): $0] }
                }
                .padding(.top, 10)
                .padding(.bottom, 4)
                .background(Color.paper)
                .overlay(alignment: .top) { Hairline(inset: 26) }
                .overlayPreferenceValue(AddPhotosAnchorKey.self) { anchors in
                    GeometryReader { proxy in
                        if let destination = book.addingDestination {
                            // 锚点取不到时仍保留可访问元素（只退化不画线），验收只看元素与去向。
                            AddingLine(start: anchors[.plus].map { CGPoint(x: proxy[$0].midX, y: proxy[$0].maxY) },
                                       end: anchors[.tab(destination)].map { CGPoint(x: proxy[$0].midX, y: proxy[$0].minY - 2) },
                                       label: destination == 1 ? "将存入衣橱" : "将存入灵感库")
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

// MARK: - 底栏加号连线（B9）

/// 底栏里参与连线的位置：加号与两个标签。
enum AddPhotosAnchor: Hashable {
    case plus
    case tab(Int)
}

struct AddPhotosAnchorKey: PreferenceKey {
    static let defaultValue: [AddPhotosAnchor: Anchor<CGRect>] = [:]

    static func reduce(value: inout [AddPhotosAnchor: Anchor<CGRect>],
                       nextValue: () -> [AddPhotosAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

/// 加号 → 目标标签的 0.5pt 墨色连线：0.18s 画入。
///
/// 线本身也是可访问元素（`add-photos-line`）；系统开了「减少动态效果」时不画线，
/// 同一个标识符改用 `accessibilityValue = highlight` 表达「目标标签闪一下」。
private struct AddingLine: View {
    let start: CGPoint?
    let end: CGPoint?
    let label: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    var body: some View {
        ZStack {
            if !reduceMotion, let start, let end {
                Path { path in
                    path.move(to: start)
                    path.addLine(to: end)
                }
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("add-photos-line")
        .accessibilityLabel(label)
        .accessibilityValue(reduceMotion ? "highlight" : "line")
        .onAppear {
            drawn = false
            withAnimation(.easeOut(duration: 0.18)) { drawn = true }
        }
    }
}

/// 底栏标签：指向目标时 28% 墨色 → 全墨；减少动态效果时改为闪一下。
private struct BottomTab: View {
    let title: String
    let index: Int
    @ObservedObject var book: Catalog

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinking = false

    private var pointing: Bool { book.addingDestination == index }

    var body: some View {
        Button {
            if book.tab == index && index == 0 { book.route = [] }
            if book.tab == index && index == 1 { book.closetRoute = [] }
            book.tab = index
        } label: {
            VStack(spacing: 5) {
                Text(title).font(Magazine.serif(15)).tracking(0.9)
                    .foregroundStyle(book.tab == index || pointing ? Color.ink : Color.ink.opacity(0.28))
                    .opacity(blinking ? 0.35 : 1)
                Circle().fill(book.tab == index ? Color.ink : Color.clear).frame(width: 3, height: 3)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onChange(of: pointing) {
            guard reduceMotion, pointing else { return }
            flash()
        }
    }

    /// 减少动态效果：不画线，目标标签闪两下。
    private func flash() {
        Task { @MainActor in
            for _ in 0..<2 {
                withAnimation(.easeInOut(duration: 0.12)) { blinking = true }
                try? await Task.sleep(for: .milliseconds(140))
                withAnimation(.easeInOut(duration: 0.12)) { blinking = false }
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }
}
