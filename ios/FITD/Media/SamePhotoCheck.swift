import Foundation

/// All URLs refer to prepared media or read-only wardrobe thumbnails.
enum SamePhotoCheck {
    struct Candidate: Sendable {
        let key: String
        let source: UUID
        var thumbnail: URL
        var preview: URL
        let excludedExisting: Set<URL>
        var comparisonURL: URL? = nil
        var comparisonCrop: [Double]? = nil
        var similarReferences = [SimilarPhotoCheck.Reference]()
    }

    struct Crop: Sendable {
        let original: URL
        let box: [Double]
    }

    static func acceptanceDelay() async {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--fitd-ui-acceptance"),
           ProcessInfo.processInfo.environment["FITD_WALK_DELAY_DUPLICATE"] == "1" {
            try? await Task.sleep(for: .seconds(8))
        }
        #endif
    }

    struct Scan: Sendable {
        var matches = [String: [Match]]()
        var timedOut = false
        var failed = false
    }

    static func scan(_ input: [Candidate], crops: [String: Crop], against existing: [URL],
                     beforeWork: @escaping @Sendable () async -> Void = {}) async -> Scan {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        let (stream, continuation) = AsyncStream<Scan>.makeStream()
        let work = Task.detached {
            var temporary = [URL]()
            defer {
                for url in temporary { try? FileManager.default.removeItem(at: url) }
                continuation.finish()
            }
            await beforeWork()
            guard !Task.isCancelled else { return }
            var prepared = input
            let grouped = Dictionary(grouping: input.indices.compactMap { index in
                crops[input[index].key].map { (index: index, crop: $0) }
            }, by: { $0.crop.original })
            for (original, entries) in grouped {
                guard !Task.isCancelled else { return }
                let results = await ImagePipeline.cropBatch(originalURL: original, bboxes: entries.map { $0.crop.box })
                var failed = results.count != entries.count
                for (entry, result) in zip(entries, results) {
                    switch result {
                    case .success(let photo):
                        temporary += [photo.originalURL, photo.previewURL, photo.thumbURL]
                        prepared[entry.index].comparisonURL = original
                        prepared[entry.index].comparisonCrop = entry.crop.box
                        prepared[entry.index].thumbnail = photo.thumbURL
                        prepared[entry.index].preview = photo.previewURL
                    case .failure:
                        failed = true
                    }
                }
                if failed {
                    continuation.yield(Scan(failed: true))
                    return
                }
            }
            guard let same = run(prepared, against: existing) else { return }
            guard let calibration = SimilarPhotoCheck.approvedCalibration,
                  prepared.contains(where: { !$0.similarReferences.isEmpty }) else {
                continuation.yield(Scan(matches: same))
                return
            }
            continuation.yield(Scan(matches: same, timedOut: true))
            var combined = same
            for candidate in prepared where same[candidate.key]?.contains(where: { $0.priorKey == nil }) != true {
                guard !Task.isCancelled else { return }
                if let reference = SimilarPhotoCheck.bestMatch(candidate.preview,
                    references: candidate.similarReferences, calibration: calibration) {
                    combined[candidate.key, default: []].insert(
                        Match(priorKey: nil, photoIndex: nil, reference: reference.preview, similar: reference), at: 0)
                }
            }
            continuation.yield(Scan(matches: combined))
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            continuation.finish()
        }
        defer {
            timer.cancel()
            work.cancel()
            continuation.finish()
        }
        var completed = Scan(timedOut: true)
        for await result in stream { completed = result }
        return completed
    }

    struct Match: Sendable {
        let priorKey: String?
        let photoIndex: Int?
        let reference: URL?
        var similar: SimilarPhotoCheck.Reference? = nil
        var referenceCrop: [Double]? = nil
    }

    static func run(_ incoming: [Candidate], against existing: [URL]) -> [String: [Match]]? {
        var stored = [(URL, PhotoPrint)]()
        for url in existing {
            guard !Task.isCancelled else { return nil }
            if let print = PhotoPrint(url: url) { stored.append((url, print)) }
        }
        var matches = [String: [Match]]()
        var previous = [(Candidate, PhotoPrint)]()
        let sources = incoming.reduce(into: [UUID]()) { sources, candidate in
            if !sources.contains(candidate.source) { sources.append(candidate.source) }
        }
        for candidate in incoming {
            guard !Task.isCancelled else { return nil }
            guard let print = PhotoPrint(url: candidate.thumbnail) else { continue }
            let alternate = ImagePipeline.blackBorderPhotoPrint(preview: candidate.preview)
            func matchesReference(_ reference: PhotoPrint) -> Bool {
                print.matches(reference) || alternate?.matches(reference) == true
            }
            if let hit = stored.first(where: { !candidate.excludedExisting.contains($0.0) && matchesReference($0.1) }) {
                matches[candidate.key] = [Match(priorKey: nil, photoIndex: nil, reference: hit.0)]
            } else {
                let hits = previous.compactMap { other, reference -> Match? in
                    guard other.source != candidate.source, matchesReference(reference) else { return nil }
                    return Match(priorKey: other.key, photoIndex: sources.firstIndex(of: other.source).map { $0 + 1 },
                                 reference: other.comparisonURL ?? other.preview, referenceCrop: other.comparisonCrop)
                }
                if !hits.isEmpty { matches[candidate.key] = hits }
            }
            previous.append((candidate, print))
        }
        return matches
    }
}
