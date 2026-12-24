import SwiftUI

/// 一个对象只拥有一张照片的两份草稿。切换不会覆盖已编辑内容。
@MainActor @Observable
final class ImportPhoto: Identifiable {
    enum Phase { case waiting, counting, queued, recognizing, pending, failed, ready }
    nonisolated let id = UUID()
    let source: PreparedPhoto
    var image: UIImage?
    var review: WardrobeReview?
    var phase = Phase.waiting
    var split = false
    var one: Garment?
    var boxes: [Garment] = []
    var expected = 0
    var initialBoxCount = 0
    var savedCount = 0
    var checkCount = false
    var failedKeys = Set<String>()
    var retryKey: String?
    var splitReady = false
    var dirty = Set<String>()
    private enum Field { case style, color, layers }
    /// 用户在结果页改过的字段。重新识别只更新其余字段。
    private var manualFields: [String:Set<Field>] = [:]
    var manualSingle = false
    var forceSingle = false
    var userSplit: Bool?

    init(_ source:PreparedPhoto) { self.source = source }

    var remaining: Int {
        SplitLayout.remaining(expected:expected, initial:initialBoxCount, boxes:boxes.count, saved:savedCount)
    }

    var hasManualContent: Bool {
        guard manualSingle, let one else { return false }
        return ([one.style_type, one.color_name, one.color_hex, one.layer] + (one.layers ?? []).map(Optional.some))
            .contains { !($0 ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }

    func updateBox(_ updated:Garment, key:String) {
        guard let index = boxes.firstIndex(where:{ $0.selfKey == key }) else { return }
        let old = boxes[index]
        if updated.style_type != old.style_type { manualFields[key,default:[]].insert(.style) }
        if updated.color_name != old.color_name || updated.color_hex != old.color_hex {
            manualFields[key,default:[]].insert(.color)
        }
        if updated.layers != old.layers { manualFields[key,default:[]].insert(.layers) }
        boxes[index] = updated
        if updated.valid {
            failedKeys.remove(key)
            dirty.remove(key)
        }
    }

    /// 回填裁图结果。手填且非空的字段保留，模型的空值不覆盖已有内容。
    func fillBox(_ value:RecognizedGarment?, at index:Int) {
        let old = boxes[index], key = old.selfKey
        let manual = manualFields[key] ?? []
        let keepsStyle = manual.contains(.style) && Garment.filled(old.style_type)
        guard let value else {
            if !(keepsStyle && old.valid) { failedKeys.insert(key) }
            return
        }
        var g = Ingest.garment(value)
        g.bbox = old.bbox
        g.localKey = old.localKey
        if keepsStyle || value.styleType.isEmpty { g.style_type = old.style_type }
        let hasColor = Garment.filled(old.color_name) || Garment.filled(old.color_hex)
        if hasColor && (manual.contains(.color) || value.colorName.isEmpty) {
            g.color_name = old.color_name
            g.color_hex = old.color_hex
        }
        if !(old.layers ?? []).isEmpty && (manual.contains(.layers) || value.layers.isEmpty) {
            g.layers = old.layers
        }
        if value.styleType.isEmpty && !keepsStyle { failedKeys.insert(key) }
        else { failedKeys.remove(key) }
        dirty.remove(key)
        boxes[index] = g
    }

    var cropIndices: [Int] {
        boxes.indices.filter {
            let piece = boxes[$0]
            if let retryKey { return piece.selfKey == retryKey }
            return dirty.contains(piece.selfKey) || !Garment.filled(piece.style_type)
        }
    }

    func removeBox(at index:Int) {
        failedKeys.remove(boxes[index].selfKey)
        dirty.remove(boxes[index].selfKey)
        manualFields[boxes[index].selfKey] = nil
        boxes.remove(at:index)
    }

    var missing: Bool { !failedKeys.isEmpty || remaining > boxes.count }
    var ready: [Garment] {
        if split { return phase == .ready ? boxes.filter { !failedKeys.contains($0.selfKey) && $0.valid && $0.bbox?.count == 4 } : [] }
        guard phase == .ready || phase == .failed, let one, one.valid else { return [] }
        return [one]
    }

    static func piece(box:CGRect, value:RecognizedGarment? = nil) -> Garment {
        var g = value.map(Ingest.garment) ?? Garment.blank
        g.localKey = UUID().uuidString
        g.bbox = [Double(box.minX),Double(box.minY),Double(box.width),Double(box.height)]
        return g
    }
}

@MainActor @Observable
final class WardrobeImport {
    private(set) var photos: [ImportPhoto]
    private let service: VisionService
    private var worker: Task<Void,Never>?
    private var active: UUID?
    private var revision = 0
    private(set) var counting = true
    private(set) var progress = 0
    private(set) var completed = 0
    private(set) var saving = false
    var notice = ""
    var pending: [ImportPhoto] { photos.filter { $0.phase == .pending } }
    var queued: [ImportPhoto] { photos.filter { $0.phase == .queued || $0.phase == .recognizing } }
    var busy: Bool { counting || !queued.isEmpty || saving }
    var validCount: Int { photos.reduce(0) { $0 + $1.ready.count } }

    var reminder: String {
        let failures = photos.filter { $0.phase == .failed && $0.ready.isEmpty }.count
        let incomplete = photos.filter { $0.phase == .ready }.reduce(0) {
            $0 + ($1.split ? $1.boxes.count : 1) - $1.ready.count
        }
        var reasons = [String]()
        if !pending.isEmpty { reasons.append("\(pending.count) 张没拆分") }
        if failures > 0 { reasons.append("\(failures) 张识别失败") }
        if incomplete > 0 { reasons.append("\(incomplete) 件没填完") }
        return reasons.isEmpty ? "" : "还有 " + reasons.joined(separator:"，")
    }

    private let readPreview: @MainActor (URL) async -> Data?

    init(_ sources:[PreparedPhoto], service:VisionService, readPreview: @escaping @MainActor (URL) async -> Data? = {
        try? await ImagePipeline.downsampledJPEGAsync(url:$0, edge:1024, quality:0.8)
    }) {
        self.readPreview = readPreview
        photos = sources.map { ImportPhoto($0) }
        self.service = service
    }

    private func prepare(_ photo:ImportPhoto) async {
        let token = revision
        let loaded = await readPreview(photo.source.previewURL)
        guard token == revision, !Task.isCancelled else { return }
        guard let data = loaded else { photo.phase = .failed; return }
        // 数件数前就显示缩略图，不等本机检测完。
        photo.image = UIImage(data:data)
        let review: WardrobeReview
        #if DEBUG && targetEnvironment(simulator)
        if ["batch-upload","batch-bounds"].contains(AcceptanceFixture.scenario ?? "") {
            let index = photos.firstIndex { $0.id == photo.id }
            let bounds = AcceptanceFixture.scenario == "batch-bounds"
            let count = bounds ? (index == 0 ? 1 : 13) : (index == 0 ? 0 : 1)
            let mock = Array(repeating:CGRect(x:0.1,y:0.1,width:0.8,height:0.8), count:count)
            review = WardrobeReview(image:data,service:service,detect:{ _ in
                // 只供走查停在首张的数件数状态。
                if index == 0, ProcessInfo.processInfo.environment["OOTD_WALK_COUNT_DELAY"] == "1" {
                    try await Task.sleep(for:.seconds(6))
                }
                return mock
            },delay:.zero,recount:{ _ in bounds ? 3 : nil })
        } else {
            review = WardrobeReview(image:data,service:service)
        }
        #else
        review = WardrobeReview(image:data,service:service)
        #endif
        await review.prepare()
        guard token == revision, !Task.isCancelled else { return }
        guard let detected = review.detected else {
            // 用户取消不会变为零框失败，也不能加入上传队列。
            photo.phase = .waiting
            return
        }
        photo.review = review
        if photo.boxes.isEmpty { photo.boxes = detected.map { ImportPhoto.piece(box:$0) } }
        photo.initialBoxCount = detected.count
        photo.expected = detected.count
        photo.split = photo.userSplit ?? (detected.count != 1)
        photo.phase = photo.split ? .pending : .queued
    }

    func start() {
        guard worker == nil, counting else { return }
        worker = Task { @MainActor in
            for (i, photo) in photos.enumerated() {
                guard !Task.isCancelled else { return }
                progress = i + 1
                photo.phase = .counting
                await prepare(photo)
            }
            guard !Task.isCancelled else { return }
            counting = false
            worker = nil
            pump()
        }
    }

    func cancel() {
        revision += 1
        worker?.cancel()
        worker = nil
        active = nil
        photos.forEach { $0.review?.cancel() }
    }

    private func interrupt(_ photo:ImportPhoto) {
        if active == photo.id {
            revision += 1
            worker?.cancel()
            photo.review?.cancel()
            worker = nil
            active = nil
        }
    }

    func toggle(_ photo:ImportPhoto) {
        guard photo.phase != .counting && photo.phase != .waiting && !saving else { return }
        interrupt(photo)
        photo.retryKey = nil
        photo.split.toggle()
        photo.userSplit = photo.split
        if photo.split {
            photo.phase = photo.review == nil ? .queued : (photo.splitReady ? .ready : .pending)
        } else {
            photo.forceSingle = true
            photo.checkCount = false
            if photo.manualSingle { photo.phase = photo.hasManualContent ? .failed : .queued }
            else { photo.phase = photo.one == nil ? .queued : .ready }
        }
        pump()
    }

    func editSplit(_ photo:ImportPhoto) {
        guard !saving, photo.phase != .recognizing else { return }
        if !photo.split { toggle(photo) }
        else if photo.review == nil { retry(photo) }
    }

    func confirm(_ photo:ImportPhoto) {
        guard photo.split, SplitLayout.canConfirm(photo.boxes.count), !saving,
              photo.phase == .pending || photo.phase == .ready || photo.phase == .failed else { return }
        photo.phase = .queued
        pump()
    }

    func retryPiece(_ photo:ImportPhoto, key:String) {
        guard photo.phase == .ready, photo.split, photo.failedKeys.contains(key), !saving else { return }
        photo.retryKey = key
        photo.phase = .queued
        pump()
    }

    func retry(_ photo:ImportPhoto) {
        guard photo.phase == .failed && !saving else { return }
        if photo.split && photo.review != nil && !SplitLayout.canConfirm(photo.boxes.count) {
            photo.phase = .pending
            return
        }
        photo.phase = .queued
        pump()
    }

    private func pump() {
        guard worker == nil, !counting else { return }
        guard let next = photos.first(where:{ $0.phase == .queued }) else { completed = 0; return }
        let token = revision
        active = next.id
        next.phase = .recognizing
        worker = Task { @MainActor in
            guard token == revision, !Task.isCancelled else { return }
            if next.review == nil { await prepare(next) }
            guard token == revision, !Task.isCancelled else { return }
            if let review = next.review, next.phase != .pending, next.phase != .waiting {
                if next.split { await recognizeCrops(next, review:review, token:token) }
                else {
                    if next.forceSingle { await review.turnOffSplit() }
                    else { await review.recognize() }
                    guard token == revision, !Task.isCancelled else { return }
                    switch review.state {
                    case .single(let garment):
                        if !next.hasManualContent { next.one = Ingest.garment(garment) }
                        next.manualSingle = false
                        next.checkCount = review.checkCount
                        next.phase = .ready
                    case .pendingSplit(_,let count):
                        next.expected = count
                        next.split = true
                        next.phase = .pending
                    default: next.phase = .failed
                    }
                }
            }
            guard token == revision, !Task.isCancelled else { return }
            completed += 1
            worker = nil
            active = nil
            pump()
        }
    }

    private func recognizeCrops(_ photo:ImportPhoto, review:WardrobeReview, token:Int) async {
        let indices = photo.cropIndices
        photo.retryKey = nil
        if indices.isEmpty { photo.phase = .ready; photo.splitReady = true; return }
        let rects = indices.compactMap { i -> CGRect? in
            let garment = photo.boxes[i]
            guard let b = garment.bbox, b.count == 4 else { return nil }
            return CGRect(x:b[0],y:b[1],width:b[2],height:b[3])
        }
        guard rects.count == indices.count, !rects.isEmpty else { photo.phase = .pending; return }
        review.beginSplit(boxes:rects)
        await review.confirmBoxes(rects) { data, boxes in
            let values: [RecognizedGarment?]?
            if let cloud = service as? CloudVisionClient {
                values = await ConfirmedCropRecognition.run(image:data,boxes:boxes,service:cloud)
            } else {
                #if DEBUG && targetEnvironment(simulator)
                values = await service.recognizeMulti(imageData:data)?.map {
                    RecognizedGarment(styleType:$0.styleType,fit:"",colorName:$0.colorName,colorHex:$0.colorHex,layers:$0.layers)
                }
                #else
                values = nil
                #endif
            }
            guard !Task.isCancelled, token == revision, let values else { return false }
            for (position,index) in indices.enumerated() {
                photo.fillBox(values.indices.contains(position) ? values[position] : nil, at:index)
            }
            return true
        }
        guard !Task.isCancelled, token == revision else { return }
        if case .submitted = review.state {
            photo.phase = .ready
            photo.splitReady = true
        } else { photo.phase = .failed }
    }

    func remove(_ photo:ImportPhoto, at index:Int? = nil) {
        if let index, photo.boxes.indices.contains(index) {
            photo.removeBox(at:index)
            if !photo.boxes.isEmpty { return }
        }
        photos.removeAll { $0.id == photo.id }
    }

    func save(_ ingest:Ingest) async {
        guard !busy, validCount > 0 else { return }
        saving = true
        defer { saving = false }
        notice = ""
        let capture = CaptureService(store:ingest.store, media:ingest.media)
        var committed = [CaptureService.CapturedRow]()
        var saved = Set<String>()
        do {
            let fault = AcceptanceSaveFailureHook.consume()
            for photo in photos {
                let pieces = photo.ready
                guard !pieces.isEmpty else { continue }
                if photo.split {
                    let crops = await capture.preCropPieces(pieces,from:photo.source)
                    let result = try capture.savePieces(pieces,from:photo.source,fault:fault,preCropped:crops)
                    committed.append(.init(kind:.item,ids:result.ids))
                    result.savedIndices.forEach { saved.insert(pieces[$0].selfKey) }
                } else {
                    let id = try capture.saveItem(pieces[0],from:photo.source,fault:fault)
                    committed.append(.init(kind:.item,ids:[id]))
                    saved.insert(pieces[0].selfKey)
                }
            }
        } catch {
            var residuals = capture.rollback(committed)
            if let failure = error as? CaptureRollbackFailure { residuals.append(contentsOf:failure.residuals) }
            notice = residuals.isEmpty ? "保存失败，未写入任何内容" : "保存失败，有 \(residuals.count) 项未能回滚，请检查后重试"
            return
        }
        for photo in photos where photo.split && photo.phase == .ready {
            photo.savedCount += photo.boxes.filter { saved.contains($0.selfKey) }.count
            photo.boxes.removeAll { saved.contains($0.selfKey) }
        }
        photos.removeAll { p in
            if p.split { return p.phase == .ready && p.boxes.isEmpty }
            return p.one.map { saved.contains($0.selfKey) } ?? false
        }
        if photos.isEmpty { ingest.onSaved?(saved.count,false) }
        else { ingest.onToast?("已放进衣橱 · \(saved.count) 件") }
    }
}
