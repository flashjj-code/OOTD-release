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
        XCTAssertEqual(result?.alignment, 110.0 / 520)
        XCTAssertNil(BatchAnchor.restore(old:old, new:old, pinned:48, height:640))
        XCTAssertNil(BatchAnchor.restore(old:old, new:[:], pinned:48, height:640))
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
        XCTAssertEqual(SplitLayout.title(expected:3, boxes:4), "识别出 3 件")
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
        XCTAssertNil(position.consume(height:600)) // 滚动时懒加载重新估高
        position.update(frame(150,1380), sections:[ready,failed])
        position.update(frame(320,1550), sections:[ready,failed])
        XCTAssertEqual(position.consume(height:600)?.alignment,120.0/500)
        XCTAssertNil(position.consume(height:600))
        position.update(frame(120,1550), sections:[ready,failed])
        position.update(frame(220,1650), sections:[ready,extra])
        XCTAssertEqual(position.consume(height:600)?.alignment,120.0/500)
        position.update(frame(120,1650), sections:[ready,extra])
        position.update(frame(80,1610), sections:[ready,extra])
        XCTAssertNil(position.consume(height:600))
        position.update(frame(180,1710), sections:[extra,extra])
        XCTAssertEqual(position.consume(height:600)?.alignment,80.0/500)
        position.update(frame(240,1770), sections:[ready,ready])
        XCTAssertTrue(position.pending)
        position.cancel()
        XCTAssertNil(position.consume(height:600))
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
        XCTAssertEqual(position.consume(height:600)?.alignment,70.0/500)
        update(70,[1,0])
        update(210,[1,2])
        XCTAssertEqual(position.consume(height:600)?.alignment,70.0/500)
        update(70,[1,2])
        update(160,[1,2],extra:["coat"])
        XCTAssertEqual(position.consume(height:600)?.alignment,70.0/500)
        update(70,[1,2],extra:["coat"])
        update(120,[2,2],extra:["coat"])
        update(200,[2,3],extra:["coat"])
        XCTAssertEqual(position.consume(height:600)?.alignment,70.0/500)
    }

    func testRemovedDraftsDoNotCountAsMissing() {
        for initial in [13,4] {
            let count = SplitLayout.remaining(expected:initial, removed:1)
            XCTAssertEqual(SplitLayout.title(expected:count,boxes:initial-1),"识别出 \(initial-1) 件")
            XCTAssertNil(SplitLayout.hint(expected:count,boxes:initial-1))
            XCTAssertTrue(SplitLayout.canConfirm(initial-1))
        }
        let total = SplitLayout.remaining(expected:3,removed:0)
        XCTAssertEqual(SplitLayout.hint(expected:total,boxes:1),"还差 2 件没框")
        XCTAssertEqual(SplitLayout.hint(expected:total,boxes:2),"还差 1 件没框")
        XCTAssertEqual(SplitLayout.hint(expected:SplitLayout.remaining(expected:3,removed:1),boxes:1),"还差 1 件没框")
        var removed = 1
        XCTAssertEqual(SplitLayout.remaining(expected:4,removed:removed),3)
        removed -= 1
        let restored = SplitLayout.remaining(expected:4,removed:removed)
        XCTAssertEqual(SplitLayout.title(expected:restored,boxes:4),"识别出 4 件")
        XCTAssertNil(SplitLayout.hint(expected:restored,boxes:4))
        XCTAssertEqual(SplitLayout.remaining(expected:1,removed:2),0)
    }
}
