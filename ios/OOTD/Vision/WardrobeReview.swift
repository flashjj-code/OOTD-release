import Foundation

/// 每张照片一个实例，待拆分时不持有可直接保存的单件。
@MainActor
final class WardrobeReview {
    enum State: Equatable {
        case idle
        case recognizing
        case single(RecognizedGarment)
        case submitted([CGRect])
        case pendingSplit(boxes: [CGRect], suggestedCount: Int)
        case failed(VisionFailureStage)
    }

    private(set) var state: State = .idle
    private let image: Data
    private let service: VisionService
    private let detect: @Sendable (Data) async throws -> [CGRect]
    private let counter: CloudVisionClient?
    private let recount: (@Sendable (Data) async -> Int?)?
    private var singleOnly = false
    private var countedOne = false
    private var generation = 0
    private var singleJob: Task<RecognizedGarment?, Never>?
    private var countJob: Task<Int?, Never>?
    private(set) var checkCount = false
    private(set) var detected: [CGRect]?
    private let delay: Duration

    init(image: Data, service: VisionService,
         detect: @escaping @Sendable (Data) async throws -> [CGRect],
         delay: Duration = .seconds(5), counter: CloudVisionClient? = nil,
         recount: (@Sendable (Data) async -> Int?)?) {
        self.image = image
        self.service = service
        self.detect = detect
        self.delay = delay
        self.counter = counter
        self.recount = recount
    }

    static let recountEnabled = true

    #if canImport(Vision)
    convenience init(image: Data, service: VisionService) {
        let counter: CloudVisionClient?
        if Self.recountEnabled, let cloud = service as? CloudVisionClient, cloud.usesPresetRouting {
            // 独立诊断状态，计数失败不能覆盖单件失败阶段。
            counter = CloudVisionClient(config: cloud.config, session: cloud.session)
        } else { counter = nil }
        self.init(image: image, service: service, detect: { data in
            return try await Task.detached(priority: .userInitiated) { try ForegroundBoxes.detect(data) }.value
        }, counter: counter, recount: nil)
        if (service as? CloudVisionClient)?.usesPresetRouting != true { singleOnly = true }
    }
    #endif

    /// 只有恰好一个本机框允许自动上传。取消不视为检测失败。
    func prepare() async {
        guard !singleOnly, detected == nil, !Task.isCancelled else { return }
        let token = generation
        let boxes: [CGRect]
        do { boxes = try await detect(image) }
        catch is CancellationError { return }
        catch { boxes = [] }
        guard token == generation, !Task.isCancelled else { return }
        detected = boxes
        if boxes.count != 1 && !singleOnly {
            state = .pendingSplit(boxes: boxes, suggestedCount: boxes.count)
        }
    }

    static func start(_ photos: [WardrobeReview]) async {
        for photo in photos {
            guard !Task.isCancelled else { return }
            await photo.prepare()
        }
        for photo in photos {
            guard !Task.isCancelled else { return }
            if photo.state == .idle && (photo.singleOnly || photo.detected?.count == 1) {
                await photo.recognize()
            }
        }
    }

    func recognize() async {
        let initial = generation
        if detected == nil && !singleOnly { await prepare() }
        guard initial == generation, singleOnly || detected?.count == 1 else { return }
        switch state {
        case .idle, .failed: break
        default: return
        }
        guard !Task.isCancelled else { return }
        generation += 1
        let token = generation
        state = .recognizing
        let service = self.service, data = image, delay = self.delay
        let single = Task { await service.recognizeSingle(imageData: data) }
        singleJob = single
        let count: Task<Int?, Never>?
        if !singleOnly, !countedOne, counter != nil || recount != nil {
            count = Task { [counter, recount] in
                for attempt in 0...1 {
                    if attempt == 1 {
                        do { try await Task.sleep(for: delay) } catch { return nil }
                    }
                    guard !Task.isCancelled else { return nil }
                    guard let counter else {
                        if let n = await recount?(data), n > 0 { return n }
                        continue
                    }
                    guard let answer = await counter.wardrobeCount(data) else { continue }
                    // 两路已并发启动。计数先返回也要保留单件，才能比较品类。
                    guard let item = await single.value, let category = WardrobeCount.category(item),
                          !answer.categories.isEmpty, !answer.categories.contains(category) else { return answer.number }
                    guard !Task.isCancelled else { return nil }
                    guard let tie = await counter.wardrobeCount(data, thinking:true) else { return nil }
                    // 定夺为一件但也不支持单件的品类，仍存单件，按未复核保留漏件提示。
                    return tie.number == 1 && !tie.categories.contains(category) ? nil : tie.number
                }
                return nil
            }
        } else { count = nil }
        countJob = count
        await withTaskCancellationHandler {
            defer {
                if token == generation {
                    singleJob = nil
                    countJob = nil
                    if Task.isCancelled { state = .idle }
                }
            }
            if let count {
                let n = await count.value
                guard token == generation, !Task.isCancelled else { return }
                if let n, n > 1 {
                    single.cancel()
                    state = .pendingSplit(boxes: detected ?? [], suggestedCount: n)
                    return
                }
                countedOne = n == 1
                checkCount = !countedOne
            }
            let value = await single.value
            guard token == generation, !Task.isCancelled else { return }
            state = value.map(State.single) ?? .failed(service.lastFailureStage)
        } onCancel: {
            count?.cancel()
            single.cancel()
        }
    }

    func cancel() {
        generation += 1
        countJob?.cancel()
        singleJob?.cancel()
        countJob = nil
        singleJob = nil
        if state == .recognizing { state = .idle }
    }

    func turnOffSplit() async {
        guard !Task.isCancelled else { return }
        if state == .recognizing && singleJob == nil { cancel() }
        singleOnly = true
        checkCount = false
        countJob?.cancel()
        if let single = singleJob {
            generation += 1
            let token = generation
            let item = await single.value
            guard token == generation, !Task.isCancelled else { return }
            singleJob = nil
            countJob = nil
            state = item.map(State.single) ?? .failed(service.lastFailureStage)
        } else {
            if case .single = state { return }
            state = .idle
            await recognize()
        }
    }

    func beginSplit(boxes: [CGRect]) {
        cancel()
        state = .pendingSplit(boxes: boxes, suggestedCount: boxes.count)
    }

    /// 仅把用户确认过的框交给后续裁图上传；没有确认时不触发回调。
    func confirmBoxes(_ boxes: [CGRect], submit: (Data, [CGRect]) async -> Bool) async {
        guard case .pendingSplit = state, (1...12).contains(boxes.count), !Task.isCancelled,
              boxes.allSatisfy({ $0.width > 0 && $0.height > 0 && $0.minX >= 0 && $0.minY >= 0 &&
                                $0.maxX <= 1 && $0.maxY <= 1 }) else { return }
        let pending = state
        let token = generation
        state = .recognizing
        let success = await submit(image, boxes)
        guard token == generation else { return }
        state = success && !Task.isCancelled ? .submitted(boxes) : pending
    }
}
