import UIKit

/// 仅在用户确认后进入。编号只在当前组内有效；缺号、重号不能改变框的顺序。
enum ConfirmedCropRecognition {
    static func run(image: Data, boxes: [CGRect], service: CloudVisionClient) async -> [RecognizedGarment?]? {
        guard service.usesPresetRouting, (1...12).contains(boxes.count),
              let source = UIImage(data: image)?.cgImage else { return nil }
        var result = [RecognizedGarment?]()
        for start in stride(from: 0, to: boxes.count, by: 4) {
            let group = boxes[start..<min(start + 4, boxes.count)]
            guard !Task.isCancelled, let jpeg = montage(source, group),
                  let values = await service.recognizeConfirmedGroup(jpeg, count: group.count),
                  !Task.isCancelled else { return nil }
            result.append(contentsOf: values)
        }
        return result
    }

    private static func montage(_ source: CGImage, _ group: ArraySlice<CGRect>) -> Data? {
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let scale = CGAffineTransform(scaleX: CGFloat(source.width), y: CGFloat(source.height))
        var images = [UIImage]()
        for rect in group {
            guard !rect.isEmpty, bounds.contains(rect),
                  let cropped = source.cropping(to: rect.applying(scale).integral) else { return nil }
            images.append(UIImage(cgImage: cropped))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: images.count == 1 ? 512 : 1024, height: images.count > 2 ? 1024 : 512)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            for (index, image) in images.enumerated() {
                let x = CGFloat(index % 2) * 512
                let y = CGFloat(index / 2) * 512
                UIColor.white.setFill()
                ctx.fill(CGRect(x:x+3, y:y+3, width:506, height:506))
                let label = CGRect(x:x+3, y:y+3, width:506, height:49)
                UIColor.black.setFill()
                ctx.fill(label)
                (String(index + 1) as NSString).draw(in:label, withAttributes:[
                    .font:UIFont.systemFont(ofSize:40), .foregroundColor:UIColor.white, .paragraphStyle:style
                ])
                let frame = CropBox.fittedImage(image.size, in:CGSize(width:504, height:452))
                image.draw(in:frame.offsetBy(dx:x+4, dy:y+54))
            }
        }
    }
}
