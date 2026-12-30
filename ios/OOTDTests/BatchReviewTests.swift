import XCTest
@testable import OOTD

final class BatchReviewTests: XCTestCase {
    func testAnchorUsesFirstSurvivingRowAndKeepsExactOffset() {
        let old = ["hero": CGRect(x:0,y:-105,width:300,height:144),
                   "gone": CGRect(x:0,y:40,width:300,height:70),
                   "row": CGRect(x:0,y:110,width:300,height:120),
                   "footer": CGRect(x:0,y:230,width:300,height:44)]
        var current = old.mapValues { $0.offsetBy(dx:0,dy:311) }
        current["gone"] = nil
        let result = BatchAnchor.restore(old:old, new:current, pinned:48, height:640)
        XCTAssertEqual(result?.id, "row")
        XCTAssertEqual(result?.delta, 311)
        XCTAssertNil(BatchAnchor.restore(old:old, new:old, pinned:48, height:640))
        XCTAssertNil(BatchAnchor.restore(old:old, new:[:], pinned:48, height:640))
    }

    func testUnpinnedLargeTypeKeepsPartiallyVisibleFirstRow() {
        var position = BatchPosition()
        let frames = ["stack":CGRect(x:0,y:-300,width:320,height:900),
                      "row":CGRect(x:0,y:-100,width:320,height:132),
                      "next":CGRect(x:0,y:32,width:320,height:160)]
        var updated = frames
        updated["row"] = frames["row"]?.offsetBy(dx:0,dy:88)
        updated["next"] = frames["next"]?.offsetBy(dx:0,dy:160)
        position.update(frames, sections:[BatchSection(rows:1,manual:true,extras:[])])
        position.update(updated, sections:[BatchSection(rows:2,manual:true,extras:[])])
        XCTAssertEqual(position.consume(height:500,offsetY:300,adjustedTop:0,pinned:0),88)
        XCTAssertFalse(position.pending)
    }

    func testMissingScrollShowsResultsAfterShortWait() {
        var wait = BatchWait()
        let start = ContinuousClock.now
        XCTAssertFalse(wait.expired(missing:true,at:start))
        XCTAssertFalse(wait.expired(missing:true,at:start + .milliseconds(400)))
        XCTAssertFalse(wait.expired(missing:false,at:start + .milliseconds(450)))
        XCTAssertFalse(wait.expired(missing:true,at:start + .milliseconds(600)))
        XCTAssertTrue(wait.expired(missing:true,at:start + .milliseconds(1100)))
    }

    func testStackOrderAndTapCycle() {
        let boxes = [CGRect(x:20,y:20,width:40,height:40), CGRect(x:0,y:0,width:100,height:100),
                     CGRect(x:10,y:10,width:70,height:70)]
        XCTAssertEqual(SplitLayout.order(boxes, selected:1), [2,0,1])
        XCTAssertEqual(SplitLayout.order(boxes, selected:0), [1,2,0])
        let point = CGPoint(x:35,y:35)
        XCTAssertEqual(SplitLayout.next(boxes, selected:0, point:point, moved:false),1)
        XCTAssertEqual(SplitLayout.next(boxes, selected:1, point:point, moved:false),2)
        XCTAssertEqual(SplitLayout.next(boxes, selected:2, point:point, moved:false),0)
        XCTAssertEqual(SplitLayout.next(boxes, selected:0, point:point, moved:true),0)
        XCTAssertEqual(SplitLayout.next(boxes, selected:0, point:.zero, moved:false),0)
    }

    func testCountIsNotNumberOfDraftBoxes() {
        XCTAssertEqual(SplitLayout.title(expected:3, boxes:1), "识别出 3 件")
        XCTAssertEqual(SplitLayout.title(expected:3, boxes:4), "识别出 4 件")
        XCTAssertEqual(SplitLayout.title(expected:0, boxes:0), "识别失败")
        XCTAssertEqual(SplitLayout.hint(expected:3, boxes:1), "还差 2 件没框")
        XCTAssertEqual(SplitLayout.hint(expected:3, boxes:2), "还差 1 件没框")
        XCTAssertNil(SplitLayout.hint(expected:3, boxes:3))
        XCTAssertTrue(SplitLayout.canConfirm(1))
        XCTAssertFalse(SplitLayout.canConfirm(0))
        XCTAssertFalse(SplitLayout.canConfirm(13))
        XCTAssertEqual(SplitLayout.hint(expected:13, boxes:13), "最多 12 件")
        XCTAssertTrue(SplitLayout.canConfirm(12))
    }

    func testOnlyContentChangesRestoreLastVisibleFrame() {
        var position = BatchPosition()
        func frame(_ y:CGFloat, _ total:CGFloat) -> [String:CGRect] {
            ["stack":CGRect(x:0,y:-500,width:300,height:total),
             "row":CGRect(x:0,y:y,width:300,height:100)]
        }
        let failed = BatchSection(rows:0, manual:true, extras:[])
        let ready = BatchSection(rows:3, manual:true, extras:[])
        let extra = BatchSection(rows:3, manual:true, extras:["jacket"])
        position.update(frame(200,1200), sections:[failed,failed])
        position.update(frame(120,1350), sections:[failed,failed])
        XCTAssertNil(position.consume(height:600,offsetY:500,adjustedTop:0)) // 滚动时懒加载重新估高
        position.update(frame(150,1380), sections:[ready,failed])
        position.update(frame(320,1550), sections:[ready,failed])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),200)
        XCTAssertNil(position.consume(height:600,offsetY:500,adjustedTop:0))
        position.update(frame(120,1550), sections:[ready,failed])
        position.update(frame(220,1650), sections:[ready,extra])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),100)
        position.update(frame(120,1650), sections:[ready,extra])
        position.update(frame(80,1610), sections:[ready,extra])
        XCTAssertNil(position.consume(height:600,offsetY:500,adjustedTop:0))
        position.update(frame(180,1710), sections:[extra,extra])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),100)
        position.update(frame(240,1770), sections:[ready,ready])
        XCTAssertTrue(position.pending)
        position.cancel()
        XCTAssertNil(position.consume(height:600,offsetY:500,adjustedTop:0))
    }

    func testBackToBackCompletionsAndManualInsert() {
        var position = BatchPosition()
        func update(_ y:Int, _ rows:[Int], extra:[String] = []) {
            position.update(["stack":CGRect(x:0,y:-500,width:300,height:1000+y),
                             "row":CGRect(x:0,y:y,width:300,height:100)],
                sections:rows.map { BatchSection(rows:$0, manual:true, extras:extra) })
        }
        update(70,[0,0])
        update(170,[1,0])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),100)
        update(70,[1,0])
        update(210,[1,2])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),140)
        update(70,[1,2])
        update(160,[1,2],extra:["coat"])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),90)
        update(70,[1,2],extra:["coat"])
        update(120,[2,2],extra:["coat"])
        update(200,[2,3],extra:["coat"])
        XCTAssertEqual(position.consume(height:600,offsetY:500,adjustedTop:0),130)
    }

    func testInertiaAndHeldTouchOnlyDeferContentShift() {
        let waiting = BatchSection(rows:0,manual:true,extras:[])
        let ready = BatchSection(rows:6,manual:true,extras:[])
        func frame(_ scroll:Int, _ growth:Int) -> [String:CGRect] {
            ["stack":CGRect(x:0,y:-100-scroll,width:300,height:2200+growth),
             "row":CGRect(x:0,y:120-scroll+growth,width:300,height:100)]
        }
        for growth in [0,900] {
            var position = BatchPosition()
            let finished = growth == 0 ? [waiting,ready] : [ready,waiting]
            position.update(frame(0,0),sections:[waiting,waiting])
            position.update(frame(0,growth),sections:finished)
            XCTAssertNil(position.consume(height:600,offsetY:100,adjustedTop:0, interacting:true))
            XCTAssertTrue(position.pending)
            position.update(frame(603,growth),sections:finished)
            XCTAssertNil(position.consume(height:600,offsetY:100,adjustedTop:0, interacting:true))
            XCTAssertEqual(position.consume(height:600,offsetY:703,adjustedTop:0) ?? 0,CGFloat(growth))
            XCTAssertNil(position.consume(height:600,offsetY:100,adjustedTop:0))
        }
        var position = BatchPosition()
        position.update(frame(0,0),sections:[waiting,waiting])
        position.update(frame(0,350),sections:[ready,waiting])
        XCTAssertNil(position.consume(height:600,offsetY:100,adjustedTop:0,interacting:true))
        position.update(frame(0,920),sections:[ready,ready])
        XCTAssertNil(position.consume(height:600,offsetY:100,adjustedTop:0,interacting:true))
        XCTAssertEqual(position.consume(height:600,offsetY:100,adjustedTop:0),920)
        XCTAssertNil(position.consume(height:600,offsetY:100,adjustedTop:0))
    }

    func testInertiaReachesAnotherSectionBeforeNextCompletion() {
        let a = BatchSection(rows:0,manual:true,extras:[])
        let b = BatchSection(rows:3,manual:true,extras:[])
        func frames(_ scroll:Int, _ first:Int, _ second:Int) -> [String:CGRect] {
            ["stack":CGRect(x:0,y:-100-scroll,width:300,height:2200+first+second),
             "one":CGRect(x:0,y:120-scroll+first,width:300,height:100),
             "two":CGRect(x:0,y:723-scroll+first+second,width:300,height:100)]
        }
        var p = BatchPosition()
        p.update(frames(0,0,0),sections:[a,a])
        p.update(frames(0,100,0),sections:[b,a])
        p.update(frames(603,100,0),sections:[b,a])
        p.update(frames(603,100,300),sections:[b,b])
        XCTAssertEqual(p.consume(height:600,offsetY:703,adjustedTop:0),400)
        XCTAssertNil(p.consume(height:600,offsetY:100,adjustedTop:0))
    }

    func testCoverPreservesCorrectionUntilReturnAndConsumesOnlyOnce() {
        let waiting = BatchSection(rows:0,manual:true,extras:[])
        let ready = BatchSection(rows:6,manual:true,extras:[])
        func frames(_ growth:Int) -> [String:CGRect] {
            ["stack":CGRect(x:0,y:-400,width:300,height:1600+growth),
             "row-1-1":CGRect(x:0,y:80+growth,width:300,height:130)]
        }
        for finishesWhileAway in [false,true] {
            var p = BatchPosition()
            p.update(frames(0),sections:[waiting,ready])
            if finishesWhileAway { p.setVisible(false) }
            p.update(frames(900),sections:[ready,ready])
            if !finishesWhileAway { p.setVisible(false) }
            XCTAssertNil(p.consume(height:600,offsetY:400,adjustedTop:0))
            XCTAssertTrue(p.pending)
            // 「更多」置顶新候选，纵向行标识不变。
            p.update(frames(900),sections:[ready,ready])
            p.setVisible(true)
            XCTAssertEqual(p.consume(height:600,offsetY:400,adjustedTop:0),900)
            XCTAssertNil(p.consume(height:600,offsetY:400,adjustedTop:0))
        }
    }

    func testStoppingAtAdjustedTopDiscardsOnlyPendingCompensation() {
        let waiting = BatchSection(rows:0,manual:true,extras:[])
        let ready = BatchSection(rows:3,manual:true,extras:[])
        func frames(_ scroll:CGFloat, _ growth:CGFloat) -> [String:CGRect] {
            ["stack":CGRect(x:0,y:-scroll,width:300,height:2000+growth),
             "row":CGRect(x:0,y:420-scroll+growth,width:300,height:100)]
        }
        for distance: CGFloat in [0,0.5,1] {
            var position = BatchPosition()
            position.update(frames(300,0),sections:[waiting,waiting])
            position.update(frames(300,300),sections:[ready,waiting])
            position.update(frames(-12,300),sections:[ready,waiting])
            XCTAssertNil(position.consume(height:600,offsetY:-56,adjustedTop:44,interacting:true))
            XCTAssertTrue(position.pending)
            XCTAssertNil(position.consume(height:600,offsetY:-56,adjustedTop:44))
            XCTAssertTrue(position.pending)
            position.update(frames(distance,300),sections:[ready,waiting])
            let correction = position.consume(height:600,offsetY:distance-44,adjustedTop:44)
            if distance <= 0.5 { XCTAssertNil(correction) }
            else { XCTAssertEqual(correction,300) }
            XCTAssertFalse(position.pending)
            position.update(frames(600,300),sections:[ready,waiting])
            XCTAssertNil(position.consume(height:600,offsetY:556,adjustedTop:44))
            position.update(frames(600,380),sections:[ready,ready])
            XCTAssertEqual(position.consume(height:600,offsetY:556,adjustedTop:44),80)
        }
    }

    func testTopDiscardsBothAboveAndBelowCompletions() {
        let a = BatchSection(rows:0,manual:true,extras:[])
        let b = BatchSection(rows:2,manual:true,extras:[])
        var p = BatchPosition()
        func frame(_ scroll:Int,_ total:Int,_ above:Int) -> [String:CGRect] {
            ["stack":CGRect(x:0,y:-scroll,width:300,height:total),
             "row":CGRect(x:0,y:420-scroll+above,width:300,height:100)]
        }
        p.update(frame(300,1000,0),sections:[a,a])
        p.update(frame(300,1300,300),sections:[b,a])
        p.update(frame(300,1500,300),sections:[b,b])
        p.update(frame(0,1500,300),sections:[b,b])
        XCTAssertNil(p.consume(height:600,offsetY:0,adjustedTop:0))
        XCTAssertFalse(p.pending)
        XCTAssertNil(p.consume(height:600,offsetY:100,adjustedTop:0))
    }

    func testRemovedDraftsDoNotCountAsMissing() {
        for initial in [13,4] {
            let count = SplitLayout.remaining(expected:initial, initial:initial, boxes:initial-1, saved:0)
            XCTAssertEqual(SplitLayout.title(expected:count,boxes:initial-1),"识别出 \(initial-1) 件")
            XCTAssertNil(SplitLayout.hint(expected:count,boxes:initial-1))
            XCTAssertTrue(SplitLayout.canConfirm(initial-1))
        }
        for (initial,expected,boxes,saved,remaining) in [(1,3,1,0,3),(1,2,1,0,2),(3,3,3,0,3),
                                                         (2,3,2,1,2),(4,4,4,0,4),(1,1,0,2,0)] {
            XCTAssertEqual(SplitLayout.remaining(expected:expected,initial:initial,boxes:boxes,saved:saved),remaining)
        }
        let restored = SplitLayout.remaining(expected:3,initial:1,boxes:1,saved:0)
        XCTAssertEqual(SplitLayout.hint(expected:restored,boxes:1),"还差 2 件没框")
    }

    func testRandomEditOrderMatchesIndependentOriginalAndAddedLedger() {
        var seed: UInt64 = 314159
        func random(_ n:Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % n
        }
        var seen = [String:String]()
        for _ in 0..<100 {
            var active = [true,true,true]
            var removedOriginal = 0, saved = 0, savedAdded = 0
            for _ in 0..<50 {
                let op = random(3)
                if op == 0 || active.isEmpty { active.append(false) }
                else {
                    let original = active.remove(at:random(active.count))
                    if op == 1 { if original { removedOriginal += 1 } }
                    else { saved += 1; if !original { savedAdded += 1 } }
                }
                let added = active.filter { !$0 }.count + savedAdded
                let expected = max(0,5 - max(0,removedOriginal - added) - saved)
                let n = SplitLayout.remaining(expected:5,initial:3,boxes:active.count,saved:saved)
                XCTAssertEqual(n,expected)
                let key = "\(active.count)/\(saved)"
                let value = "\(n) " + (SplitLayout.hint(expected:n,boxes:active.count) ?? "")
                if let previous = seen[key] { XCTAssertEqual(previous,value) }
                seen[key] = value
            }
        }
    }
}
