import Foundation
import Vision

enum SimilarPhotoCheck {
    struct Calibration: Sendable {
        let maximumDistance: Float
    }

    struct Reference: Sendable {
        let title: String
        let preview: URL
    }

    // 出具 iPhone 校准及独立验收结果后，才可填入通过验收的距离。
    static let approvedCalibration: Calibration? = nil

    @MainActor
    static func references(for garment: Garment, items: [WardrobeItem],
                           excludedIDs: Set<String> = [], media: MediaStore) -> [Reference] {
        guard approvedCalibration != nil else { return [] }
        let piece = RecognizedPiece(layers: garment.layers ?? [], styleType: garment.style_type ?? "",
                                    fit: garment.fit ?? "", colorName: garment.color_name ?? "",
                                    colorHex: garment.color_hex ?? "", bbox: garment.bbox ?? [])
        let ranked = PhotoCandidateRanking.rank(piece, items: items, preset: true)
        return ranked.lazy.filter { entry in
            (entry.tier ?? Int.max) <= 1 && (entry.colorCloseness ?? 0) >= 0.8
                && !excludedIDs.contains(entry.item.id) && !entry.item.previewImagePath.isEmpty
        }.prefix(15).map { entry in
            Reference(title: AppLanguage.garmentTitle(color: entry.item.colorName, style: entry.item.styleType),
                      preview: media.url(for: entry.item.previewImagePath))
        }
    }

    static func bestMatch(_ incoming: URL, references: [Reference], calibration: Calibration) -> Reference? {
        guard !references.isEmpty, !Task.isCancelled, let target = feature(for: incoming) else { return nil }
        var nearest: Reference?
        var minimum = calibration.maximumDistance
        for item in references {
            guard !Task.isCancelled else { return nil }
            guard let candidate = feature(for: item.preview) else { continue }
            var distance: Float = 0
            guard (try? target.computeDistance(&distance, to: candidate)) != nil, distance < minimum else { continue }
            minimum = distance
            nearest = item
        }
        return nearest
    }

    private static func feature(for image: URL) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        let handler = VNImageRequestHandler(url: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        return request.results?.first as? VNFeaturePrintObservation
    }
}
