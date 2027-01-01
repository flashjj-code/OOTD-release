import XCTest
import Foundation
import UIKit
@testable import OOTD

private actor ReviewFixture: VisionService {
    let garment = RecognizedGarment(styleType: "衬衫", fit: "", colorName: "白色", colorHex: "#ffffff", layers: ["inner"])
    var calls = [Int]()
    var inFlight = Set<Int>()
    var peak = 0
    var refilled = false
    var failOnce = false
    var pause = false
    func configure(fail: Bool, slow: Bool) { failOnce = fail; pause = slow }
    var singleCalls = 0
    var countCalls = 0
    func classify(imageData: Data) async -> ClassifyKind { .unknown }
    func recognizeLook(imageData: Data) async -> RecognizedLook? { nil }
    func testConnection() async -> VisionTestResult { .failed }
    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        singleCalls += 1
        if failOnce { failOnce = false; return nil }
        if pause { try? await Task.sleep(for:.seconds(1)) }
        return garment
    }
    func count(_ result: Int?) -> Int? {
        countCalls += 1
        return result
    }
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        let n = Int(imageData[0])
        let first = !calls.contains(n)
        calls.append(n)
        inFlight.insert(n)
        peak = max(peak, inFlight.count)
        defer { inFlight.remove(n) }
        if n == 1 && pause { try? await Task.sleep(for: .milliseconds(300)) }
        if n >= 3 && inFlight.contains(1) { refilled = true }
        if first && n == 2 { return nil }
        if n == 2 && pause { try? await Task.sleep(for:.milliseconds(120)) }
        return [RecognizedPiece(layers:["outer"], styleType:"大衣", fit:"", colorName:"",
                                colorHex:"", bbox:[], rawColorName:"浅粉色")]
    }
}

private final class TieReplies: URLProtocol {
    nonisolated(unsafe) static var tie = "腰带"
    nonisolated(unsafe) static var calls = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating:0,count:4096)
            while true {
                let n = stream.read(&buffer,maxLength:buffer.count)
                if n <= 0 { break }
                body.append(contentsOf:buffer.prefix(n))
            }
            stream.close()
        }
        let text = String(decoding:body,as:UTF8.self)
        let styles = text.contains("glm-4.1v-thinking-flash") ? [Self.tie] :
            text.contains("只数实际") ? ["牛仔裤","皮鞋"] : ["腰带"]
        Self.calls += 1
        let rows = styles.map { ["style_type":$0,"color_name":"黑色",
                                 "layers":[$0 == "牛仔裤" ? "bottom" : $0 == "皮鞋" ? "shoes" : "accessory"]] as [String:Any] }
        let content = String(decoding:try! JSONSerialization.data(withJSONObject:["pieces":rows]),as:UTF8.self)
        let reply = try! JSONSerialization.data(withJSONObject:["choices":[["message":["content":content]]]])
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!,
                            cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class WardrobeReviewTests: XCTestCase {
    func testThreeWayDisagreementKeepsSingleWithWarning() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TieReplies.self]
        let preset = VisionProviderPreset.zhipu
        let client = CloudVisionClient(config:VisionConfig(enabled:true,provider:preset.id,baseURL:preset.baseURL,
                                                           model:preset.model,apiKey:"test"),
                                       session:URLSession(configuration:configuration))
        // 真实客户端发请求前会解码图片，须用合法 JPEG。
        let image = UIGraphicsImageRenderer(size:CGSize(width:60,height:80)).jpegData(withCompressionQuality:0.8) {
            $0.fill(CGRect(x:0,y:0,width:60,height:80))
        }
        for (tie, warning) in [("腰带",false),("帽子",true),("牛仔裤",true)] {
            TieReplies.tie = tie
            TieReplies.calls = 0
            let review = WardrobeReview(image:image,service:client,
                                        detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] },
                                        delay:.zero,counter:client,recount:nil)
            await review.recognize()
            guard case .single(let item) = review.state else { return XCTFail("\(tie) 未按单件保存") }
            XCTAssertEqual(item.styleType,"腰带")
            XCTAssertEqual(review.checkCount,warning,tie)
            XCTAssertEqual(TieReplies.calls,3)
        }
    }

    func testLocalMultipleBlocksUploadUntilConfirmation() async {
        let service = ReviewFixture()
        let boxes = [CGRect(x:0,y:0,width:0.5,height:1), CGRect(x:0.5,y:0,width:0.5,height:1)]
        let review = WardrobeReview(image: Data([1]), service:service, detect:{ _ in boxes },
                                    recount:{ _ in await service.count(nil) })
        await review.recognize()
        XCTAssertEqual(review.state, .pendingSplit(boxes:boxes, suggestedCount:2))
        let calls = await service.countCalls
        XCTAssertEqual(calls, 0)
        var uploads = 0
        await review.confirmBoxes([]) { _,_ in uploads += 1; return true }
        await review.confirmBoxes([.zero]) { _,_ in uploads += 1; return true }
        XCTAssertEqual(uploads, 0)
        await review.confirmBoxes(boxes) { _,_ in uploads += 1; return true }
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(review.state, .submitted(boxes))
    }

    func testRecountAndExplicitOverride() async {
        let service = ReviewFixture()
        let box = CGRect(x:0,y:0,width:1,height:1)
        let review = WardrobeReview(image:Data([1]),service:service,detect:{ _ in [box] },
                                    recount:{ _ in await service.count(3) })
        await review.recognize()
        XCTAssertEqual(review.state,.pendingSplit(boxes:[box],suggestedCount:3))
        await review.turnOffSplit()
        XCTAssertEqual(review.state,.single(service.garment))
        let count = await service.countCalls
        let single = await service.singleCalls
        XCTAssertEqual(count,1)
        XCTAssertEqual(single,2) // 并行单件结果已作废，主动关闭后再独立识别。
    }

    func testZeroAndDetectionErrorNeverUploadBeforeConsent() async {
        for throwsError in [false, true] {
            let service = ReviewFixture()
            func makeReview() -> WardrobeReview {
                WardrobeReview(image:Data([1]),service:service,detect:{ _ in
                    if throwsError { throw URLError(.cannotDecodeContentData) }
                    return []
                },recount:{ _ in await service.count(1) })
            }
            let photo = makeReview()
            let manual = makeReview()
            var uploads = 0
            await WardrobeReview.start([photo,manual])
            await WardrobeReview.start([photo,manual])
            await photo.recognize()
            XCTAssertEqual(photo.state,.pendingSplit(boxes:[],suggestedCount:0))
            await photo.confirmBoxes([]) { _,_ in uploads += 1; return true }
            let singles = await service.singleCalls
            let counts = await service.countCalls
            XCTAssertEqual(singles,0)
            XCTAssertEqual(counts,0)
            XCTAssertEqual(uploads,0)
            await photo.confirmBoxes([CGRect(x:0,y:0,width:1,height:1)]) { _,_ in uploads += 1; return true }
            XCTAssertEqual(uploads,1)
            await manual.turnOffSplit()
            let finalSingles = await service.singleCalls
            let finalCounts = await service.countCalls
            XCTAssertEqual(finalSingles,1)
            XCTAssertEqual(finalCounts,0)
            XCTAssertEqual(manual.state,.single(service.garment))
        }
    }

    func testCancelledDetectionIsNotFailure() async {
        let service = ReviewFixture()
        let photo = WardrobeReview(image:Data([1]), service:service, detect:{ _ in throw CancellationError() },
                                   recount:{ _ in await service.count(1) })
        await photo.recognize()
        XCTAssertEqual(photo.state,.idle)
        XCTAssertNil(photo.detected)
        let calls = await service.singleCalls
        let requests = await service.countCalls + calls
        XCTAssertEqual(requests,0)
    }

    func testSingleFailureDoesNotRepeatSuccessfulCount() async {
        let service = ReviewFixture()
        await service.configure(fail:true,slow:false)
        let review = WardrobeReview(image:Data([1]),service:service,detect:{ _ in
            [CGRect(x:0,y:0,width:1,height:1)]
        },recount:{ _ in await service.count(1) })
        await review.recognize()
        XCTAssertEqual(review.state,.failed(.unknown))
        await review.recognize()
        XCTAssertEqual(review.state,.single(service.garment))
        let attempts = await service.countCalls
        let single = await service.singleCalls
        XCTAssertEqual(single,2)
        XCTAssertEqual(attempts,1)
    }

    func testFailedCountKeepsSingleWithWarning() async {
        let service = ReviewFixture()
        let review = WardrobeReview(image:Data([1]), service:service, detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] }, delay:.zero,
                                    recount:{ _ in await service.count(nil) })
        await review.recognize()
        XCTAssertEqual(review.state,.single(service.garment))
        XCTAssertTrue(review.checkCount)
        let attempts = await service.countCalls
        XCTAssertEqual(attempts,2)
    }

    func testCountWinsAndLateSingleCannotOverwrite() async {
        let service = ReviewFixture()
        await service.configure(fail:false,slow:true)
        let review = WardrobeReview(image:Data([1]),service:service,detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] },recount:{ _ in 2 })
        await review.recognize()
        await Task.yield()
        XCTAssertEqual(review.state,.pendingSplit(boxes:[CGRect(x:0,y:0,width:1,height:1)],suggestedCount:2))
    }

    func testDisableWhileCountingAndSingleFirst() async {
        let service = ReviewFixture()
        let review = WardrobeReview(image:Data([1]),service:service,detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] },recount:{ _ in
            try? await Task.sleep(for:.seconds(1))
            return 3
        })
        let work = Task { await review.recognize() }
        while await service.singleCalls == 0 { await Task.yield() }
        await review.turnOffSplit()
        await work.value
        XCTAssertEqual(review.state,.single(service.garment))
        let calls = await service.singleCalls
        XCTAssertEqual(calls,1)
        XCTAssertTrue(!review.checkCount)
    }

    func testEnabledButForcedSingleSkipsCount() async {
        XCTAssertTrue(WardrobeReview.recountEnabled)
        let service = ReviewFixture()
        let review = WardrobeReview(image:Data([1]),service:service,detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] },recount:{ _ in await service.count(2) })
        await review.turnOffSplit()
        let attempts = await service.countCalls
        XCTAssertEqual(attempts,0)
        XCTAssertEqual(review.state,.single(service.garment))
    }

    func testSingleFinishesBeforeCount() async {
        let service = ReviewFixture()
        let review = WardrobeReview(image:Data([1]), service:service, detect:{ _ in [CGRect(x:0,y:0,width:1,height:1)] }, recount:{ _ in
            while await service.singleCalls == 0 { await Task.yield() }
            return 3
        })
        await review.recognize()
        XCTAssertEqual(review.state, .pendingSplit(boxes: [CGRect(x:0,y:0,width:1,height:1)], suggestedCount: 3))
    }

    func testConfirmedGroupRetriesOnlyFailuresAndRetainsSlots() async throws {
        let raw = #"{{"pieces":[{"index":1,"style_type":"帆布包","layer":"bag","color_name":"米色"}]}}"#
        XCTAssertNil(CloudVisionClient.parseModelObject(raw,legacy:true))
        let object = try XCTUnwrap(CloudVisionClient.parseModelObject(raw,look:false))
        let bag = try XCTUnwrap(confirmedGarments(object,count:1)[0])
        XCTAssertEqual(bag.styleType,"帆布包")
        XCTAssertNil(CloudVisionClient.parseModelObject("{{bad}}",look:false))
        var calls = [[Int]]()
        let values = await ConfirmedGroups.run(count:9) { range, _ in
            calls.append(Array(range))
            if range.lowerBound == 4 { return nil }
            if range.count == 4 { return [bag,nil,bag,nil] }
            return [bag]
        }
        XCTAssertEqual(calls,[[0,1,2,3],[4,5,6,7],[4,5,6,7],[8],[1],[3]])
        XCTAssertEqual(values.map { $0?.styleType },["帆布包","帆布包","帆布包","帆布包",nil,nil,nil,nil,"帆布包"])
        let expired = await ConfirmedGroups.run(count:1,budget:.zero) { _,_ in XCTFail(); return nil }
        XCTAssertNil(expired[0])
    }

    func testNumberedGroupPreservesHoles() {
        let first: [String:Any] = ["index":1,"style":"毛衣","color":"白色"]
        let fourth: [String:Any] = ["index":"4","style":"西裤","color":"黑色"]
        let invalid: [String:Any] = ["index":true,"style":"衬衫","color":"灰色"]
        let result = confirmedGarments(["pieces":[fourth,first,first,invalid]],count:4)
        XCTAssertEqual(result.map { $0?.styleType }, [nil,nil,nil,"西裤"])
        XCTAssertNil(confirmedGarments(["pieces":[invalid]], count:1)[0])
    }

    func testPairedColorsAcrossPresetEntrances() throws {
        let row:[String:Any] = ["index":1,"style_type":"衬衫","layer":"inner",
            "color_name":["未知","白色","蓝色"],"color_hex":"无、#ffffff、#0000ff"]
        let obj = ["pieces":[row]]
        XCTAssertEqual(sanitizeGarment(obj)?.colorName,"白色")
        XCTAssertEqual(confirmedGarments(obj,count:1)[0]?.colorHex,"#ffffff")
        XCTAssertEqual(sanitizeLook(["slots":[row]])?.slots.first?.colorName,"白色")
        XCTAssertEqual(sanitizePieces(obj)?.first?.colorName,"白色")
        XCTAssertNil(sanitizeGarment(obj,keepPartial:false))
        XCTAssertEqual(sanitizeGarment(["style":"风衣","color":"未知、无","hex":["?","!"]])?.colorName,"")
        XCTAssertEqual(sanitizeGarment(["style":"风衣","color":"白色、黑色","hex":["","#111111"]])?.colorHex,ColorEngine.palette["白色"])
    }

    func testCountPromptExcludesBackgroundAndCountsPairsOnce() {
        for term in ["一双鞋","一双手套","家具","毯子","背景"] {
            XCTAssertTrue(VisionPrompt.count.contains(term))
        }
        XCTAssertFalse(VisionPrompt.single.contains("一双手套"))
        XCTAssertFalse(VisionPrompt.legacyMulti.contains("一双手套"))
    }

    func testGlovePairAndBackgroundOnlyForPhotoList() {
        let left = RecognizedPiece(layers:["accessory"],styleType:"手套",fit:"",colorName:"黑色",
                                   colorHex:"#000000",bbox:[0.1,0.2,0.1,0.25],sourceCount:3)
        var right = left
        right.bbox[0] = 0.21
        var background = left
        background.styleType = "毛毯"
        let pair = PhotoDeleteBatch.photoList([left,background,right]).pieces
        XCTAssertEqual(pair.count,1)
        XCTAssertTrue(abs(pair[0].bbox[2]-0.21) < 0.0001)
        XCTAssertEqual(pair[0].sourceCount,3)
        background.styleType = "披肩"
        XCTAssertEqual(PhotoDeleteBatch.photoList([left,background,right]).pieces.count,2)
        XCTAssertEqual(PhotoDeleteBatch.photoList([left,right,left]).pieces.count,3)
        right.colorName = "白色"
        XCTAssertEqual(PhotoDeleteBatch.photoList([left,right]).pieces.count,2)
        right.colorName = left.colorName
        right.bbox[0] = 0.7
        XCTAssertEqual(PhotoDeleteBatch.photoList([left,right]).pieces.count,2)
    }

    func testPhotoListCountsBothMergedGlovesOnlyForOmissionWarning() {
        var left = RecognizedPiece(layers:["accessory"],styleType:"手套",fit:"",colorName:"黑色",
                                   colorHex:"#000000",bbox:[0.1,0.2,0.1,0.25],sourceCount:2)
        var right = left
        right.bbox[0] = 0.21
        let pair = PhotoDeleteBatch.photoList([left,right])
        XCTAssertFalse(pair.possibleOmissions)
        XCTAssertEqual(pair.pieces.first?.sourceCount,2)
        left.sourceCount = 3
        right.sourceCount = 3
        XCTAssertTrue(PhotoDeleteBatch.photoList([left,right]).possibleOmissions)
        right.bbox[0] = 0.7
        XCTAssertTrue(PhotoDeleteBatch.photoList([left,right]).possibleOmissions)
        left.sourceCount = 2
        right.sourceCount = 2
        XCTAssertFalse(PhotoDeleteBatch.photoList([left,right]).possibleOmissions)
        XCTAssertTrue(PhotoDeleteBatch.photoList([left,left]).possibleOmissions)
    }

    func testLocalLegacyColorAndWrapperContract() {
        for row: [String:Any] in [["style":"衬衫","layer":"inner","color_name":["白色"],"color_hex":["ffffff"]],
                                  ["style":"衬衫","layer":"inner"]] {
            XCTAssertNil(sanitizeGarment(row,keepPartial:false))
            XCTAssertNil(sanitizeLook(["slots":[row]],keepPartial:false))
        }
        let validHex:[String:Any] = ["style":"衬衫","layer":"inner","color_name":["黑色"],"color_hex":"ffffff"]
        XCTAssertEqual(sanitizeGarment(validHex,keepPartial:false)?.colorHex,"#ffffff")
        XCTAssertNil(CloudVisionClient.parseModelObject(#"{{"style":"衬衫","color":"白色","layer":"inner"}}"#,legacy:true))
    }

    func testConfirmedColorCannotEraseKnownStyle() {
        for style in ["风衣",""] {
            let row:[String:Any] = ["index":1,"style":style,"layer":"outer","color":"条纹草编包","hex":"ff0000"]
            let value = confirmedGarments(["pieces":[row]],count:1)[0]
            XCTAssertEqual(value?.styleType,style)
            XCTAssertEqual(value?.colorName,"")
            XCTAssertEqual(value?.colorHex,"")
        }
    }

    func testSinglePromptAndPairCount() {
        XCTAssertFalse(VisionPrompt.single.contains("先观察肩部"))
        XCTAssertFalse(VisionPrompt.legacySingle.contains("袖子"))
        for style in ["休闲鞋","短靴","皮手套","耳环","袜子","耳钉"] {
            let a = ["style":style,"color":"淡紫色","layer":style == "皮手套" ? "accessory":"shoes"]
            let b = a.merging(["color":"白色"]) { _,second in second }
            let two:[String:Any] = ["pieces":[a,a]]
            guard case .single = WardrobeCount.parse(two) else { XCTFail(); return }
            XCTAssertEqual(WardrobeCount.parse(["pieces":[a,b]]),.multiple(2))
            XCTAssertEqual(WardrobeCount.parse(["pieces":[a,a,a]]),.multiple(3))
            XCTAssertEqual(WardrobeCount.parse(["pieces":[a,a,["style":"衬衫","color":"白色"]]]),.multiple(2))
            XCTAssertEqual(WardrobeCount.parse(["pieces":[a,a],visionSourceHint:3]),.multiple(2))
        }
    }

    func testOutfitRequiresUnambiguousJoinAndExplicitYes() throws {
        let raw = #"{"season":"winter","slots":[{"style_type":"背心","layer":"inner","color_name":"黑色","bbox_2d":[200,100,700,480]},{"style_type":"长裤","layer":"bottom","color_name":"黑色","bbox_2d":[210,470,720,940]}]}"#
        let input = try XCTUnwrap(CloudVisionClient.parseModelObject(raw))
        var draft = try XCTUnwrap(OutfitDraft(input))
        let pair = try XCTUnwrap(draft.joinCandidate)
        XCTAssertEqual(draft.look.season,"winter")
        for answer in ["否","不确定","yes","是，也可能不是",#"{"same":true,"same":false}"#] {
            draft.join(pair,answer:answer)
            XCTAssertEqual(draft.look.slots.count,2)
        }
        var wrapped = draft
        wrapped.join(pair,answer:#"<|begin_of_box|>{"same":true}<|end_of_box|>"#)
        XCTAssertEqual(wrapped.look.slots.count,1)
        let meta = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces(#"[{"season":"winter"},{"style":"衬衫","layer":"inner","color":"白色"}]"#))
        XCTAssertEqual(OutfitDraft(meta)?.look.season,"winter")
        XCTAssertEqual(OutfitDraft(meta)?.look.slots.count,1)
        draft.join(pair,answer:#"{"same":true}"#)
        XCTAssertEqual(draft.look.slots.map(\.styleType),["连体裤"])
        XCTAssertFalse(draft.look.possibleOmissions)
        for different in [raw.replacingOccurrences(of:"210,470",with:"210,720"),
                          raw.replacingOccurrences(of:"背心",with:"长袖衬衫"),
                          raw.replacingOccurrences(of:"210,470,720",with:"800,470,960")] {
            let object = try XCTUnwrap(CloudVisionClient.parseModelObject(different))
            XCTAssertNil(OutfitDraft(object)?.joinCandidate)
        }
    }

    func testOutfitOnlyFillsMissingCategoryAtUniqueIndex() throws {
        let raw = #"{"slots":[{"style":"军绿色拼接","color":"军绿色","layer":"outer"},{"style":"短靴","layer":"shoes","color":"黑色"}]}"#
        let object = try XCTUnwrap(CloudVisionClient.parseModelObject(raw))
        var draft = try XCTUnwrap(OutfitDraft(object))
        XCTAssertEqual(draft.look.slots.map(\.styleType),["","短靴"])
        draft.fill(["pieces":[["index":1,"style":"拼接"],["index":2,"style":"裤子"]]])
        XCTAssertEqual(draft.look.slots.map(\.styleType),["","短靴"])
        draft.fill(["pieces":[["index":1,"style":"夹克"],["index":2,"style":"裤子"]]])
        XCTAssertEqual(draft.look.slots.map(\.styleType),["夹克","短靴"])
    }

    func testCoordinateScaleUsesWholeResponse() throws {
        let raw = #"[{"style":"夹克","bbox_2d":[0.03,0.152,0.413,0.716]},{"style":"长裤","bbox_2d":[[0.3,0.5,0.7,0.92]]}]"#
        let object = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces(raw))
        let items = try XCTUnwrap(sanitizePieces(object))
        XCTAssertEqual(items[0].bbox.first,0.03)
        XCTAssertEqual(items[1].bbox.first,0.3)
        XCTAssertEqual(OutfitDraft(object)?.boxes.first,items[0].bbox)
        let mixed = #"[{"style":"帽子","bbox_2d":[0,0,1,1]},{"style":"长裤","bbox_2d":[20,50,750,990]}]"#
        let other = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces(mixed))
        XCTAssertEqual(sanitizePieces(other)?.first?.bbox,[0,0,0.001,0.001])
        XCTAssertNil(sanitizePieces(object,keepPartial:false))
    }

    func testLocalizedRepeatWithMetadataAndDistinctTwins() throws {
        let a = #"{"style_type":"衬衫","color_name":"白色","layer":"inner","bbox_2d":[10,10,400,950]}"#
        let b = #"{"style_type":"西裤","color_name":"黑色","layer":"bottom","bbox_2d":[500,10,900,950]}"#
        let part = #"[{"season":"winter"},\#(a),\#(b)]"#
        let outfit = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces(part+" 检查后 "+part))
        XCTAssertEqual(OutfitDraft(outfit)?.look.slots.count,2)
        XCTAssertEqual(sanitizePieces(outfit)?.first?.sourceCount,2)
        XCTAssertEqual(OutfitDraft(outfit)?.look.sourceCount,2)
        XCTAssertEqual(OutfitDraft(outfit)?.look.season,"winter")
        let near = a.replacingOccurrences(of:"400",with:"398")
        let far = a.replacingOccurrences(of:"10,10,400",with:"600,10,990")
        let raw = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces("[\(a),\(b),\(near),\(far)]"))
        XCTAssertEqual(sanitizePieces(raw)?.map(\.sourceCount),[3,3,3])
        let different = near.replacingOccurrences(of:"白色",with:"蓝色")
        let colors = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces("[\(a),\(different)]"))
        XCTAssertEqual(sanitizePieces(colors)?.count,2)
    }

    func testOnlyWholeUnlocatedSequenceCollapses() throws {
        let a = #"{"style":"衬衫","color":"白色","layer":"inner"}"#
        let b = #"{"style":"半裙","color":"黑色","layer":"bottom"}"#
        for (list,n) in [([a,b,a,b],2),([a,a],2),([a,b,a],3)] {
            let root = try XCTUnwrap(CloudVisionClient.parseLocalizedPieces("["+list.joined(separator:",")+"]"))
            XCTAssertEqual(sanitizePieces(root)?.count,n)
            XCTAssertEqual(OutfitDraft(root)?.look.sourceCount,n)
        }
    }

    func testCoverallsAreNamedButDescriptionsAreNot() {
        for name in ["连体工作服","连体工装服","连身防护服","军绿色拼接","整套"] {
            let draft = OutfitDraft(["slots":[["style":name,"layer":"bottom","color":"黑色"]]])
            XCTAssertEqual(draft?.look.slots.first?.styleType, name.hasSuffix("服") ? name : "")
        }
    }

    func testVisionCustomColorsCanBeSaved() throws {
        for name in ["黄色","浅绿色","淡紫色","Light-Purple","DARK green","未知、黄色","蓝白格纹","maroon"] {
            let g = try XCTUnwrap(sanitizeGarment(["style":"衬衫","color":name,"layer":"inner"]))
            XCTAssertFalse(g.colorName.isEmpty)
            XCTAssertFalse(g.colorName.first?.isASCII == true)
            _ = try ColorEngine.color(name:g.colorName,hex:g.colorHex)
        }
        XCTAssertEqual(sanitizeGarment(["style":"衬衫","layer":"inner"])?.colorName,"")
    }

    func testOuterwearRanksAfterExactAndBeforeHoodies() {
        func item(_ style:String) -> WardrobeItem {
            WardrobeItem(id:style,styleType:style,colorName:style == "连帽外套" ? "白色":"黑色",
                colorHex:style == "连帽外套" ? "#ffffff":"#000000",mappedPresetColor:nil,fit:"",layers:["outer"],
                originalImagePath:"",previewImagePath:"",thumbImagePath:"",cutoutStatus:"",
                createdAt:.distantPast,updatedAt:.distantPast)
        }
        let piece = RecognizedPiece(layers:["outer"],styleType:"连帽外套",fit:"",colorName:"黑色",colorHex:"#000000",bbox:[])
        let order = PhotoCandidateRanking.rank(piece,items:["连帽卫衣","雨衣","连帽外套"].map(item))
        XCTAssertEqual(order.map { $0.item.id },["连帽外套","雨衣","连帽卫衣"])
    }

    private func rankedNames(_ style:String,_ color:String = "黑色",_ hex:String = "#26262a",layers:[String] = ["outer"],
                             closet:[(style:String,color:String,hex:String,layer:String)]) -> [String] {
        let items = closet.enumerated().map { i, x in
            WardrobeItem(id:"\(i)",styleType:x.style,colorName:x.color,colorHex:x.hex,mappedPresetColor:nil,fit:"",
                layers:[x.layer],originalImagePath:"",previewImagePath:"",thumbImagePath:"",cutoutStatus:"",
                createdAt:.distantPast,updatedAt:.distantPast)
        }
        let piece = RecognizedPiece(layers:layers,styleType:style,fit:"",colorName:color,colorHex:hex,bbox:[],rawColorName:color)
        return PhotoCandidateRanking.rank(piece,items:items,rawColor:color).prefix(15).map { $0.item.styleType }
    }

    func testLeatherJacketNamesShareOneKind() {
        for (query,target) in [("皮衣","皮夹克"),("皮衣","机车夹克"),("机车皮衣","皮夹克"),("机车皮衣","机车夹克"),("牛仔夹克","牛仔外套")] {
            let others = (0..<18).map { (style:["风衣","雨衣","西装外套"][$0 % 3],color:"黑色",hex:"#26262a",layer:"outer") }
            let order = rankedNames(query,closet:others + [(target,"深棕色","#5c4031","outer")])
            XCTAssertEqual(order.first,target,query)
        }
    }

    func testNearbyNamesAndColorsReachFirstFifteen() {
        func many(_ names:[String],_ layer:String) -> [(style:String,color:String,hex:String,layer:String)] {
            (0..<24).map { (names[$0 % names.count],"黑色","#26262a",layer) }
        }
        let black = ("黑色","#26262a")
        for (query,target,layer,others) in [("连帽外套","雨衣","outer",many(["连帽卫衣","开衫","毛衣"],"mid")),
                                           ("无袖开衫","马甲","mid",many(["开衫","针织开衫","毛衣"],"mid")),
                                           ("马球衫","POLO衫","inner",many(["T恤","衬衫","打底衫"],"inner")),
                                           ("马球衫","Polo衫","inner",many(["T恤","衬衫","针织衫"],"inner"))] {
            XCTAssertTrue(rankedNames(query,black.0,black.1,layers:[layer],closet:others + [(target,black.0,black.1,layer)]).contains(target),query)
        }
        for (color,hex,other,otherHex) in [("浅蓝色","#b4cbe2","青色","#00bcbc"),("青色","#00bcbc","浅蓝色","#b4cbe2")] {
            let closet = (0..<20).map { _ in (style:"长袖衬衫",color:"酒红色",hex:"#762f39",layer:"inner") }
            XCTAssertEqual(rankedNames("衬衫",color,hex,layers:["inner"],closet:closet + [("格纹衬衫",other,otherHex,"inner")]).first,"格纹衬衫")
        }
    }

    func testSameKindPrecedesOthersAndExactNameStaysFirst() {
        let wrongColor = (0..<10).map { _ in (style:"长款大衣",color:"白色",hex:"#fbfaf7",layer:"outer") }
        let hoodies = (0..<10).map { _ in (style:"连帽卫衣",color:"黑色",hex:"#26262a",layer:"mid") }
        let order = rankedNames("大衣",closet:hoodies + wrongColor + [("大衣","白色","#fbfaf7","outer")])
        XCTAssertEqual(order.first,"大衣")
        XCTAssertEqual(Array(order[1...10]),Array(repeating:"长款大衣",count:10))
    }

    func testBodysuitWithoutLayerStillHasCandidates() {
        let closet = [(style:"连体裤",color:"黑色",hex:"#26262a",layer:"bottom"),("长裤","黑色","#26262a","bottom")]
        XCTAssertEqual(rankedNames("连体衣",layers:[],closet:closet).first,"连体裤")
        XCTAssertEqual(sanitizeGarment(["style":"马球衫","color":"白色"])?.layers,["inner"])
    }

    func testWorkwearJumpsuitsRankAsJumpsuits() {
        for name in ["连体工装","连身工装","背带工装"] {
            let trousers = (0..<18).map { _ in (style:"工装裤",color:"黑色",hex:"#26262a",layer:"bottom") }
            let order = rankedNames("连体裤",layers:["bottom"],closet:trousers + [(name,"藏青色","#2a3854","bottom")])
            XCTAssertEqual(order.first,name)
            XCTAssertEqual(rankedNames(name,layers:[],closet:[("连体裤","黑色","#26262a","bottom")]),["连体裤"])
        }
    }

    func testSecondAnswerIsUsedWhenOneBoxIsMissing() throws {
        func row(_ style:String,_ layer:String,_ color:String,_ box:[Int]?) -> [String:Any] {
            var value:[String:Any] = ["style":style,"layer":layer,"color":color]
            if let box { value["bbox_2d"] = box }
            return value
        }
        let skirt = row("牛仔裙","bottom","藏青色",[300,470,690,700])
        let shoes = row("运动鞋","shoes","白色",[400,850,600,950])
        let shirt = row("衬衫","inner","白色",[250,120,710,460])
        for bad in [nil,[900,100,200,50]] as [[Int]?] {
            var draft = try XCTUnwrap(OutfitDraft(["slots":[row("衬衫","inner","白色",bad),skirt]]))
            draft.appendMissing(try XCTUnwrap(OutfitDraft(["slots":[shirt,skirt,shoes]])))
            XCTAssertEqual(draft.look.slots.map(\.styleType),["衬衫","牛仔裙","运动鞋"])
            XCTAssertEqual(draft.boxes.count,3)
            XCTAssertEqual(draft.look.sourceCount,3)
        }
        // 第二答中有两件同款时，只认领一件，另一件照常补上。
        var twins = try XCTUnwrap(OutfitDraft(["slots":[row("衬衫","inner","白色",nil),skirt]]))
        twins.appendMissing(try XCTUnwrap(OutfitDraft(["slots":[shirt,row("衬衫","inner","白色",[720,120,990,460]),skirt]])))
        XCTAssertEqual(twins.look.slots.filter { $0.styleType == "衬衫" }.count,2)
        // 同为配饰、只有颜色相同，不能当成同一件。
        var hat = try XCTUnwrap(OutfitDraft(["slots":[row("帽子","accessory","黑色",nil),skirt]]))
        hat.appendMissing(try XCTUnwrap(OutfitDraft(["slots":[row("腰带","accessory","黑色",[300,450,690,480])]])))
        XCTAssertEqual(hat.look.slots.last?.styleType,"腰带")
    }

    func testOutfitSummaryRowsAreDropped() throws {
        let shirt = ["style":"衬衫","layer":"inner","color":"白色"]
        for name in ["套装","整套搭配","整套","全身穿搭"] {
            let raw:[String:Any] = ["slots":[["style":name,"color":"组合"],shirt]]
            let draft = try XCTUnwrap(OutfitDraft(raw))
            XCTAssertEqual(draft.look.slots.map(\.styleType),["衬衫"],name)
            XCTAssertTrue(draft.missing.isEmpty)
            XCTAssertEqual(draft.boxes.count,1)
            XCTAssertEqual(draft.colors,["白色"])
            XCTAssertEqual(draft.look.sourceCount,1)
            XCTAssertNil(OutfitDraft(["slots":[["style":name,"color":"组合"]]]))
        }
        // 有分层或带具体修饰词的可能是实物，仍然保留。
        XCTAssertEqual(sanitizeLook(["slots":[["style":"套装","layer":"outer","color":"黑色"],shirt]])?.slots.count,2)
        XCTAssertEqual(sanitizeLook(["slots":[["style":"西装套装","color":"黑色"],shirt]])?.slots.count,2)
    }

    func testUncertainCountRowsAreIgnored() throws {
        let shirt:[String:Any] = ["style":"衬衫","layer":"inner","color":"白色"]
        let unsure:[String:Any] = ["style":"无法确定","layer":"accessory","color":"黑色"]
        for rows in [[shirt,unsure],[unsure,shirt]] {
            guard case .single(let item) = WardrobeCount.parse(["pieces":rows,visionSourceHint:2]) else { XCTFail(); return }
            XCTAssertEqual(item.styleType,"衬衫")
        }
        XCTAssertEqual(WardrobeCount.parse(["pieces":[shirt,unsure,["style":"长裤","layer":"bottom","color":"黑色"]]]),.multiple(2))
        XCTAssertNil(WardrobeCount.parse(["pieces":[unsure]]))
    }

    func testNewColorNamesHaveMatchingValues() throws {
        for (name,near) in [("薄荷绿","#98d8b8"),("玫瑰金","#b76e79"),("橘色","#ff8c1a"),("玫红色","#d81b60"),("棕白条纹","#5c4031"),("棕白相间","#5c4031")] {
            let item = try XCTUnwrap(sanitizeGarment(["style":"衬衫","layer":"inner","color":name]))
            XCTAssertFalse(item.colorName.isEmpty,name)
            XCTAssertTrue(ColorEngine.rgb(item.colorHex) != nil && ColorEngine.ciede2000(item.colorHex,near) < 12,name)
        }
        // 色值与名称里的每种颜色都不沾边时，以先出现的颜色为准。
        let odd = try XCTUnwrap(sanitizeGarment(["style":"衬衫","layer":"inner","color":"棕白条纹","hex":"#0000ff"]))
        XCTAssertTrue(ColorEngine.ciede2000(odd.colorHex,"#5c4031") < 12)
    }

    func testColorNamesKeepOnlyOneColor() throws {
        for (name,color) in [
            ("黑白","黑色"),("红黑白三色","酒红色"),("白底蓝花","白色"),("黑色/白色/灰色","黑色"),("蓝白条纹","牛仔蓝"),
            ("黑底白点","黑色"),("驼黑拼色","驼色"),("红+蓝","酒红色"),("主体黑色，白色鞋底","黑色"),("粉白","粉色"),
            ("深灰色条纹","深灰色"),("灰白","浅灰色"),("蓝黑","藏青色"),("white and black","白色")
        ] {
            let value = ColorEngine.single(name:name,hex:"#5c4031")
            XCTAssertEqual(value.name,color,name)
            XCTAssertEqual(ColorEngine.single(name:value.name,hex:value.hex).name,color,name)
        }
        for name in ["灰蓝","灰蓝色","红棕色","玫瑰粉","雾霾蓝","奶油白","米灰","黄绿","玫瑰金","藏青色","香芋紫","粉红","light blue","#ff0000","未知"] {
            XCTAssertEqual(ColorEngine.single(name:name,hex:"#5c4031").name,name)
        }
        // 紧挨着的颜色最多两种合成一种，第三种起只取第一种；带图案时两种也只取第一种。
        for (name,color) in [
            ("黑灰红","黑色"),("黑灰蓝","黑色"),("黑棕黄","黑色"),("黄棕蓝橙","黄色"),("黑棕红三色","黑色"),
            ("蓝灰绿","牛仔蓝"),("黑金红","黑色"),("黑灰格子","黑色"),("黑金条纹","黑色"),("白金拼色","白色")
        ] {
            for keep in [false,true] {
                XCTAssertEqual(ColorEngine.single(name:name,hex:"#5c4031",keepUnsure:keep).name,color,name)
            }
        }
        // 本身是一种颜色：名称和色值都不动。
        for (name,hex) in [
            ("青花蓝","#2a4b8d"),("青花蓝色","#2a4b8d"),("蓝白色","#eef4fb"),("黑咖啡色","#3b2a20"),("黑巧克力色","#3a2620"),
            ("白金色","#e5dcc5"),("白咖啡色","#c9b298"),("黑金","#2b2620"),("白银色","#d5d8dc"),("玫瑰白金","#e6d2c8"),
            ("金盏花黄","#f2a900"),("黑加仑紫","#4b2a4f"),("灰绿色","#8a9a86")
        ] {
            for keep in [false,true] {
                let value = ColorEngine.single(name:name,hex:hex,keepUnsure:keep)
                XCTAssertEqual(value.name,name)
                XCTAssertEqual(value.hex,hex,name)
            }
        }
        // 近乎纯白的「蓝白」分不清是浅蓝还是两种颜色：新识别取一种，已存的保持原样。
        XCTAssertEqual(ColorEngine.single(name:"蓝白",hex:"#fbfaf7").name,"牛仔蓝")
        XCTAssertEqual(ColorEngine.single(name:"蓝白",hex:"#fbfaf7",keepUnsure:true).name,"蓝白")
        XCTAssertEqual(ColorEngine.single(name:"蓝白条纹",hex:"#fbfaf7",keepUnsure:true).name,"牛仔蓝")
        // 只说「彩色」时按色值取最近的预设色。
        XCTAssertEqual(ColorEngine.single(name:"彩色",hex:"#2a3854").name,"藏青色")
        // 色值属于另一种颜色时换成该色参考值。
        XCTAssertEqual(ColorEngine.single(name:"黑白",hex:"#fbfaf7").hex,"#26262a")

        let item = try XCTUnwrap(sanitizeGarment(["style":"衬衫","layer":"inner","color":"黑白条纹","hex":"#fbfaf7"]))
        XCTAssertEqual(item.colorName,"黑色")
        XCTAssertEqual(item.colorHex,"#26262a")
    }

    func testOnlyAdjacentMatchingPairsMerge() {
        for name in ["耳环","短袜","运动鞋","短靴","手套"] {
            let a = RecognizedPiece(layers:["accessory"],styleType:name,fit:"",colorName:"黑色",
                                    colorHex:"#000000",bbox:[0.1,0.2,0.1,0.25],sourceCount:2)
            var b = a
            b.bbox[0] = 0.21
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b]).pieces.count,1)
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b],organize:false).pieces.count,2)
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b,b]).pieces.count,3)
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b,a,b]).pieces.count,4)
            b.layers = ["bag"]
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b]).pieces.count,2)
            b.layers = a.layers
            b.colorName = "白色"
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b]).pieces.count,2)
            b.colorName = a.colorName
            b.bbox[0] = 0.7
            XCTAssertEqual(PhotoDeleteBatch.photoList([a,b]).pieces.count,2)
        }
    }

    func testCountCategoriesIgnoreColorAndCompareAccessoryKinds() throws {
        func category(_ name:String) throws -> String? {
            WardrobeCount.category(try XCTUnwrap(sanitizeGarment(["style":name,"color":"白色"])))
        }
        XCTAssertEqual(try category("皮带"),try category("腰带"))
        XCTAssertNotEqual(try category("皮带"),try category("耳环"))
        XCTAssertEqual(try category("衬衫"),try category("夹克"))
        XCTAssertEqual(try category("长裤"),try category("短裙"))
        XCTAssertNotEqual(try category("连体工作服"),try category("长裤"))
    }

    func testCountValidation() {
        let valid = ["style":"衬衫","layer":"inner","color":"白色"]
        XCTAssertNil(WardrobeCount.parse([:]))
        XCTAssertNil(WardrobeCount.parse(["pieces":[]]))
        XCTAssertNil(WardrobeCount.parse(["pieces":[valid,[:]]]))
        XCTAssertNil(WardrobeCount.parse(["pieces":[valid],visionSourceHint:2]))
        XCTAssertEqual(WardrobeCount.parse(["pieces":[valid,valid]]), .multiple(2))
        XCTAssertEqual(WardrobeCount.parse(["pieces":[valid]]),sanitizeGarment(valid).map(WardrobeCount.single))
    }

    func testBatchRefillsBeforeSlowPhotoAndNeverSelectsAutomatically() async throws {
        let fixture = ReviewFixture()
        await fixture.configure(fail: false, slow: true)
        let batch = try XCTUnwrap(PhotoDeleteBatch(images: (1...5).map { Data([UInt8($0)]) }, items: [], service: fixture))
        await batch.run()
        let peak = await fixture.peak, refilled = await fixture.refilled
        XCTAssertEqual(peak, 2)
        XCTAssertTrue(refilled)
        XCTAssertEqual(batch.completed, 5)
        XCTAssertEqual(batch.states[1], .failed(.unknown))
        batch.select(photo: 0, row: 0, itemID: "outside")
        batch.chooseFromCloset(photo: 1, row: nil, itemID: "outside")
        XCTAssertTrue(batch.selectedIDs.isEmpty)
    }

    func testManualBatchRetriesAndSelection() async throws {
        let service = ReviewFixture()
        let images = (1...5).map { Data([UInt8($0)]) }
        var items = [WardrobeItem]()
        for i in 0..<20 {
            items.append(WardrobeItem(id:"i\(i)",styleType:"大衣",colorName:i==19 ? "粉色":"黑色",
                colorHex:i==19 ? "#ffb6c1":"#26262a",mappedPresetColor:nil,fit:"",layers:["outer"],
                originalImagePath:"",previewImagePath:"",thumbImagePath:"",cutoutStatus:"",
                createdAt:.distantPast,updatedAt:.distantPast))
        }
        XCTAssertNil(PhotoDeleteBatch(images:[],items:items,service:service))
        XCTAssertNil(PhotoDeleteBatch(images:images+images,items:items,service:service))
        let batch = try XCTUnwrap(PhotoDeleteBatch(images:images,items:items,service:service))
        await batch.run()
        XCTAssertTrue(batch.selectedIDs.isEmpty)
        XCTAssertEqual(batch.states[1],.failed(.unknown))
        guard case .ready(let rows) = batch.states[0] else { XCTFail(); return }
        XCTAssertEqual(rows.first?.candidates.count,15)
        XCTAssertEqual(rows.first?.candidates.first,"i19")
        batch.select(photo:0,row:0,itemID:"i0")
        batch.select(photo:0,row:0,itemID:"i19")
        batch.select(photo:0,row:0,itemID:"outside")
        await batch.retry(0)
        await batch.retry(1)
        let calls = await service.calls
        XCTAssertEqual(calls.dropLast().sorted(),[1,2,3,4,5])
        XCTAssertEqual(calls.last, 2)
        XCTAssertEqual(batch.selectedIDs,["i19"])
        batch.select(photo:1,row:0,itemID:"i19")
        XCTAssertEqual(batch.selectedIDs,["i19"])
        batch.select(photo:0,row:0,itemID:nil)
        XCTAssertEqual(batch.selectedIDs,["i19"])
        batch.select(photo:1,row:0,itemID:nil)
        XCTAssertTrue(batch.selectedIDs.isEmpty)
        batch.chooseFromCloset(photo:0,row:0,itemID:"i18")
        batch.chooseFromCloset(photo:1,row:nil,itemID:"i18")
        XCTAssertEqual(batch.selectedIDs,["i18"])
        guard case .ready(let changed) = batch.states[0] else { XCTFail(); return }
        XCTAssertEqual(changed[0].candidates.count,15)
        XCTAssertEqual(changed[0].candidates.first,"i18")
        batch.toggleExtra(photo:1,itemID:"i18")
        batch.select(photo:0,row:0,itemID:nil)
        XCTAssertTrue(batch.selectedIDs.isEmpty)
    }

    func testRetryProgressBelongsOnlyToRetriedPhoto() async throws {
        let service = ReviewFixture()
        let item = WardrobeItem(id:"manual",styleType:"大衣",colorName:"黑色",colorHex:"#26262a",
            mappedPresetColor:nil,fit:"",layers:["outer"],originalImagePath:"",previewImagePath:"",
            thumbImagePath:"",cutoutStatus:"",createdAt:.distantPast,updatedAt:.distantPast)
        let batch = try XCTUnwrap(PhotoDeleteBatch(images:[Data([1]),Data([2])],items:[item],service:service))
        await batch.run()
        batch.chooseFromCloset(photo:1,row:nil,itemID:item.id)
        await service.configure(fail:false,slow:true)
        let task = Task { await batch.retry(1) }
        for _ in 0..<100 {
            if batch.states[1] == .recognizing { break }
            await Task.yield()
        }
        XCTAssertEqual(batch.states[1],.recognizing)
        XCTAssertTrue(batch.showsManual(1))
        XCTAssertEqual(batch.selectedIDs,[item.id])
        XCTAssertEqual(batch.total,1)
        await task.value
        XCTAssertEqual(batch.total,1)
        XCTAssertEqual(batch.completed,1)
        XCTAssertEqual(batch.selectedIDs,[item.id])
    }

    func testRawColorSurvivesCleaning() throws {
        let rows = try XCTUnwrap(sanitizePieces(["pieces":[["note":"忽略"],["style":"衬衫","layer":"inner","color":"浅粉色条纹"]]]))
        XCTAssertEqual(rows.count,1)
        XCTAssertEqual(rows[0].rawColorName,"浅粉色条纹")
    }
}
