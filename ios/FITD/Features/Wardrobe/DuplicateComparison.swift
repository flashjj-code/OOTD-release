import SwiftUI

struct DuplicateComparison: View {
    let newImage: UIImage?
    let crop: [Double]?
    let newURL: URL
    let newTitle: String
    let existing: SimilarPhotoCheck.Reference
    var existingCrop: [Double]? = nil
    var existingLabel = "衣橱已有"
    var lookPhotoNumber: Int? = nil
    @State private var zoomed: Zoom?

    var body: some View {
        let newHint = lookPhotoNumber.map { AppLanguage.text("放大照片 %@", String($0)) }
            ?? AppLanguage.text("dup.zoom.new", newTitle)
        let oldHint = lookPhotoNumber == nil
            ? AppLanguage.text("dup.zoom.old", existing.title)
            : AppLanguage.text(existingLabel == "本次照片" ? "dup.zoom.batch" : "dup.zoom.look")
        HStack(alignment: .top, spacing: 12) {
            tile(label: "照片中", title: newTitle, image: newImage, crop: crop, url: newURL, hint: newHint)
            tile(label: existingLabel, title: existing.title, image: UIImage(contentsOfFile: existing.preview.path),
                 crop: existingCrop, url: existing.preview, hint: oldHint)
        }
        .sheet(item: $zoomed) { zoom in
            ScrollView([.vertical, .horizontal]) {
                BatchImage(image: UIImage(contentsOfFile: zoom.url.path), crop: zoom.crop)
                    .frame(minWidth: 320, minHeight: 420)
            }
            .overlay(alignment: .topTrailing) {
                Button(AppLanguage.text("关闭")) { zoomed = nil }.padding()
            }
        }
    }

    private func tile(label: String, title: String, image: UIImage?, crop: [Double]?,
                      url: URL, hint: String) -> some View {
        VStack(alignment: .leading) {
            Text(AppLanguage.text(label)).font(.caption)
            if let image {
                Button { zoomed = Zoom(url: url, crop: crop) } label: {
                    BatchImage(image: image, crop: crop).frame(height: 100)
                }.buttonStyle(.plain).accessibilityLabel(hint)
            } else {
                Text(AppLanguage.text("图片载入失败")).font(.caption)
            }
            Text(title).font(.caption)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct Zoom: Identifiable {
        let url: URL
        let crop: [Double]?
        var id: URL { url }
    }
}
