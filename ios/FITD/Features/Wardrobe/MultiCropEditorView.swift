import SwiftUI

enum CropBox {
    static func fittedImage(_ image: CGSize, in canvas: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, canvas.width > 0, canvas.height > 0 else { return .zero }
        let scale = min(canvas.width / image.width, canvas.height / image.height)
        let w = image.width * scale, h = image.height * scale
        return CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
    }

    static func rect(_ box: [Double], in image: CGRect) -> CGRect {
        let b = clamp(box)
        return CGRect(x: image.minX + image.width * CGFloat(b[0]), y: image.minY + image.height * CGFloat(b[1]),
                      width: image.width * CGFloat(b[2]), height: image.height * CGFloat(b[3]))
    }

    static func clamp(_ input: [Double]) -> [Double] {
        guard input.count == 4 else { return [0.1,0.1,0.8,0.8] }
        let x = min(0.95,max(0,input[0]))
        let y = min(0.95,max(0,input[1]))
        return [x,y,min(1-x,max(0.05,input[2])),min(1-y,max(0.05,input[3]))]
    }
    static func move(_ start: [Double], corner: Int, dx: Double, dy: Double) -> [Double] {
        var b = clamp(start)
        let right = b[0]+b[2], bottom = b[1]+b[3]
        if corner == 4 {
            b[0] = min(1-b[2],b[0]+dx)
            b[1] = min(1-b[3],b[1]+dy)
        } else {
            if corner % 2 == 0 {
                b[0] = max(0,min(right-0.05,b[0]+dx))
                b[2] = right-b[0]
            } else { b[2] += dx }
            if corner < 2 {
                b[1] = max(0,min(bottom-0.05,b[1]+dy))
                b[3] = bottom-b[1]
            } else { b[3] += dy }
        }
        return clamp(b)
    }
}

struct CropOverlayView: View {
    @Binding var piece: Garment
    @Binding var dragging: Bool
    let imageRect: CGRect
    var selectedNumber: Int? = nil
    var onBodyTap: ((CGPoint) -> Void)? = nil
    @State private var start: [Double]?
    var body: some View {
        let rect = CropBox.rect(piece.bbox ?? [], in: imageRect)
        let w = rect.width, h = rect.height, x = rect.minX, y = rect.minY
        ZStack(alignment:.topLeading) {
            Rectangle().fill(.white.opacity(0.08)).overlay(Rectangle().stroke(.white,lineWidth:2))
                .frame(width:w,height:h).contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AppLanguage.text("裁切框")).accessibilityIdentifier("crop-center")
                .accessibilityValue(selectedNumber.map { AppLanguage.text("第 %@ 件", String($0)) } ?? "")
                .accessibilityActions { movement(4) }
                .highPriorityGesture(drag(4)).position(x:x+w/2,y:y+h/2)
            ForEach(0..<4,id:\.self) { corner in
                Circle().fill(.white).frame(width:12,height:12)
                    .overlay(Circle().strokeBorder(Color.ink.opacity(0.35),lineWidth:0.5))
                    .frame(width:44,height:44).contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AppLanguage.text("裁切角 %@", String(corner + 1))).accessibilityIdentifier("crop-corner-\(corner)")
                    .accessibilityActions { movement(corner) }
                    .highPriorityGesture(drag(corner))
                    .position(x:x+(corner % 2 == 1 ? w : 0),y:y+(corner >= 2 ? h : 0))
            }
        }
    }
    @ViewBuilder private func movement(_ corner:Int) -> some View {
        Button(AppLanguage.text("向左移动")) { adjust(corner,-0.02,0) }
        Button(AppLanguage.text("向右移动")) { adjust(corner,0.02,0) }
        Button(AppLanguage.text("向上移动")) { adjust(corner,0,-0.02) }
        Button(AppLanguage.text("向下移动")) { adjust(corner,0,0.02) }
    }

    private func adjust(_ corner:Int,_ dx:Double,_ dy:Double) {
        piece.bbox = CropBox.move(piece.bbox ?? [],corner:corner,dx:dx,dy:dy)
    }

    func drag(_ corner: Int) -> some Gesture {
        DragGesture(minimumDistance:0,coordinateSpace:.named("cropCanvas"))
            .onChanged { value in
                guard value.translation != .zero else { return }
                if onBodyTap != nil && start == nil && hypot(value.translation.width,value.translation.height) < 4 { return }
                if start == nil { start = CropBox.clamp(piece.bbox ?? []) }
                dragging = true
                piece.bbox = CropBox.move(start!,corner:corner,
                    dx:Double(value.translation.width/max(1,imageRect.width)),
                    dy:Double(value.translation.height/max(1,imageRect.height)))
            }
            .onEnded { value in
                if corner == 4 && start == nil && hypot(value.translation.width,value.translation.height) < 4 {
                    onBodyTap?(value.location)
                }
                dragging = false
                start = nil
            }
    }
}

struct MultiCropEditorView: View {
    @Binding var pieces: [Garment]
    @Binding var dragging: Bool
    let image: UIImage
    let zoom: () -> Void
    @State private var index = 0
    var body: some View {
        VStack {
            Image(uiImage:image).resizable().scaledToFit()
                .frame(maxHeight: 360)
                .overlay {
                    if pieces.indices.contains(index) {
                        GeometryReader { proxy in
                            CropOverlayView(piece: $pieces[index], dragging: $dragging,
                                            imageRect: CropBox.fittedImage(image.size, in: proxy.size))
                        }.coordinateSpace(name:"cropCanvas")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("crop-canvas")
                .padding(22)
            Button(action: zoom) { Text(AppLanguage.text("放大图片")).target() }
            HStack {
                if pieces.indices.contains(index) {
                    Menu {
                        ForEach(pieces.indices,id:\.self) { i in
                            Button { index = i } label: {
                                if pieces[i].title.isEmpty {
                                    Image(systemName:i == index ? "checkmark.square" : "square.dashed")
                                        .accessibilityLabel(AppLanguage.text("空白框 %@", String(i + 1)))
                                } else { Text(pieces[i].displayTitle) }
                            }
                        }
                    } label: {
                        HStack {
                            if pieces[index].title.isEmpty { Image(systemName:"crop") }
                            else { Text(pieces[index].displayTitle) }
                            Image(systemName:"chevron.down")
                        }.target()
                    }.accessibilityIdentifier("crop-picker")
                }
                Spacer()
                Button {
                    var item = Garment.blank
                    item.bbox = [0.1,0.1 + Double(pieces.count)*0.02,0.7,0.6]
                    pieces.append(item)
                    index = pieces.count-1
                } label: { Text(AppLanguage.text("添加框")).target() }.disabled(pieces.count >= 12)
                if pieces.indices.contains(index) {
                    DeleteButton(title:AppLanguage.text("移除框")) {
                        let old = index
                        index = max(0,index-1)
                        pieces.remove(at:old)
                    }.id(index)
                }
            }
            if pieces.indices.contains(index) { Fields(item:$pieces[index]).id(index) }
        }.interactiveDismissDisabled()
    }
}
