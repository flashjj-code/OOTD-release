import XCTest
import Foundation
@testable import OOTD

private actor ReviewFixture: VisionService {
    let garment = RecognizedGarment(styleType: "衬衫", fit: "", colorName: "白色", colorHex: "#ffffff", layers: ["inner"])
    var calls = [Int]()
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
        if first && n == 2 { return nil }
        if n == 2 && pause { try? await Task.sleep(for:.milliseconds(120)) }
        return [RecognizedPiece(layers:["outer"], styleType:"大衣", fit:"", colorName:"",
                                colorHex:"", bbox:[], rawColorName:"浅粉色")]
    }
}

@MainActor
final class WardrobeReviewTests: XCTestCase {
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

    func testNumberedGroupPreservesHoles() {
        let first: [String:Any] = ["index":1,"style":"毛衣","color":"白色"]
        let fourth: [String:Any] = ["index":"4","style":"西裤","color":"黑色"]
        let invalid: [String:Any] = ["index":true,"style":"衬衫","color":"灰色"]
        let result = confirmedGarments(["pieces":[fourth,first,first,invalid]],count:4)
        XCTAssertEqual(result.map { $0?.styleType }, [nil,nil,nil,"西裤"])
        XCTAssertNil(confirmedGarments(["pieces":[invalid]], count:1)[0])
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
        XCTAssertEqual(calls,[1,2,3,4,5,2])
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
