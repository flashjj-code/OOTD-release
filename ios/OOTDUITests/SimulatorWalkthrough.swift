import XCTest
import UIKit

@MainActor
final class SimulatorWalkthrough: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var width: CGFloat = 0
    private var seen = Set<String>()
    private var large = false
    private var start = Date()

    private func log(_ message: String) {
        print("WALK|\(Int(width))|\(String(format: "%.2f", Date().timeIntervalSince(start)))|\(message)")
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func label(_ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", value)).firstMatch
    }

    private func contains(_ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
    }

    private func button(_ name: String) -> XCUIElement {
        let exact = app.buttons.matching(identifier: name).firstMatch
        return exact.exists ? exact : app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

              private func wait(_ element: XCUIElement, seconds: TimeInterval = 8) -> Bool {
                  element.waitForExistence(timeout: seconds)
              }

              private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
                  let deadline = Date().addingTimeInterval(seconds)
                  repeat {
                      if condition() { return true }
                      RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                  } while Date() < deadline
                  return condition()
              }

    @discardableResult
    private func tap(_ element: XCUIElement, _ action: String, seconds: TimeInterval = 8) -> Bool {
        guard wait(element, seconds: seconds), element.isHittable, element.isEnabled else {
            log("action|\(action)|unavailable")
            return false
        }
        log("action|\(action)|tap|\(element.frame)")
        element.tap()
        return true
    }

    private func openMenu(_ id: String) {
        let target = item(id)
        let frame = target.frame
        let window = app.windows.firstMatch
        let bounds = window.frame
        if target.exists, !frame.isEmpty, bounds.width > 0, bounds.height > 0, bounds.contains(frame) {
            window.coordinate(withNormalizedOffset: .init(dx: (frame.midX - bounds.minX) / bounds.width,
                                                          dy: (frame.midY - bounds.minY) / bounds.height)).tap()
            log("action|\(id)|tap-coordinate|\(frame)")
        } else { tap(target, id) }
    }

    private func gray(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8]? {
        var data = [UInt8](repeating:0, count:width*height)
        let ok = data.withUnsafeMutableBytes { ptr -> Bool in
            guard let context = CGContext(data:ptr.baseAddress,width:width,height:height,bitsPerComponent:8,
                bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        return ok ? data : nil
    }

    /// 小图在大图里最像的位置，score 是归一化相关系数。
    private func bestMatch(_ reference: [UInt8], _ tw: Int, _ th: Int,
                           in screen: [UInt8], _ w: Int, _ h: Int) -> (score: Double, x: Int, y: Int) {
        var best = (score: -1.0, x: 0, y: 0)
        guard tw <= w, th <= h else { return best }
        for dy in 0...(h-th) {
            for dx in 0...(w-tw) {
                var n=0.0, a=0.0, b=0.0, aa=0.0, bb=0.0, ab=0.0
                for yy in stride(from:0,to:th,by:3) {
                    for xx in stride(from:0,to:tw,by:3) {
                        let x=Double(reference[yy*tw+xx]), y=Double(screen[(yy+dy)*w+xx+dx])
                        n += 1; a += x; b += y; aa += x*x; bb += y*y; ab += x*y
                    }
                }
                let denominator = sqrt(max(0,(aa-a*a/n)*(bb-b*b/n)))
                if denominator > 0, (ab-a*b/n)/denominator > best.score { best = ((ab-a*b/n)/denominator, dx, dy) }
            }
        }
        return best
    }

              // The reference is the known public fixture; no screen is accepted merely for waiting.
              private func previewCorrelation(_ target: XCUIElement) -> Double? {
                  guard target.exists else { return nil }
                  let frame = target.frame
                  let window = app.windows.firstMatch.frame
                  guard frame.width > 1, frame.height > 1, window.contains(frame), target.isHittable else { return nil }
                  let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                      .appendingPathComponent("Fixtures/item_01.jpg").path
        guard let expected = UIImage(contentsOfFile:path)?.cgImage,
              let actual = target.screenshot().image.cgImage else { return nil }
        let w = actual.width, h = actual.height
        guard w > 8, h > 8 else { return nil }
        let scale = min(Double(w)/Double(expected.width), Double(h)/Double(expected.height))
        let tw = Int((Double(expected.width)*scale).rounded()), th = Int((Double(expected.height)*scale).rounded())
        guard tw > 8, th > 8, tw <= w, th <= h else { return nil }
        guard let reference = gray(expected,tw,th), let screen = gray(actual,w,h) else { return nil }
        // Cropping/letterboxing may shift the fitted image within the button.
        let best = bestMatch(reference,tw,th,in:screen,w,h).score
        return best >= -0.5 ? best : nil
    }

              private func recordLoadedCountingPreview() {
                  let preview = item("import-photo-0")
                  let deadline = Date().addingTimeInterval(12)
                  var matched = false
                  repeat {
                      if contains("正在数件数").exists, let score = previewCorrelation(preview) {
                          log("interaction|a04-preview|score=\(score)|frame=\(preview.frame)")
                          if score >= 0.90 { matched = true; break }
                      }
                      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                  } while Date() < deadline
                  XCTAssertTrue(matched, "a04: 12秒内未同时观察到数件数和与已知素材匹配的缩略图")
                  record("a04", "数件数中且缩略图与素材匹配", matched)
              }

    /// `verified` 传已经核对过内容的那一张，保证存下的就是核对的。
    private func record(_ id: String, _ detail: String, _ present: Bool, verified: XCUIScreenshot? = nil) {
        guard present else { log("uncovered|\(id)|\(detail)"); return }
        let key = large ? "large-" + id : id
        guard seen.insert(key).inserted else { return }
        let shot = verified ?? XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "walk-\(key)"
        attachment.lifetime = .keepAlways
        add(attachment)
        log("capture|\(key)|\(detail)")
    }

    private func launch(_ scenario: String, largeText: Bool = false) {
        if app.state != .notRunning { app.terminate() }
        seen = []
        start = Date()
        large = largeText
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fixtures = source.appendingPathComponent("Fixtures").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtures), "Public synthetic fixtures unavailable")
        app.launchArguments = ["--ootd-ui-acceptance", scenario, "-AppleLanguages", "(zh-Hans)",
                               "-UIPreferredContentSizeCategoryName",
                               largeText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launchEnvironment["OOTD_ACCEPTANCE_FIXTURES"] = fixtures
        app.launchEnvironment["OOTD_WALKTHROUGH"] = "1"
        app.launch()

        let frame = app.windows.firstMatch.frame
        width = frame.width
        log("device|\(scenario)|window=\(frame)|large=\(largeText)")
        XCTAssertTrue(width == 375 || width == 390, "Actual logical width \(width)")
        tap(button("衣橱"), "wardrobe")
    }

    private func mixed() -> Bool {
        openMenu("add-photos-menu")
        return tap(button("测试图片 2"), "choose two simulated photos")
    }

    private func batchEntry() -> Bool {
        openMenu("closet-more-menu")
        let entry = app.menuItems.matching(NSPredicate(format: "label BEGINSWITH %@", "拍照批量删除")).firstMatch
        if entry.exists { return tap(entry, "batch-delete menu") }
        return tap(button("拍照批量删除"), "batch-delete menu")
    }

    private func scroll(_ direction: String, from: CGVector, to: CGVector) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: from)
        start.press(forDuration: 0.15, thenDragTo: window.coordinate(withNormalizedOffset: to))
        log("action|\(direction)|drag|\(from)|\(to)")
    }

    private func crop(_ id: String, _ offset: CGVector) {
        let target = item(id)
        guard wait(target, seconds: 2), target.isHittable else { log("action|drag \(id)|unavailable"); return }
        let before = target.frame
        let start = target.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(offset))
        log("action|drag \(id)|before=\(before)|after=\(target.frame)")
    }

              func testImportStates() {
                  app.launchEnvironment["OOTD_WALK_COUNT_DELAY"] = "1"
                  defer { app.launchEnvironment.removeValue(forKey: "OOTD_WALK_COUNT_DELAY") }
                  launch("batch-upload")
                  record("a01", "衣橱入口", item("add-photos-menu").exists)
                  openMenu("add-photos-menu")
                  record("a02-source", "应用来源菜单，系统照片选择器另测", button("测试图片 2").exists)
                  guard tap(button("测试图片 2"), "pick two fixture images") else { return }
                  recordLoadedCountingPreview()
                  record("a05", "单件识别中", wait(contains("识别中"), seconds: 20))
                  let warning = item("import-count-warning-1")
                  let warned = wait(warning, seconds: 25)
                  if warned {
                      log("interaction|count-warning|label=\(warning.label)|frame=\(warning.frame)")
                  }
                  XCTAssertEqual(warning.label, "可能有漏件，可手动拆分")
                  let pendingSplit = item("import-split-0")
                  let singleSplit = item("import-split-1")
                  log("interaction|split-buttons|pending0=\(pendingSplit.exists ? pendingSplit.label : "<missing>")|single1=\(singleSplit.exists ? singleSplit.label : "<missing>")")
                  XCTAssertEqual(pendingSplit.label, "手动拆分")
                  XCTAssertEqual(singleSplit.label, "手动拆分")
                  record("a11", "单件漏件提醒", warned)
                  let save = item("ingest-save")
                  guard tap(save, "show pending save reminder") else { return }
                  record("a13", "部分保存提示", wait(button("先存其余")))
                  guard tap(button("去拆分"), "open crop editor") else { return }
                  let confirm = item("import-confirm-boxes")
                  record("a12-zero", "零框，确认禁用", wait(confirm) && !confirm.isEnabled)
                  guard tap(button("添加框"), "add crop") else { return }
                  record("a07", "拆分框及编辑控件", item("crop-center").exists)
                  crop("crop-corner-0", .init(dx: 20, dy: 30))
                  crop("crop-corner-1", .init(dx: -14, dy: 24))
                  crop("crop-corner-2", .init(dx: 23, dy: -18))
                  crop("crop-corner-3", .init(dx: -18, dy: -20))
                  crop("crop-center", .init(dx: 13, dy: 14))
                  record("a07-after-drag", "四角及整框拖动之后", item("crop-center").exists)
                  if tap(button("移除框"), "remove crop") { log("action|zero after remove|confirm_enabled=\(confirm.isEnabled)") }
                  guard tap(button("添加框"), "add crop again"), tap(button("添加框"), "add second crop") else { return }
                  log("action|two boxes|confirm=\(confirm.label)")
                  guard tap(confirm, "confirm crop") else { return }
                  record("a08", "多件识别中", wait(contains("识别中"), seconds: 4))
                  let retry = item("import-retry-0")
                  let failed = wait(retry, seconds: 20)
                  if failed {
                      log("interaction|split-failed|retry=\(retry.label)|split0=\(item("import-split-0").label)|selfFill=\(button("自己填").exists)")
                  }
                  XCTAssertTrue(failed, "确认拆分后应进入可重新识别状态")
                  XCTAssertEqual(retry.label, "重新识别")
                  XCTAssertEqual(item("import-split-0").label, "手动拆分")
                  XCTAssertFalse(button("自己填").exists)
                  record("a12", "确认拆分后的识别失败", failed)
                  guard tap(retry, "retry split") else { return }
                  let ready = app.buttons.matching(NSPredicate(format: "label == %@", "放进衣橱 3 件")).firstMatch
                  let readyShown = wait(ready, seconds: 25)
                  let splitReady = item("import-split-0")
                  if readyShown {
                      log("interaction|split-ready|split0=\(splitReady.label)|twoPieces=\(label("已拆成 2 件").exists)|save=\(ready.label)")
                  }
                  XCTAssertTrue(readyShown, "拆分识别完应可保存 3 件")
                  XCTAssertEqual(splitReady.label, "重新拆分")
                  XCTAssertTrue(label("已拆成 2 件").exists)
                  record("a09", "拆分识别完，3 件可保存", readyShown)
                  guard tap(ready, "save three"), wait(item("add-photos-menu"), seconds: 15) else { return }
                  _ = waitUntil(10) { !self.item("ingest-save").exists }
                  runLoop(0.5)
                  record("a15", "保存后返回衣橱", !item("ingest-save").exists)
              }

    func testImportExitAndAlbum() {
        launch("batch-upload")
        // a02/a03 are captured only by testNativePhotoPickerEvidence.
        guard mixed(), wait(item("import-count-warning-1"), seconds: 25) else {
            XCTFail("a14: 超时未进入可关闭的真实草稿")
            return
        }
        guard tap(item("ingest-close"), "request discard") else { return }
        record("a14", "放弃未保存内容确认", wait(button("放弃")))
        if tap(button("取消"), "retain draft") { log("action|retained draft|save_exists=\(item("ingest-save").exists)") }
        if tap(item("ingest-close"), "close again") { tap(button("放弃"), "discard draft") }
    }

    func testDeleteStates() {
        launch("batch-delete")
        guard batchEntry() else { return }
        record("b01", "批删入口", wait(button("测试图片 2")))
        if tap(button("从相册选"), "open batch deletion photo picker", seconds: 3) {
            let cancel = button("取消")
            let systemCancel = springboard.buttons["取消"]
            if wait(cancel, seconds: 3) || wait(systemCancel, seconds: 3) {
                inspectAlbumLimit(5, state: "b02")
                if !tap(cancel, "cancel batch picker", seconds: 1) {
                    tap(systemCancel, "cancel system batch picker", seconds: 1)
                }
            }
        }
        if tap(button("拍照"), "check Simulator camera gate", seconds: 2) {
            let message = label("此设备没有可用的相机")
            record("b03-camera-limit", "模拟器相机入口的能力提示", wait(message, seconds: 4))
        }
        guard tap(button("测试图片 2"), "pick two simulated deletion photos") else { return }
        record("b04", "批删识别中", wait(contains("识别中"), seconds: 4))
        let retry = item("batch-retry-0")
        record("b07", "首图失败，待重试", wait(retry))
        let second = contains("照片 2 / 2")
        let before = second.frame
        guard tap(retry, "retry first photo") else { return }
        let a = item("batch-0-0-seed_black_coat_a")
        guard wait(a, seconds: 15) else { return }
        log("interaction|retry-layout|second_before=\(before)|second_after=\(second.frame)|first_candidate=\(a.frame)")
        let submit = item("batch-submit")
        record("b05", "候选默认未勾选", a.value as? String == "未勾选" && !submit.isEnabled)
        let more = item("batch-more-0-0")
        scroll("horizontal candidate scroll", from: .init(dx:0.83,dy:0.51), to: .init(dx:0.43,dy:0.51))
        let moreReady = more.exists && more.isHittable
        if moreReady {
            let window = app.windows.firstMatch.frame
            log("interaction|candidate-edge|more=\(more.frame)|window=\(window)|rightMarginPt=\(window.maxX - more.frame.maxX)")
        }
        record("b05-more", "候选横滑到更多", moreReady)
        if tap(more, "open more", seconds: 2) {
            record("b10-more", "更多进入分类衣橱", wait(label("衣橱已有"), seconds: 4) && button("返回").exists)
            tap(button("返回"), "return from more", seconds: 4)
            scroll("reverse candidate scroll", from: .init(dx:0.43,dy:0.51), to: .init(dx:0.83,dy:0.51))
        }
        guard tap(a, "select first candidate", seconds: 3) else { return }
        scroll("vertical batch scroll", from: .init(dx:0.48,dy:0.73), to: .init(dx:0.48,dy:0.29))
                  let firstHeader = contains("照片 1 / 2")
                  log("interaction|sticky-headers|first=\(firstHeader.frame)|second=\(second.frame)")
                  record("b15-two", "两张照片滚动后的序号位置", firstHeader.exists || second.exists)
                  record("b16-separator", "照片间分隔色块与吸顶标题", second.exists)
                  let manual = item("batch-manual-1")
        if !manual.isHittable { app.swipeUp() }
        if tap(manual, "manual pick for second photo", seconds: 3) {
            record("b10", "衣橱已有手动挑选", wait(item("batch-found-seed_black_coat_a")))
            if tap(item("batch-found-seed_black_coat_a"), "select same ID on second photo") {
                let list = item("batch-list")
                let first = item("batch-0-0-seed_black_coat_a")
                let secondCopy = item("batch-1--1-seed_black_coat_a")
                let returned = list.waitForExistence(timeout: 8) && !button("返回").exists
                XCTAssertTrue(returned, "b06: 选择器未返回批删页")
                let identitiesMatch = first.exists && secondCopy.exists &&
                    first.value as? String == "已勾选" && secondCopy.value as? String == "已勾选" &&
                    submit.label == "移出 1 件"
                XCTAssertTrue(identitiesMatch, "b06: 两张照片未同时选中同一件")
                if identitiesMatch {
                    record("b06-second", "照片2同件已勾选", list.frame.intersects(secondCopy.frame))
                    moveList(list, upwards: false)
                    record("b06-first", "照片1同件已勾选", list.frame.intersects(first.frame))
                    let bothVisible = list.frame.contains(first.frame) && list.frame.contains(secondCopy.frame)
                    record("b06", "同一衣物在两张照片均勾选且唯一计数", bothVisible)
                }
            }
        }
        if tap(button("关闭"), "request exit with selection", seconds: 2) {
            record("b12", "退出批量删除确认", wait(button("退出"), seconds: 4))
            tap(button("取消"), "retain deletion selection", seconds: 3)
        }
        guard tap(submit, "request final confirmation") else { return }
        let confirm = app.sheets.firstMatch.buttons["移出 1 件"]
        record("b11", "移出单件最终确认", wait(confirm, seconds: 5))
        let toast = contains("已移出衣橱")
        if tap(confirm, "commit removal") {
            record("b13", "已移出结果提示", wait(toast, seconds: 4))
            openMenu("closet-more-menu")
            let menu = app.menuItems.matching(NSPredicate(format: "label BEGINSWITH %@", "最近删除")).firstMatch
            let opened = menu.exists ? tap(menu, "open trash") : tap(button("最近删除"), "open trash")
            if opened {
                let restore = item("trash-restore-seed_black_coat_a")
                record("b14", "最近删除出现被移出单品", wait(restore))
                if tap(restore, "restore removed item") {
                    if button("找回").exists { tap(button("找回"), "confirm restore", seconds: 3) }
                    log("interaction|restore|old_restore_absent=\(!restore.exists)")
                    record("b14-after-restore", "找回后原行消失", !restore.exists)
                }
            }
        }
    }

    func testLargeText() {
        launch("batch-upload", largeText: true)
        if mixed() {
            let warning = item("import-count-warning-1")
            if wait(warning) {
                log("interaction|large-type|warning=\(warning.frame)|save=\(item("ingest-save").frame)")
                record("a11", "大字体漏件提示和保存按钮", warning.exists)
            }
        }
        launch("batch-delete", largeText: true)
        if batchEntry() {
            record("b01", "大字体批删入口", wait(button("测试图片 2")))
            if tap(button("测试图片 2"), "large text batch selection"), wait(item("batch-retry-0")) {
                log("interaction|large-type|retry=\(item("batch-retry-0").frame)|submit=\(item("batch-submit").frame)")
                record("b07", "大字体失败及重试控件", item("batch-retry-0").exists)
            }
        }
    }

    private func moveList(_ list: XCUIElement, upwards: Bool) {
        let from = list.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: upwards ? 0.84 : 0.22))
        let to = list.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: upwards ? 0.22 : 0.84))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.25)
    }

    func testRetryAnchorEvidence() {
        launch("batch-anchor")
        guard batchEntry(), tap(button("测试图片 2"), "retry fixture") else { return }
        let retry = item("batch-retry-0")
        guard wait(retry) else { return }
        record("b07-anchor-failed", "照片1失败", retry.exists)
        guard tap(item("batch-manual-0"), "choose before retry"),
              tap(item("batch-found-seed_wine_top"), "manual wine top"),
              tap(retry, "retry photo one") else { return }
        let working = label("识别中 1/1")
        guard wait(working, seconds: 2) else { return }
        let row = item("batch-1-1-seed_wine_top")
        let list = item("batch-list")
        guard wait(list) else { return }
        moveList(list, upwards: true)
        guard row.isHittable, working.exists else {
            log("uncovered|b07-anchor|照片2同一候选未在成功前可见")
            return
        }
        let before = row.frame.minY
        log("interaction|retry-anchor-before|epoch=\(Date().timeIntervalSince1970)|id=batch-1-1-seed_wine_top|windowY=\(before)")
        record("b07-anchor-before", "照片2可见，重试仍在进行", row.isHittable)
        guard wait(label("点选要移出衣橱的"), seconds: 12) else { return }
        let deadline = Date().addingTimeInterval(0.5)
        var settled = false
        repeat {
            let frame = row.frame
            let delta = abs(frame.minY - before)
            let visible = list.frame.intersects(frame) && row.isHittable
            log("interaction|retry-anchor-sample|epoch=\(Date().timeIntervalSince1970)|windowY=\(frame.minY)|deltaPt=\(delta)|visible=\(visible)")
            if visible && delta <= 2 { settled = true; break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < deadline
        XCTAssertTrue(settled, "照片2候选行未在0.5秒内回到2点以内且可见")
        record("b07-anchor-after", "照片1重试完成后仍停在照片2", settled)
        log("uncovered|retry-frame-analysis|需对完整录像逐帧测量，不能仅由采样坐标认定无跳动")
    }

    func testFivePhotoEvidence() {
        launch("batch-scroll")
        guard batchEntry(), tap(button("测试图片 5"), "five fixture photos") else { return }
        let ready = label("点选要移出衣橱的")
        record("b04-five", "批删五图识别中", contains("识别中").exists)
        guard wait(ready, seconds: 60) else {
            XCTFail("b15: 五张照片未在限时内完成识别")
            return
        }
        let list = item("batch-list")
        guard wait(list) else { return }
        let first = button("放大照片 1")
        let last = item("batch-manual-4")
        record("b15", "五图清单第一张，保留连续录屏", first.isHittable && contains("照片 1 / 5").exists)
        for upwards in [true, false] {
            let end = upwards ? last : first
            for step in 1...20 {
                if end.isHittable { break }
                let visible = (0..<5).filter { item("batch-manual-\($0)").isHittable }
                let positions = visible.map { item("batch-manual-\($0)").frame.minY }
                moveList(list, upwards: upwards)
                let movements = visible.enumerated().compactMap { offset, index -> String? in
                    let marker = item("batch-manual-\(index)")
                    guard marker.isHittable else { return nil }
                    return "\(index):\(positions[offset])->\(marker.frame.minY)"
                }
                let headers = (1...5).compactMap { index -> String? in
                    let header = label("照片 \(index) / 5")
                    guard header.exists else { return nil }
                    return "\(index):\(header.frame.minY)"
                }
                log("interaction|five-scroll|epoch=\(Date().timeIntervalSince1970)|up=\(upwards)|step=\(step)|rows=\(movements)|headerY=\(headers)")
                if headers.count >= 2 { record("b15-crossing", "滚动中相邻照片序号交界", true) }
                let missing = label("可能有漏件")
                let noCandidates = label("衣橱里没找到这件")
                record("b08", "批量删除漏件提示", missing.exists && missing.isHittable)
                record("b09-scroll", "五图滚动中无候选的附加观察", noCandidates.exists && noCandidates.isHittable)
            }
            log("interaction|five-scroll-end|up=\(upwards)|end=\(end.isHittable)")
            record(upwards ? "b15-bottom" : "b15-return", upwards ? "滚到第五张底部" : "从第五张回到第一张", end.isHittable)
        }
    }

    func testNoCandidatesEvidence() {
        app.launchEnvironment["OOTD_WALK_NO_CANDIDATES"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "OOTD_WALK_NO_CANDIDATES") }
        launch("batch-delete")
        guard batchEntry(), tap(button("测试图片 2"), "choose no-candidate photos") else { return }
        let retry = item("batch-retry-0")
        guard wait(retry, seconds: 30), tap(retry, "retry with empty wardrobe") else { return }
        let empty = label("衣橱里没找到这件")
        record("b09", "空衣橱识别结果无候选", wait(empty, seconds: 20) && empty.isHittable)
    }

    func testSingleFailureEvidence() {
        app.launchEnvironment["OOTD_WALK_SINGLE_FAILURE"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "OOTD_WALK_SINGLE_FAILURE") }
        launch("batch-upload")
        guard mixed() else { return }
        let retry = item("import-retry-1")
        record("a10", "单件识别失败且可手动填写", wait(retry, seconds: 30) && button("自己填").exists)
    }

    func testSplitBoundsEvidence() {
        launch("batch-bounds")
        guard mixed() else { return }
        let split = item("import-split-0")
        record("a06", "已有框，等待用户拆分", wait(split) && label("识别出 3 件").exists)
        guard tap(split, "open shortage") else { return }
        record("a07-shortage", "少两件待框", label("还差 2 件没框").exists)
        guard tap(button("返回"), "return to choose second"), tap(item("import-split-1"), "open thirteen boxes") else { return }
        let confirm = item("import-confirm-boxes")
        guard wait(label("最多 12 件")) else { return }
        record("a07-over-limit", "最多12件，13框禁用确认", !confirm.isEnabled)
        let center = item("crop-center")
        let old = center.value as? String ?? "missing"
        guard tap(center, "select next overlapping box") else { return }
        let selected = center.value as? String ?? "missing"
        log("interaction|split-cycle|before=\(old)|after=\(selected)")
        record("a07-overlap-selected", "重叠框点选后的层叠顺序", selected != old)
        crop("crop-corner-0", .init(dx: 12, dy: 15))
        let afterDrag = center.value as? String ?? "missing"
        log("interaction|split-corner-selection|before=\(selected)|after=\(afterDrag)")
        record("a07-overlap-after-corner", "拖角后选中编号", afterDrag == selected && selected != "missing")
        guard tap(button("移除框"), "remove box to reach twelve") else { return }
        record("a07-within-limit", "删至12框，确认可用", confirm.isEnabled && !label("最多 12 件").exists)
    }

    private func albumTiles() -> [XCUIElement] {
        let tiles = app.images.matching(identifier: "PXGGridLayout-Info")
            .allElementsBoundByIndex.filter { $0.isHittable }
        return tiles.count >= 4 ? tiles : []
    }

    private func inspectAlbumLimit(_ limit: Int, state: String) {
        var tiles = albumTiles()
        guard tiles.count >= 4 else {
            log("uncovered|\(state)|系统选图未通过可访问性暴露可点照片")
            return
        }
        var picked = 0
        for _ in 0...6 {
            for tile in tiles where tile.isHittable && !tile.isSelected {
                guard picked <= limit else { break }
                let before = tile.value ?? ""
                tile.tap()
                let changed = tile.isSelected || String(describing: tile.value ?? "") != String(describing: before)
                log("interaction|album-pick|limit=\(limit)|prior=\(picked)|changed=\(changed)|label=\(tile.label)|value=\(String(describing: tile.value))")
                if changed { picked += 1 }
                else if picked == limit {
                    record(state, "系统选图已选满并尝试再选一张，截图须人工复核", true)
                    return
                } else {
                    log("uncovered|\(state)|系统选图计数不可验证")
                    return
                }
            }
            if picked > limit {
                log("interaction|album-limit|limit=\(limit)|selected=\(picked)|review=over-limit")
                return
            }
            app.swipeUp()
            tiles = albumTiles()
        }
        log("uncovered|\(state)|未观察到额外一张试选")
    }

              func testNativePhotoPickerEvidence() {
                  // 仅打开系统选择器与取消。导入流程不提交相册选项。
                  if app.state != .notRunning { app.terminate() }
        seen = []
        large = false
        start = Date()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        width = app.windows.firstMatch.frame.width
        log("device|native-picker|window=\(app.windows.firstMatch.frame)")
        XCTAssertTrue(width == 375 || width == 390, "Actual logical width \(width)")
        guard tap(button("衣橱"), "wardrobe without fixture menu") else { return }
        openMenu("add-photos-menu")
        guard tap(button("从相册选"), "native wardrobe photo picker") else { return }
        let cancel = button("取消")
        let systemCancel = springboard.buttons["取消"]
        let shown = wait(cancel, seconds: 3) || wait(systemCancel, seconds: 3)
        record("a02", "系统相册选图页面", shown)
        if shown { inspectAlbumLimit(20, state: "a03") }
                  if !tap(cancel, "cancel album without importing", seconds: 1) {
                      tap(systemCancel, "cancel system album without importing", seconds: 1)
                  }
              }

              func testTripFeedbackEvidence() {
                  launch("trip-seed")
                  guard tap(button("出游"), "trip-segment") else { return }
                  let seasonTitle = label("季节")
                  let strategyTitle = label("策略")
                  let nightsTitle = label("几晚")
                  let minimal = item("trip-tendency-minimal")
                  let versatile = item("trip-tendency-versatile")
                  let theme = item("trip-tendency-theme")
                  let helpMinimal = item("trip-help-minimal")
                  let helpVersatile = item("trip-help-versatile")
                  let nightsValue = label("3 晚")
                  let packButton = button("打包")
                  // 季节选项限定在出游页季节行内（从季节标题到策略标题之间），不命中衣橱顶部同名页签。
                  func seasonOption(_ name: String) -> XCUIElement {
                      let top = seasonTitle.frame.minY, bottom = strategyTitle.frame.minY
                      let matches = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
                      return matches.first {
                          $0.exists && $0.frame.width > 1 && $0.frame.height > 1 &&
                              $0.frame.midY >= top && $0.frame.midY <= bottom
                      } ?? matches.max { $0.frame.midY < $1.frame.midY } ?? button(name)
                  }
                  let rowsShown = wait(seasonTitle) && wait(strategyTitle) && wait(nightsTitle)
                      && wait(minimal) && wait(versatile) && wait(theme)
                      && wait(helpMinimal) && wait(helpVersatile)
                      && wait(nightsValue) && wait(packButton)
                  let seasonAutumn = seasonOption("春秋")
                  let seasonShown = wait(seasonAutumn)
                  XCTAssertTrue(rowsShown && seasonShown, "出游页三行选项与策略行应完整出现")
                  let window = app.windows.firstMatch.frame
                  let titles = [("季节", seasonTitle), ("策略", strategyTitle), ("几晚", nightsTitle)]
                  for (name, element) in titles {
                      let frame = element.frame
                      log("interaction|trip-row|\(name)=\(frame)")
                      XCTAssertTrue(frame.width > 1 && frame.height > 1 && window.contains(frame), "\(name) 行标题应在窗口内")
                  }
                  XCTAssertLessThan(seasonTitle.frame.midY, strategyTitle.frame.midY, "季节行应在策略行上方")
                  XCTAssertLessThan(strategyTitle.frame.midY, nightsTitle.frame.midY, "策略行应在几晚行上方")
                  let strategyItems: [(String, XCUIElement)] = [
                      ("极简", minimal), ("多面", versatile), ("主题色", theme),
                      ("极简说明", helpMinimal), ("多面说明", helpVersatile),
                  ]
                  for (name, element) in strategyItems {
                      let frame = element.frame
                      log("interaction|trip-strategy|\(name)=\(frame)")
                      XCTAssertTrue(frame.width > 1 && frame.height > 1 && frame.height <= 48, "\(name) 不应折行")
                      XCTAssertTrue(window.contains(frame), "\(name) 应在 375 宽窗口内")
                      XCTAssertLessThanOrEqual(abs(frame.midY - strategyTitle.frame.midY), 4, "\(name) 应与策略行同一水平线")
                  }
                  for (name, element) in [("春秋", seasonAutumn), ("3 晚", nightsValue), ("打包", packButton)] {
                      let frame = element.frame
                      log("interaction|trip-control|\(name)=\(frame)")
                      XCTAssertTrue(frame.width > 1 && frame.height > 1 && window.contains(frame), "\(name) 应在 375 宽窗口内")
                  }
                  XCTAssertLessThanOrEqual(abs(seasonAutumn.frame.midY - seasonTitle.frame.midY), 4, "季节按钮应与季节行同一水平线")
                  XCTAssertLessThanOrEqual(abs(nightsValue.frame.midY - nightsTitle.frame.midY), 4, "晚数应与几晚行同一水平线")
                  XCTAssertLessThanOrEqual(abs(packButton.frame.midY - nightsTitle.frame.midY), 4, "打包按钮应与几晚行同一水平线")
                  guard tap(packButton, "pack minimal") else { return }
                  let stats = item("trip-stats")
                  let pick = item("trip-pick-looks")
                  let statsShown = waitUntil(10) {
                      stats.exists && stats.label == "7 件 / 4 套" && pick.exists
                  }
                  XCTAssertTrue(statsShown, "打包后应显示 7 件 / 4 套与自选搭配")
                  log("interaction|trip-ideas|stats=\(stats.frame)|label=\(stats.label)|pick=\(pick.frame)|pickLabel=\(pick.label)")
                  XCTAssertEqual(pick.label, "自选搭配")
                  XCTAssertTrue(window.contains(pick.frame), "自选搭配按钮应在 375 宽窗口内")
                  record("a20-trip-rows", "出游三行选项与自选搭配", statsShown)
                  guard tap(helpVersatile, "open versatile help") else { return }
                  let help = item("trip-help-text")
                  let helpText = "优先搭配更多风格、不同单品，尽量少重样，让出游的每一天都有新变化。"
                  let helpShown = waitUntil(5) { help.exists && help.label == helpText }
                  log("interaction|trip-help|frame=\(help.frame)|label=\(help.exists ? help.label : "<missing>")|minimalSelected=\(minimal.isSelected)")
                  XCTAssertTrue(helpShown, "点问号应展开对应策略说明")
                  XCTAssertTrue(minimal.isSelected, "问号只展开说明，不切换策略")
                  record("a21-trip-help", "策略问号展开说明", helpShown)
                  guard tap(helpVersatile, "close versatile help") else { return }
                  XCTAssertTrue(waitUntil(5) { !help.exists }, "再次点问号应收起说明")
                  let save = button("存入相册")
                  let boardLoaded = waitUntil(10) {
                      save.exists && save.isEnabled && save.label == "存入相册"
                  }
                  XCTAssertTrue(boardLoaded, "TripBoard 平铺图应加载完成且保存按钮可用")
                  log("interaction|trip-board|save=\(save.frame)|label=\(save.label)|items=\(label("7 件").exists)")
                  let scrollWindow = app.windows.firstMatch
                  func dragUp() {
                      let start = scrollWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
                      let end = scrollWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                      start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
                      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                  }
                  dragUp()
                  log("interaction|trip-flatlay|save=\(save.frame)|hittable=\(save.isHittable)|itemsLabel=\(label("7 件").frame)")
                  record("a22-trip-flatlay", "TripBoard 平铺图排版", save.exists)
                  for attempt in 1...4 {
                      if save.isHittable { break }
                      dragUp()
                      let hittable = save.isHittable
                      log("interaction|trip-save-drag|attempt=\(attempt)|save=\(save.frame)|hittable=\(hittable)")
                      if hittable { break }
                  }
                  log("interaction|trip-save-button|save=\(save.frame)|hittable=\(save.isHittable)|enabled=\(save.isEnabled)")
                  XCTAssertTrue(save.isHittable, "375 宽下应能滚到平铺图保存按钮")
                  record("a23-trip-board-save", "TripBoard 件数与存入相册按钮（未点击）", save.isHittable && save.label == "存入相册")
              }

    // MARK: - V2.3 383c913 补充走查

    private func runLoop(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func revealBySwiping(_ target: XCUIElement, maxSwipes: Int = 8) -> Bool {
        if !target.exists { _ = wait(target, seconds: 3) }
        var count = 0
        while target.exists && !target.isHittable && count < maxSwipes {
            app.swipeUp()
            runLoop(0.35)
            count += 1
        }
        return target.exists && target.isHittable
    }

    private func findHittable(_ query: XCUIElementQuery) -> XCUIElement? {
        query.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
    }

    private func buttonLabels(_ query: XCUIElementQuery, limit: Int = 24) -> [String] {
        query.allElementsBoundByIndex.prefix(limit).map { $0.label }.filter { !$0.isEmpty }
    }

    private func existingLabels(_ labels: [String], in app: XCUIApplication) -> [String] {
        labels.filter { label in
            app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch.exists
                || app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch.exists
        }
    }

    private func tapAnyButton(_ labels: [String], timeout: TimeInterval, _ action: String) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for name in labels {
                for target in [app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch,
                               springboard.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch] {
                    if target.exists && target.isHittable && target.isEnabled {
                        log("action|\(action)|tap|\(name)|\(target.frame)")
                        target.tap()
                        return name
                    }
                }
            }
            runLoop(0.2)
        } while Date() < deadline
        return nil
    }

    /// 系统文件页的「我的 iPhone」行：中间的空白字符随系统排版变化，不按固定空格匹配；跳过导航栏标题。
    private func tapMyIPhone(timeout: TimeInterval, _ action: String) -> String? {
        let predicate = NSPredicate(format: "label MATCHES %@ OR label == %@",
                                    "我的[^A-Za-z]{0,3}iPhone", "On My iPhone")
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for target in [app.cells.matching(predicate).firstMatch,
                           app.buttons.matching(predicate).firstMatch,
                           app.staticTexts.matching(predicate).firstMatch] {
                if target.exists && target.isHittable && target.frame.minY > 120 {
                    log("action|\(action)|tap|\(target.label)|\(target.frame)")
                    target.tap()
                    return target.label
                }
            }
            runLoop(0.2)
        } while Date() < deadline
        return nil
    }

    private func tapAnyElement(_ labels: [String], timeout: TimeInterval, _ action: String) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for name in labels {
                let predicate = NSPredicate(format: "label == %@", name)
                let targets = [app.buttons.matching(predicate).firstMatch,
                               app.cells.matching(predicate).firstMatch,
                               app.staticTexts.matching(predicate).firstMatch]
                for target in targets {
                    if target.exists && target.isHittable {
                        log("action|\(action)|tap|\(name)|\(target.frame)")
                        target.tap()
                        return name
                    }
                }
            }
            runLoop(0.2)
        } while Date() < deadline
        return nil
    }

    private func dragSlowUp(_ window: XCUIElement) {
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        runLoop(0.35)
    }

    private func dragSlowDown(_ window: XCUIElement) {
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        runLoop(0.3)
    }

    private func topRowY(_ rows: XCUIElementQuery) -> CGFloat {
        rows.allElementsBoundByIndex.map { $0.frame.minY }.min() ?? -.greatestFiniteMagnitude
    }

    /// 懒加载网格只渲染看过的卡片：计数前先回到顶部，再从头滚到底。
    private func scrollToTop(_ rows: XCUIElementQuery, topY: CGFloat, name: String) {
        let window = app.windows.firstMatch
        for _ in 0..<14 where topRowY(rows) < topY - 1 { dragSlowDown(window) }
        let atTop = waitUntil(5) { abs(self.topRowY(rows) - topY) <= 1 }
        log("interaction|scroll-top|\(name)|expected=\(topY)|actual=\(topRowY(rows))|ok=\(atTop)")
        XCTAssertTrue(atTop, "\(name) 计数前应回到列表顶部")
    }

    private func assertRowsEnd(_ rows: XCUIElementQuery, bar: CGFloat, state: String,
                               detail: String, scrolls: Bool = true) {
        func frames() -> [CGRect] { rows.allElementsBoundByIndex.map { $0.frame } }
        let first = frames()
        var last = first
        var settled = false
        let window = app.windows.firstMatch
        for _ in 0..<20 where !settled {
            dragSlowUp(window)
            let next = frames()
            settled = next == last
            last = next
        }
        XCTAssertTrue(settled, "\(state) 没有滚到底")
        if scrolls { XCTAssertNotEqual(first, last, "\(state) 内容不够长，没有滚动") }
        let bottom = last.map { $0.maxY }.max() ?? .infinity
        log("interaction|rows-end|\(state)|rows=\(last.count)|bottom=\(bottom)|bar=\(bar)")
        XCTAssertLessThanOrEqual(bottom, bar + 0.5, "\(state) 末行下沿应完全高于底栏上沿")
        XCTAssertGreaterThanOrEqual(bottom, bar - 24, "\(state) 末行离底栏不应超过 24pt")
        record(state, detail, true)
    }

    private func requestPhotoAddPermission(count: Int) -> Bool {
        for container in [springboard, app] {
            guard container.alerts.count > 0 else { continue }
            let alert = container.alerts.firstMatch
            let labels = buttonLabels(alert.buttons, limit: 12)
            log("interaction|photo-permission|count=\(count)|alert=\(alert.label)|buttons=\(labels)")
            let candidates = alert.buttons.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
            if let allow = candidates.first(where: { button in
                let label = button.label
                let low = label.lowercased()
                let deny = label.contains("不允许") || low.contains("don’t") || low.contains("don't")
                    || low.contains("not allow") || low.contains("disallow")
                let ok = label.hasPrefix("允许") || low == "allow" || low.contains("allow all")
                    || low.contains("allow full") || low.contains("allow access") || low == "ok" || label == "好"
                return ok && !deny
            }) {
                let chosen = allow.label
                log("action|photo-permission|allow|\(chosen)")
                allow.tap()
                return true
            }
        }
        return false
    }

    /// 本机相册里刚存的平铺图原件（宽 1280 的 PNG）。测试进程可直接读同一台模拟器的相册目录。
    private func newestFlatlay(after start: Date) -> CGImage? {
        guard let root = ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"],
              let files = FileManager.default.enumerator(at: URL(fileURLWithPath: root + "/Media/DCIM"),
                                                         includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        var newest: (date: Date, image: CGImage)?
        for case let url as URL in files where url.pathExtension.lowercased() == "png" {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date >= start, date > newest?.date ?? .distantPast,
                  let image = UIImage(contentsOfFile: url.path)?.cgImage, image.width == 1280 else { continue }
            newest = (date, image)
        }
        return newest?.image
    }

    /// 相册不向测试报告缩略图，介绍页又会晚弹，所以只认画面：先在截图里找到刚存那张的缩略图，按位置点开，
    /// 再核对整屏宽的大图就是导出原件。介绍页和通知授权随时出现随时点掉。拍不到就判失败。
    private func capturePhotosLibrary(count: Int, savedAfter: Date, gridId: String, openId: String) {
        guard let original = newestFlatlay(after: savedAfter) else {
            return XCTFail("\(openId)：模拟器相册目录里没有刚存的平铺图")
        }
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        XCTAssertTrue(waitUntil(20) { photos.state == .runningForeground }, "系统相册未启动")
        let bounds = photos.windows.firstMatch.frame
        // 比对用半个点一格。缩略图是居中裁成的正方形，一行 5 张；大图占满屏宽。
        let w = Int(bounds.width/2), h = Int(bounds.height/2)
        let side = w/5, tall = w*original.height/original.width
        let square = CGRect(x: 0, y: (original.height-original.width)/2, width: original.width, height: original.width)
        guard let cropped = original.cropping(to: square), let thumb = gray(cropped,side,side),
              let full = gray(original,w,tall) else { return XCTFail("\(openId)：导出原件读不出") }
        let introLabels = ["继续", "完成", "开始使用", "好", "关闭", "Continue", "Done", "Get Started", "OK",
                           "Next", "下一步", "知道了", "Not Now", "以后再说"]
        var popupDismissals = 0
        func photosPopupVisible() -> Bool {
            if springboard.alerts.count > 0 || photos.alerts.count > 0 { return true }
            if photos.buttons.matching(NSPredicate(format: "label IN %@", introLabels)).firstMatch.exists { return true }
            return photos.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label CONTAINS %@",
                "What's New", "New Features", "新功能")).firstMatch.exists
        }
        func dismissPopup() -> Bool {
            guard photosPopupVisible() else { return false }
            popupDismissals += 1
            let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@",
                                                                       ["Don’t Allow", "Don't Allow", "不允许"])).firstMatch
            if deny.exists && deny.isHittable {
                log("action|photos-popup|tap|\(deny.label)")
                deny.tap()
                popupDismissals = 0
                return true
            }
            for container in [springboard, photos] where container.alerts.count > 0 {
                let alert = container.alerts.firstMatch
                let buttons = alert.buttons.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
                if let target = buttons.first {
                    log("action|photos-popup|tap|alert=\(alert.label)|\(target.label)")
                    target.tap()
                    popupDismissals = 0
                    return true
                }
            }
            let predicate = NSPredicate(format: "label IN %@", introLabels)
            let intro = (photos.buttons.matching(predicate).count > 0
                         ? photos.buttons.matching(predicate)
                         : photos.descendants(matching: .any).matching(predicate))
                .allElementsBoundByIndex.filter { $0.exists }
            if let target = intro.first(where: { $0.isHittable }) {
                log("action|photos-popup|tap|\(target.label)")
                target.tap()
                popupDismissals = 0
                return true
            }
            // 「What's New」等系统介绍页可能还在滑入，或按钮不在首屏：等动画并把按钮滑出来。
            log("interaction|photos-popup|present|attempt=\(popupDismissals)|buttons=\(buttonLabels(photos.buttons, limit: 16))")
            if popupDismissals >= 4 {
                let window = photos.windows.firstMatch
                if window.exists {
                    if popupDismissals % 2 == 0 {
                        log("action|photos-popup|swipe-up|attempt=\(popupDismissals)")
                        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.88))
                        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
                        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
                    } else {
                        log("action|photos-popup|swipe-down|attempt=\(popupDismissals)")
                        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
                        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
                        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
                    }
                }
            }
            return true
        }
        var opened = false, taps = 0
        let deadline = Date().addingTimeInterval(120)
        while !opened, Date() < deadline {
            if dismissPopup() { runLoop(1.0); continue }
            let shot = XCUIScreen.main.screenshot()
            guard let image = shot.image.cgImage, let screen = gray(image,w,h) else { continue }
            let large = bestMatch(full,w,tall,in:screen,w,h)
            if large.score >= 0.9 {
                // 系统弹层可能晚一拍出现：先消弹窗，并等画面连续几次都无弹窗、无变化且仍是大图再取图。
                var stable = true
                var previous = screen
                for _ in 0..<4 {
                    if dismissPopup() { stable = false; break }
                    let check = XCUIScreen.main.screenshot()
                    guard let cg = check.image.cgImage, let pixels = gray(cg,w,h) else { stable = false; break }
                    var changed = 0
                    for index in 0..<min(previous.count, pixels.count)
                    where abs(Int(previous[index]) - Int(pixels[index])) > 12 {
                        changed += 1
                        if changed > pixels.count / 50 { break }
                    }
                    if changed > pixels.count / 50 { stable = false; break }
                    previous = pixels
                    guard bestMatch(full,w,tall,in:pixels,w,h).score >= 0.9 else { stable = false; break }
                    runLoop(0.4)
                }
                if !stable || dismissPopup() { runLoop(0.8); continue }
                let verified = XCUIScreen.main.screenshot()
                if photosPopupVisible() { runLoop(0.8); continue }
                log("interaction|photos-opened|\(openId)|score=\(large.score)|taps=\(taps)")
                record(openId, "相册中查看 \(count) 件导出图，已与导出原件核对", true, verified: verified)
                opened = true
                break
            }
            let small = bestMatch(thumb,side,side,in:screen,w,h)
            log("interaction|photos-grid|\(openId)|thumb=\(small)|large=\(large.score)")
            guard small.score >= 0.8 else { runLoop(1); continue }
            if dismissPopup() { runLoop(1.0); continue }
            record(gridId, "相册图库 \(count) 件导出图", true, verified: shot)
            photos.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: Double(small.x*2+side), dy: Double(small.y*2+side))).tap()
            taps += 1
            runLoop(2)
        }
        if !opened {
            let failure = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            failure.name = "diagnose-\(openId)"
            failure.lifetime = .keepAlways
            add(failure)
        }
        XCTAssertTrue(opened, "\(openId)：120 秒内没有拍到相册单张大图，点了 \(taps) 次")
        photos.terminate()
        app.activate()
        XCTAssertTrue(waitUntil(12) { app.state == .runningForeground }, "未回到 OOTD")
        runLoop(0.5)
    }

    /// 3) 平铺图 5/12/20 件 + a) 存入相册全流程：滚到按钮完全高于底栏、允许权限、已存入相册、相册里的导出图。
    func testTripBoardsAndAlbum() {
        defer { app.launchEnvironment.removeValue(forKey: "OOTD_WALK_TRIP_ITEMS") }
        let plans: [(count: Int, looks: Int, tag: String, ids: [String])] = [
            (5, 1, "five", ["a24-board-five", "a25-save-five", "a26-saved-five",
                            "a27-album-five-grid", "a28-album-five-open"]),
            (12, 3, "twelve", ["a29-board-twelve", "a30-save-twelve", "a31-saved-twelve",
                               "a32-album-twelve-grid", "a33-album-twelve-open"]),
            (20, 4, "twenty", ["a34-board-twenty", "a35-save-twenty", "a36-saved-twenty",
                               "a37-album-twenty-grid", "a38-album-twenty-open"]),
        ]
        for plan in plans {
            app.launchEnvironment["OOTD_WALK_TRIP_ITEMS"] = String(plan.count)
            launch("trip-seed")
            guard tap(button("出游"), "trip-segment-\(plan.tag)") else { return }
            guard tap(button("打包"), "pack-\(plan.tag)") else { return }
            let stats = item("trip-stats")
            let expected = "\(plan.count) 件 / \(plan.looks) 套"
            let packed = waitUntil(15) { stats.exists && stats.label == expected }
            log("interaction|trip-board|count=\(plan.count)|stats=\(stats.exists ? stats.label : "<missing>")|expected=\(expected)")
            XCTAssertTrue(packed, "\(plan.count) 件应打包为 \(expected)")
            let save = button("存入相册")
            let loaded = waitUntil(15) { save.exists && save.isEnabled && save.label == "存入相册" }
            XCTAssertTrue(loaded, "\(plan.count) 件平铺图应加载完成")
            runLoop(0.5)
            record(plan.ids[0], "\(plan.count) 件平铺图画面", loaded)
            let window = app.windows.firstMatch
            let bar = button("灵感库").frame.minY - 10
            var drags = 0
            while save.exists && save.frame.maxY > bar && drags < 18 {
                dragSlowUp(window)
                drags += 1
            }
            let saveFrame = save.frame
            log("interaction|trip-save-above|count=\(plan.count)|save=\(saveFrame)|bar=\(bar)|drags=\(drags)|hittable=\(save.isHittable)")
            XCTAssertLessThanOrEqual(saveFrame.maxY, bar, "\(plan.count) 件：存入相册按钮下沿应完全高于底栏上沿")
            XCTAssertTrue(save.isHittable, "\(plan.count) 件：滚到底栏上方后存入相册应可点")
            record(plan.ids[1], "\(plan.count) 件：存入相册按钮完全高于底栏", true)
            let saveStart = Date().addingTimeInterval(-1)
            guard tap(save, "save-album-\(plan.tag)") else { return XCTFail("\(plan.count) 件：没点到存入相册") }
            let deadline = Date().addingTimeInterval(15)
            var sawToast = false
            var allowed = false
            repeat {
                if contains("已存入相册").exists { sawToast = true; break }
                if !allowed { allowed = requestPhotoAddPermission(count: plan.count) }
                runLoop(0.15)
            } while Date() < deadline
            log("interaction|trip-saved|count=\(plan.count)|toast=\(sawToast)|permission=\(allowed)")
            XCTAssertTrue(sawToast, "\(plan.count) 件保存后应出现已存入相册提示")
            record(plan.ids[2], "\(plan.count) 件已存入相册", sawToast)
            capturePhotosLibrary(count: plan.count, savedAfter: saveStart, gridId: plan.ids[3], openId: plan.ids[4])
            if plan.count == 20 {
                // 长列表夹具的出游页没有可搭灵感，是空页；有内容的滚到底在这里拍。
                var lastY = save.frame.minY
                for _ in 0..<14 {
                    dragSlowUp(window)
                    let y = save.frame.minY
                    if abs(y - lastY) < 0.5 { break }
                    lastY = y
                }
                log("interaction|trip-end|count=20|save=\(save.frame)|bar=\(bar)")
                record("a41-trip-end-twenty", "20 件出游页滚到底", true)
            }
        }
    }

    /// 3) OOTD_WALK_LONG_LISTS=1：8 套灵感、10 件衣服、8 条暂缺、10 件断舍离，五个页面各拍滚到底。
    func testLongListsEvidence() {
        app.launchEnvironment["OOTD_WALK_LONG_LISTS"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "OOTD_WALK_LONG_LISTS") }
        launch("trip-seed")
        let bar = button("灵感库").frame.minY - 10
        guard tap(button("灵感库"), "library-tab") else { return }
        let looks = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(waitUntil(15) { looks.count > 0 }, "灵感库应有 8 套灵感")
        log("interaction|long-lists|library_top=\(looks.count)")
        assertRowsEnd(looks, bar: bar, state: "a39-library-end", detail: "灵感库长列表滚到底")
        log("interaction|long-lists|library_bottom=\(looks.count)")
        guard tap(button("衣橱"), "wardrobe-tab") else { return }
        let cards = app.buttons.matching(identifier: "closet-card")
        XCTAssertTrue(waitUntil(15) { cards.count > 0 }, "衣橱全部应有 10 件衣服")
        log("interaction|long-lists|closet_top=\(cards.count)")
        assertRowsEnd(cards, bar: bar, state: "a40-all-end", detail: "衣橱全部长列表滚到底")
        log("interaction|long-lists|closet_bottom=\(cards.count)")
        guard tap(button("出游"), "trip-segment") else { return }
        let packButton = button("打包")
        XCTAssertTrue(wait(packButton), "出游页应有打包按钮")
        _ = tap(packButton, "pack-long-lists")
        runLoop(0.8)
        let stats = item("trip-stats")
        log("interaction|long-lists|trip_stats=\(stats.exists ? stats.label : "<missing>")")
        let window = app.windows.firstMatch
        for _ in 0..<2 { dragSlowUp(window) }
        runLoop(0.3)
        record("a41-trip-end", "出游页滚到底", true)
        guard tap(button("暂缺"), "needs-segment") else { return }
        let needs = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "套灵感"))
        XCTAssertTrue(waitUntil(15) { needs.count == 8 }, "暂缺应有 8 条")
        log("interaction|long-lists|needs=\(needs.count)")
        assertRowsEnd(needs, bar: bar, state: "a42-needs-end", detail: "暂缺 8 条滚到底")
        guard tap(button("断舍离"), "declutter-segment") else { return }
        let stale = app.buttons.matching(identifier: "declutter-card")
        XCTAssertTrue(waitUntil(15) { stale.count > 0 }, "断舍离应有 10 件")
        log("interaction|long-lists|declutter_top=\(stale.count)")
        assertRowsEnd(stale, bar: bar, state: "a43-declutter-end", detail: "断舍离长列表滚到底")
        log("interaction|long-lists|declutter_bottom=\(stale.count)")
    }

    /// c) 入库：一图多件→确认→保存；拆分后重新识别仍多件；识别成功单件手动拆分不确认返回内容不变。
    func testImportMultiRecheckEvidence() {
        // Part 1：一图多件从点按钮、确认到保存
        launch("batch-bounds")
        guard mixed() else { return }
        let multiButton = item("import-split-1")
        let multiShown = waitUntil(20) { multiButton.exists && multiButton.label == "一图多件" }
        log("interaction|multi-button|exists=\(multiButton.exists)|label=\(multiButton.exists ? multiButton.label : "<missing>")|frame=\(multiButton.exists ? "\(multiButton.frame)" : "<none>")")
        XCTAssertTrue(multiShown, "第二张多件应显示一图多件按钮")
        record("a44-multi-button", "一图多件按钮", multiShown)
        guard tap(multiButton, "open-multi-editor") else { return }
        let confirm = item("import-confirm-boxes")
        let overLimit = label("最多 12 件")
        XCTAssertTrue(wait(confirm) && wait(overLimit), "13 框应显示最多 12 件并禁用确认")
        runLoop(0.3)
        log("interaction|multi-editor|confirm=\(confirm.exists ? confirm.label : "<missing>")|enabled=\(confirm.isEnabled)|overLimit=\(overLimit.exists)")
        XCTAssertFalse(confirm.isEnabled, "13 框时确认应禁用")
        record("a45-multi-limit", "多件拆分 13 框超限", overLimit.exists && !confirm.isEnabled)
        guard tap(button("移除框"), "remove-one-box") else { return }
        let withinLimit = waitUntil(5) { confirm.isEnabled && !overLimit.exists }
        log("interaction|multi-confirm|enabled=\(confirm.isEnabled)|limitGone=\(!overLimit.exists)")
        XCTAssertTrue(withinLimit, "移除一框到 12 框后应可确认")
        record("a46-multi-confirm", "多件拆分减到 12 框可确认", withinLimit)
        guard tap(confirm, "confirm-multi-boxes") else { return }
        let ready = waitUntil(30) {
            self.item("import-retry-1").exists && self.item("import-retry-1").label == "重新识别"
                && self.label("已拆成 12 件").exists
        }
        log("interaction|multi-ready|ready=\(ready)|splitLabel=\(label("已拆成 12 件").exists ? label("已拆成 12 件").label : "<missing>")")
        XCTAssertTrue(ready, "多件确认后应拆分为可保存状态")
        record("a47-multi-ready", "多件确认后拆分结果", ready)
        let save = item("ingest-save")
        let saveReady = waitUntil(10) { save.exists && save.isEnabled && save.label == "放进衣橱 2 件" }
        log("interaction|multi-save|exists=\(save.exists)|label=\(save.exists ? save.label : "<missing>")|enabled=\(save.isEnabled)")
        XCTAssertTrue(saveReady, "保存按钮应显示放进衣橱 2 件")
        record("a48-multi-save", "多件待保存 2 件", saveReady)
        guard tap(save, "request-save-multi") else { return }
        let partial = button("先存其余 2 件")
        let partialShown = wait(partial, seconds: 8)
        log("interaction|multi-reminder|partialShown=\(partialShown)")
        XCTAssertTrue(partialShown, "有不完整框时应提示先存其余 2 件")
        guard tap(partial, "save-rest-2") else { return }
        let savedToast = contains("已放进衣橱")
        let saved = waitUntil(12) { savedToast.exists }
        log("interaction|multi-saved|toast=\(saved)|label=\(savedToast.exists ? savedToast.label : "<missing>")")
        XCTAssertTrue(saved, "保存后应出现已放进衣橱提示")
        record("a49-multi-saved", "多件保存完成", saved)
        if tap(item("ingest-close"), "close-after-save", seconds: 4) {
            if wait(button("放弃"), seconds: 4) { _ = tap(button("放弃"), "discard-remaining") }
        }
        let cards = app.buttons.matching(identifier: "closet-card")
        let savedCards = waitUntil(12) { cards.count == 2 }
        log("interaction|multi-saved-cards|count=\(cards.count)|two=\(savedCards)")
        XCTAssertTrue(savedCards, "衣橱应新增 2 件")

        // Part 2：重新识别仍多件 + 单件手动拆分不确认返回
        launch("batch-upload")
        guard mixed() else { return }
        let singleSplit = item("import-split-1")
        let singleEdit = item("import-edit-1")
        let singleReady = waitUntil(30) {
            singleSplit.exists && singleSplit.label == "手动拆分" && singleEdit.exists
        }
        log("interaction|single-ready|ready=\(singleReady)|split=\(singleSplit.exists ? singleSplit.label : "<missing>")|edit=\(singleEdit.exists ? singleEdit.label : "<missing>")")
        XCTAssertTrue(singleReady, "第二张单件识别成功应显示手动拆分")
        runLoop(0.3)
        if !singleSplit.isHittable { _ = revealBySwiping(singleSplit) }
        let beforeLabel = singleEdit.label
        let beforeFrame = singleEdit.frame
        log("interaction|single-before|label=\(beforeLabel)|frame=\(beforeFrame)")
        record("a51-single-before", "识别成功单件手动拆分前", singleReady)
        guard tap(singleSplit, "single-manual-split") else { return }
        let editorShown = wait(item("import-confirm-boxes"), seconds: 8) && wait(button("返回"), seconds: 5)
        XCTAssertTrue(editorShown, "单件点手动拆分应进入拆分页")
        record("a52-single-editor", "识别成功单件点手动拆分", editorShown)
        guard tap(button("返回"), "single-return-without-confirm") else { return }
        let returned = waitUntil(10) {
            !self.item("import-confirm-boxes").exists && self.item("import-edit-1").exists
                && self.item("import-split-1").exists
        }
        runLoop(0.4)
        let afterLabel = item("import-edit-1").label
        let afterSplit = item("import-split-1").label
        log("interaction|single-after|returned=\(returned)|label=\(afterLabel)|split=\(afterSplit)|same=\(afterLabel == beforeLabel)")
        XCTAssertTrue(returned, "手动拆分不确认返回应回到入库页")
        XCTAssertEqual(afterLabel, beforeLabel, "单件手动拆分不确认返回后内容不应变化")
        XCTAssertEqual(afterSplit, "手动拆分", "返回后仍应是识别成功单件")
        record("a53-single-after", "单件手动拆分不确认返回内容不变", returned && afterLabel == beforeLabel)

        // 拆分后重新识别：batch-upload 首次确认失败，重试成功拆成 2 件，再点重新识别仍为 2 件
        let saveButton = item("ingest-save")
        guard tap(saveButton, "pending-save-reminder") else { return }
        let goSplit = button("去拆分")
        XCTAssertTrue(wait(goSplit, seconds: 8), "有未拆分照片应提示去拆分")
        guard tap(goSplit, "go-split") else { return }
        let confirmBoxes = item("import-confirm-boxes")
        XCTAssertTrue(wait(confirmBoxes), "应进入拆分页")
        guard tap(button("添加框"), "add-first-box"), tap(button("添加框"), "add-second-box") else { return }
        guard tap(confirmBoxes, "confirm-two-boxes") else { return }
        let failedRetry = item("import-retry-0")
        let failed = waitUntil(25) { failedRetry.exists && failedRetry.label == "重新识别" }
        log("interaction|split-first-failed|failed=\(failed)|label=\(failedRetry.exists ? failedRetry.label : "<missing>")")
        XCTAssertTrue(failed, "首次拆分识别应失败并显示重新识别")
        guard tap(failedRetry, "retry-split-once") else { return }
        let splitReady = waitUntil(30) { self.label("已拆成 2 件").exists && self.item("import-retry-0").exists }
        log("interaction|split-ready|ready=\(splitReady)|label=\(label("已拆成 2 件").exists ? label("已拆成 2 件").label : "<missing>")")
        XCTAssertTrue(splitReady, "重试后应拆成 2 件")
        let recheckButton = item("import-retry-0")
        guard tap(recheckButton, "recheck-split") else { return }
        _ = waitUntil(5) {
            !self.label("已拆成 2 件").exists || self.label("拆分中").exists || self.label("识别中").exists
        }
        let rechecked = waitUntil(30) {
            self.label("已拆成 2 件").exists && self.item("import-retry-0").exists
                && self.item("import-retry-0").label == "重新识别"
                && !self.label("拆分中").exists && !self.label("识别中").exists
        }
        let recheckSplitLabel = label("已拆成 2 件")
        log("interaction|recheck-multi|ready=\(rechecked)|label=\(recheckSplitLabel.exists ? recheckSplitLabel.label : "<missing>")|button=\(item("import-retry-0").exists ? item("import-retry-0").label : "<missing>")")
        XCTAssertTrue(rechecked, "重新识别后仍应拆成 2 件")
        record("a50-recheck-multi", "拆分后重新识别仍多件", rechecked)
    }

    /// 已拆成 2 件的照片点「重新识别」，数出 1 件后界面自动变回单件。
    func testImportRecheckSingleEvidence() {
        app.launchEnvironment["OOTD_WALK_RECHECK_SINGLE"] = "1"
        defer { app.launchEnvironment.removeValue(forKey: "OOTD_WALK_RECHECK_SINGLE") }
        launch("batch-upload")
        let save = item("ingest-save"), confirm = item("import-confirm-boxes"), retry = item("import-retry-0")
        let two = label("已拆成 2 件"), edit = item("import-edit-0")
        guard mixed(), waitUntil(30, { self.item("import-edit-1").exists }),
              tap(save, "pending-save-reminder"), tap(button("去拆分"), "go-split"),
              tap(button("添加框"), "add-first-box"), tap(button("添加框"), "add-second-box"),
              tap(confirm, "confirm-two-boxes"),
              // 夹具首次拆分识别固定失败，重试后才有两件。
              tap(retry, "retry-split-once", seconds: 25),
              waitUntil(30, { two.exists && retry.exists && save.label == "放进衣橱 3 件" }) else {
            return XCTFail("没走到已拆成 2 件")
        }
        record("a60-recheck-before", "重新识别前：已拆成 2 件", true)
        XCTAssertFalse(edit.exists, "拆分状态不应有单件的修改行")
        guard tap(retry, "recheck-to-single") else { return XCTFail("点不到重新识别") }
        let single = waitUntil(30) {
            !two.exists && edit.exists && self.item("import-split-0").label == "手动拆分"
                && save.label == "放进衣橱 2 件" && save.isEnabled
        }
        log("interaction|recheck-single|ready=\(single)|edit=\(edit.exists ? edit.label : "<missing>")|split=\(item("import-split-0").label)|save=\(save.label)")
        XCTAssertTrue(single, "数出 1 件后应自动变回单件，可保存 2 件")
        XCTAssertFalse(retry.exists, "变回单件后不应再有重新识别")
        record("a61-recheck-single", "重新识别数出 1 件，自动变回单件", single)
    }

    /// d) 出游页：切夏、冬，切多面，几晚加减，展开极简问号，各拍一张出游页本身。
    func testTripControlsEvidence() {
        launch("trip-seed")
        guard tap(button("出游"), "trip-segment") else { return }
        let seasonTitle = label("季节")
        let strategyTitle = label("策略")
        let nightsTitle = label("几晚")
        XCTAssertTrue(wait(seasonTitle) && wait(strategyTitle) && wait(nightsTitle), "出游页三行应出现")
        func seasonOption(_ name: String) -> XCUIElement {
            let top = seasonTitle.frame.minY, bottom = strategyTitle.frame.minY
            let matches = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
            return matches.first {
                $0.exists && $0.frame.width > 1 && $0.frame.height > 1 &&
                    $0.frame.midY >= top && $0.frame.midY <= bottom
            } ?? matches.max { $0.frame.midY < $1.frame.midY } ?? button(name)
        }
        let summer = seasonOption("夏")
        XCTAssertTrue(wait(summer), "应有夏季节选项")
        guard tap(summer, "season-summer") else { return }
        XCTAssertTrue(waitUntil(4) { summer.isSelected }, "点夏应选中")
        runLoop(0.3)
        record("a54-trip-summer", "出游页切夏", summer.isSelected)
        let winter = seasonOption("冬")
        XCTAssertTrue(wait(winter), "应有冬季节选项")
        guard tap(winter, "season-winter") else { return }
        XCTAssertTrue(waitUntil(4) { winter.isSelected }, "点冬应选中")
        runLoop(0.3)
        record("a55-trip-winter", "出游页切冬", winter.isSelected)
        let versatile = item("trip-tendency-versatile")
        XCTAssertTrue(wait(versatile), "应有多面策略")
        guard tap(versatile, "tendency-versatile") else { return }
        XCTAssertTrue(waitUntil(4) { versatile.isSelected }, "点多面应选中")
        runLoop(0.3)
        record("a56-trip-versatile", "出游页切多面", versatile.isSelected)
        func stepperButton(_ side: String, value: XCUIElement) -> XCUIElement? {
            let row = app.buttons.allElementsBoundByIndex.filter {
                $0.exists && $0.frame.width > 10 && $0.frame.height > 10
                    && abs($0.frame.midY - value.frame.midY) <= 6
            }
            log("interaction|trip-nights|side=\(side)|label=\(value.label)|frames=\(row.map { "\($0.frame)" })")
            if side == "minus" {
                return row.filter { $0.frame.maxX <= value.frame.minX + 1 }
                    .max { $0.frame.maxX < $1.frame.maxX }
            }
            return row.filter { $0.frame.minX >= value.frame.maxX - 1 && $0.frame.width < 70 }
                .min { $0.frame.minX < $1.frame.minX }
        }
        let nightsValue = label("3 晚")
        XCTAssertTrue(wait(nightsValue), "默认应为 3 晚")
        guard let plus = stepperButton("plus", value: nightsValue) else {
            return XCTFail("未找到晚数加按钮")
        }
        guard tap(plus, "nights-plus") else { return }
        let fourNights = label("4 晚")
        XCTAssertTrue(fourNights.waitForExistence(timeout: 5), "点加应变成 4 晚")
        record("a57-trip-nights-plus", "几晚加到 4 晚", fourNights.exists)
        guard let minus = stepperButton("minus", value: fourNights) else {
            return XCTFail("未找到晚数减按钮")
        }
        guard tap(minus, "nights-minus") else { return }
        let threeNights = label("3 晚")
        XCTAssertTrue(threeNights.waitForExistence(timeout: 5), "点减应回到 3 晚")
        record("a58-trip-nights-minus", "几晚减回 3 晚", threeNights.exists)
        let helpMinimal = item("trip-help-minimal")
        XCTAssertTrue(wait(helpMinimal), "应有极简问号")
        guard tap(helpMinimal, "open-minimal-help") else { return }
        let helpText = item("trip-help-text")
        let helped = helpText.waitForExistence(timeout: 5)
        log("interaction|trip-help|shown=\(helped)|text=\(helpText.exists ? helpText.label : "<missing>")")
        XCTAssertTrue(helped, "点极简问号应展开说明")
        record("a59-trip-help", "展开极简问号说明", helped)
    }

    private struct SeedCover {
        let r: Double
        let g: Double
        let b: Double
        var text: String { String(format: "%.2f,%.2f,%.2f", r, g, b) }
    }

    private typealias SeedLook = (tag: String, name: String, season: String, slots: [String], cover: SeedCover)

    /// 与 `AcceptanceFixture.seedTripLooks` 逐套对应，每行是「名称 匹配状态」和该套独有的封面颜色；
    /// 颜色顺序/数值与 `AcceptanceFixture.lookCoverColors` 一致（红/蓝/绿/橙/紫/青）。
    private let seedLooks: [SeedLook] = [
        ("complete-one", "齐全 1", "春秋", ["黑色大衣 已有", "白色衬衫 已有", "牛仔蓝牛仔裤 已有", "黑色运动鞋 已有"],
         SeedCover(r: 0.90, g: 0.10, b: 0.10)),
        ("complete-two", "齐全 2", "春秋", ["藏青色针织衫 已有", "驼色休闲裤 已有"],
         SeedCover(r: 0.10, g: 0.20, b: 0.90)),
        ("missing", "缺件", "春秋", ["军绿色夹克 缺失", "白色衬衫 已有"],
         SeedCover(r: 0.10, g: 0.70, b: 0.20)),
        ("zero", "零匹配", "春秋", ["浅蓝色卫衣 缺失", "米白色半身裙 缺失"],
         SeedCover(r: 0.95, g: 0.65, b: 0.05)),
        ("manual", "手动指定", "春秋", ["黑色大衣 已有", "藏青色针织衫 已有"],
         SeedCover(r: 0.70, g: 0.10, b: 0.70)),
        ("winter", "冬季", "冬", ["黑色大衣 已有", "深灰色针织衫 缺失", "黑色休闲裤 缺失"],
         SeedCover(r: 0.05, g: 0.70, b: 0.80)),
    ]

    /// 取元素截图中心区域的均色（各通道 0...1），用于核对灵感详情显示的封面图。
    private func coverColor(_ element: XCUIElement) -> (r: Double, g: Double, b: Double)? {
        guard element.exists, let cg = element.screenshot().image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard w > 8, h > 8 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let x0 = w / 4, x1 = max(x0 + 1, w * 3 / 4), y0 = h / 4, y1 = max(y0 + 1, h * 3 / 4)
        var r = 0.0, g = 0.0, b = 0.0, count = 0.0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * w + x) * 4
                r += Double(pixels[i]); g += Double(pixels[i + 1]); b += Double(pixels[i + 2]); count += 1
            }
        }
        guard count > 0 else { return nil }
        return (r / count / 255, g / count / 255, b / count / 255)
    }

    private func coverDistance(_ color: (r: Double, g: Double, b: Double), _ expected: SeedCover) -> Double {
        let dr = color.r - expected.r, dg = color.g - expected.g, db = color.b - expected.b
        return sqrt(dr * dr + dg * dg + db * db)
    }

    /// 详情页里每个槽位的名称和匹配状态。
    private func detailSlots() -> [String] {
        let rows = app.buttons.matching(NSPredicate(format:
            "identifier != 'look-card' AND (label ENDSWITH '已有' OR label ENDSWITH '相近' OR label ENDSWITH '缺失')"))
        return rows.allElementsBoundByIndex.map { row in
            row.label.components(separatedBy: CharacterSet(charactersIn: ",，"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0 != "照片" }.joined(separator: " ")
        }
    }

    private func openLook(_ index: Int) -> Bool {
        let card = app.buttons.matching(identifier: "look-card").element(boundBy: index)
        let window = app.windows.firstMatch
        for _ in 0..<6 where !(card.exists && card.isHittable) {
            if card.exists, card.frame.midY < window.frame.midY { dragSlowDown(window) } else { dragSlowUp(window) }
        }
        return tap(card, "open-look-\(index)")
    }

    /// 逐套打开灵感核对季节、槽位、匹配状态和封面图。六套都要各自对上一张卡片，不只数总数；
    /// 6 套封面颜色各不相同，逐套核对恢复的是原封面（不是只判 240×320 尺寸）。
    private func checkEveryLook(_ moment: String, shots: Bool) {
        for season in ["春秋", "冬"] {
            guard tap(button(season), "looks-season-\(season)") else { return XCTFail("\(moment)：切不到\(season)") }
            let expected = seedLooks.filter { $0.season == season }
            let cards = app.buttons.matching(identifier: "look-card")
            XCTAssertTrue(waitUntil(15) { cards.count == expected.count },
                          "\(moment)：\(season)应有 \(expected.count) 套，实际 \(cards.count)")
            var left = expected
            for index in 0..<expected.count {
                guard openLook(index), wait(label("单品匹配")) else { XCTFail("\(moment)：\(season)第 \(index+1) 套打不开"); continue }
                let photo = item("look-detail-photo")
                let loaded = waitUntil(10) { photo.exists && photo.value as? String == "240x320" }
                let slots = detailSlots()
                let seasonKept = app.buttons.matching(NSPredicate(format: "label == %@", season))
                    .allElementsBoundByIndex.contains { $0.isHittable && $0.isSelected }
                let found = left.firstIndex { $0.slots == slots }
                XCTAssertTrue(loaded, "\(moment)：\(season)第 \(index+1) 套封面图应能读出")
                XCTAssertTrue(seasonKept, "\(moment)：\(season)第 \(index+1) 套季节应为\(season)")
                if let found {
                    let look = left.remove(at: found)
                    var observed = "<none>"
                    var colorOK = false
                    if loaded {
                        var color = coverColor(photo)
                        colorOK = waitUntil(5) {
                            guard let next = coverColor(photo) else { return false }
                            color = next
                            return coverDistance(next, look.cover) <= 0.30
                        }
                        if let color { observed = String(format: "%.2f,%.2f,%.2f", color.r, color.g, color.b) }
                    }
                    log("interaction|backup-look|\(moment)|\(season)|\(index)|name=\(look.name)|photo=\(loaded)|season=\(seasonKept)|cover=\(colorOK)|color=\(observed)|expected=\(look.cover.text)|slots=\(slots)")
                    XCTAssertTrue(colorOK, "\(moment)：\(season)第 \(index+1) 套（\(look.name)）封面不是原封面：实测 \(observed)，应为 \(look.cover.text)")
                    if shots { record("b26-look-\(look.tag)", "\(moment)：\(look.name)", true) }
                } else {
                    log("interaction|backup-look|\(moment)|\(season)|\(index)|name=<none>|photo=\(loaded)|season=\(seasonKept)|slots=\(slots)")
                    XCTFail("\(moment)：\(season)第 \(index+1) 套和任何一套都对不上，槽位 \(slots)")
                }
                guard tap(button("返回"), "close-look-\(index)"),
                      waitUntil(8, { !self.label("单品匹配").exists }) else { return XCTFail("\(moment)：详情页关不掉") }
            }
            for look in left { XCTFail("\(moment)：缺少「\(look.name)」，应有 \(look.slots)") }
        }
        _ = tap(button("春秋"), "looks-season-back")
    }

    private func closeSettings() {
        let navSave = app.navigationBars.buttons.matching(NSPredicate(format: "label == %@", "保存")).firstMatch
        if navSave.exists && navSave.isHittable {
            navSave.tap()
        } else {
            _ = tapAnyButton(["保存"], timeout: 3, "dismiss-settings")
        }
    }

    /// b) 备份：导出存成文件再导入该文件，拍导入前后件数，并逐套核对 6 套灵感。
    /// 导出后先删掉冬季那套，导入没起作用就对不上。
    func testBackupRoundTripEvidence() {
        launch("trip-seed")
        let cards = app.buttons.matching(identifier: "closet-card")
        XCTAssertTrue(waitUntil(20) { cards.count > 0 }, "导入前衣橱应有种子单品")
        let window = app.windows.firstMatch
        record("b17-backup-before-closet", "导入前衣橱", true)
        let closetTopY = topRowY(cards)
        var last = cards.allElementsBoundByIndex.map { $0.frame }
        for _ in 0..<14 {
            dragSlowUp(window)
            let next = cards.allElementsBoundByIndex.map { $0.frame }
            if next == last && !next.isEmpty { break }
            last = next
        }
        let beforeCloset = cards.count
        log("interaction|backup-count|before_closet=\(beforeCloset)")
        XCTAssertGreaterThan(beforeCloset, 0)
        guard tap(button("灵感库"), "library-tab") else { return }
        let looks = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(waitUntil(20) { looks.count > 0 }, "导入前灵感库应有种子灵感")
        let looksTopY = topRowY(looks)
        var lastLooks = looks.allElementsBoundByIndex.map { $0.frame }
        for _ in 0..<10 {
            dragSlowUp(window)
            let next = looks.allElementsBoundByIndex.map { $0.frame }
            if next == lastLooks && !next.isEmpty { break }
            lastLooks = next
        }
        let beforeLooks = looks.count
        log("interaction|backup-count|before_looks=\(beforeLooks)")
        XCTAssertEqual(beforeLooks, 5, "导入前灵感库应有 5 套")
        record("b18-backup-before-looks", "导入前灵感库", beforeLooks == 5)
        checkEveryLook("导入前", shots: false)
        guard tap(button("衣橱"), "wardrobe-tab") else { return }
        guard tap(item("closet-settings-gear"), "open-settings") else { return }
        let export = button("导出备份")
        XCTAssertTrue(wait(export, seconds: 12), "设置页应有导出备份")
        _ = revealBySwiping(export)
        guard tap(export, "export-backup") else { return }
        runLoop(1.5)
        let pickerLabels = existingLabels(["存储", "保存", "Save", "移动", "完成", "Done", "取消", "Cancel",
                                            "我的 iPhone", "On My iPhone", "浏览", "Browse", "最近项目", "Recents"], in: app)
        log("interaction|backup-export-picker|labels=\(pickerLabels)|button_count=\(app.buttons.count)|nav_count=\(app.navigationBars.count)")
        record("b19-backup-export-picker", "导出备份：系统文件存储页", true)
        let storeButton = app.buttons.matching(NSPredicate(format: "label == %@", "存储")).firstMatch
        // 系统文件页冷启动可能白屏近一分钟：「存储」最多等 90 秒，出现就点，超时算失败。
        let storeStart = Date()
        let stored = waitUntil(90) {
            if storeButton.exists, storeButton.isHittable, storeButton.isEnabled {
                self.log("action|backup-export-save|tap|存储|\(storeButton.frame)")
                storeButton.tap()
                return true
            }
            if !storeButton.exists { _ = self.tapMyIPhone(timeout: 0, "backup-export-location") }
            return false
        }
        log("interaction|backup-export-save|stored=\(stored)|waited=\(Date().timeIntervalSince(storeStart))")
        XCTAssertTrue(stored, "90 秒内应出现并点到「存储」")
        let backToSettings = waitUntil(20) { export.exists && export.isHittable }
        log("interaction|backup-exported|back=\(backToSettings)")
        XCTAssertTrue(backToSettings, "导出备份保存文件后应回到设置页")
        runLoop(0.3)
        record("b20-backup-exported", "导出备份完成返回设置页", backToSettings)
        closeSettings()
        guard tap(button("灵感库"), "library-delete-all") else { return XCTFail("回不到灵感库") }
        let cardsQuery = app.buttons.matching(identifier: "look-card")
        for season in ["春秋", "冬"] {
            guard tap(button(season), "season-before-delete-\(season)") else { return XCTFail("切不到\(season)") }
            let expected = seedLooks.filter { $0.season == season }.count
            XCTAssertTrue(waitUntil(10) { cardsQuery.count == expected }, "\(season)删除前应有 \(expected) 套")
            var rounds = 0
            while cardsQuery.count > 0, rounds < 8 {
                let before = cardsQuery.count
                guard openLook(0), wait(label("单品匹配")), revealBySwiping(button("删除灵感")),
                      tap(button("删除灵感"), "delete-look-\(season)-\(before)"),
                      tap(button("确认删除"), "confirm-delete-\(season)-\(before)") else {
                    return XCTFail("\(season)还有 \(before) 套，没能删掉")
                }
                let deleted = waitUntil(10) {
                    !self.label("单品匹配").exists
                        && self.app.buttons.matching(identifier: "look-card").count == before - 1
                }
                XCTAssertTrue(deleted, "\(season)删掉一套后列表未更新（剩 \(before) 套）")
                rounds += 1
            }
            let cleared = waitUntil(10) {
                self.app.buttons.matching(identifier: "look-card").count == 0 && self.label("本季暂无灵感").exists
            }
            log("interaction|backup-cleared|\(season)|remaining=\(cardsQuery.count)|cleared=\(cleared)")
            XCTAssertTrue(cleared, "\(season)的灵感应全部清除后再导入")
        }
        record("b27-looks-cleared", "导出后删掉全部 6 套灵感", cardsQuery.count == 0)
        guard tap(button("春秋"), "spring-after-delete"), tap(button("衣橱"), "wardrobe-reopen"),
              tap(item("closet-settings-gear"), "reopen-settings") else { return XCTFail("回不到设置页") }
        let importButton = button("导入备份")
        _ = revealBySwiping(importButton)
        guard tap(importButton, "import-backup") else { return }
        runLoop(1.5)
        let importPickerLabels = existingLabels(["存储", "保存", "Save", "移动", "完成", "Done", "取消", "Cancel",
                                                 "我的 iPhone", "On My iPhone", "浏览", "Browse", "最近项目", "Recents"], in: app)
        log("interaction|backup-import-picker|labels=\(importPickerLabels)|button_count=\(app.buttons.count)|nav_count=\(app.navigationBars.count)")
        record("b21-backup-import-picker", "导入备份：系统文件选择页", true)
        let filePredicate = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "OOTD-备份", ".zip")
        let fileCell = app.cells.matching(filePredicate).firstMatch
        let fileAny = app.descendants(matching: .any).matching(filePredicate).firstMatch
        var picked = false
        if waitUntil(4, { fileCell.exists || fileAny.exists }) {
            let hit = fileCell.exists ? fileCell : fileAny
            log("interaction|backup-import-file|exists=\(hit.exists)")
            hit.tap()
            picked = true
        }
        if !picked {
            _ = tapAnyElement(["浏览", "Browse", "我的 iPhone", "On My iPhone"], timeout: 3, "backup-import-browse")
            runLoop(1.0)
            _ = tapMyIPhone(timeout: 2, "backup-import-location")
            runLoop(1.0)
            if waitUntil(4, { fileCell.exists || fileAny.exists }) {
                let hit = fileCell.exists ? fileCell : fileAny
                log("interaction|backup-import-file|exists=\(hit.exists)")
                hit.tap()
                picked = true
            }
        }
        log("interaction|backup-import-picked|picked=\(picked)|button_count=\(app.buttons.count)")
        XCTAssertTrue(picked, "导入备份应能选中刚导出的 OOTD 备份 zip")
        let alertShown = waitUntil(10) { self.app.alerts.count > 0 }
        let alertLabels = alertShown ? buttonLabels(app.alerts.firstMatch.buttons, limit: 8) : []
        log("interaction|backup-import-alert|shown=\(alertShown)|buttons=\(alertLabels)")
        XCTAssertTrue(alertShown, "选择备份后应弹出覆盖确认")
        record("b22-backup-import-alert", "导入备份覆盖确认", alertShown)
        var confirmed = false
        if alertShown && app.alerts.count > 0 {
            let confirmImport = app.alerts.firstMatch.buttons.matching(NSPredicate(format: "label == %@", "确认导入")).firstMatch
            if confirmImport.exists && confirmImport.isHittable {
                confirmImport.tap()
                confirmed = true
            }
        }
        if !confirmed {
            confirmed = tapAnyButton(["确认导入"], timeout: 5, "confirm-import") != nil
        }
        XCTAssertTrue(confirmed, "应点击确认导入")
        _ = waitUntil(5) { self.app.alerts.count == 0 }
        closeSettings()
        let restoredToast = contains("已恢复备份")
        let restored = waitUntil(2) { restoredToast.exists }
        log("interaction|backup-restored|toast=\(restored)|label=\(restoredToast.exists ? restoredToast.label : "<missing>")")
        record("b23-backup-restored", "导入备份后返回", true)
        let afterCards = app.buttons.matching(identifier: "closet-card")
        XCTAssertTrue(waitUntil(20) { afterCards.count > 0 }, "导入后应回到衣橱并显示单品")
        record("b24-backup-after-closet", "导入后衣橱", true)
        scrollToTop(afterCards, topY: closetTopY, name: "closet-after")
        var lastAfter = afterCards.allElementsBoundByIndex.map { $0.frame }
        for _ in 0..<14 {
            dragSlowUp(window)
            let next = afterCards.allElementsBoundByIndex.map { $0.frame }
            if next == lastAfter && !next.isEmpty { break }
            lastAfter = next
        }
        let afterCloset = afterCards.count
        log("interaction|backup-count|after_closet=\(afterCloset)")
        XCTAssertEqual(afterCloset, beforeCloset, "导入后衣橱件数应与导出前一致")
        // 小屏懒加载网格会回收顶部几行，全部列表数不全 9 件：再按互不重叠的四类逐一精确核对。
        var closetTotal = 0
        for (name, expected) in [("上装", 2), ("外套", 3), ("下装", 2), ("鞋包配饰", 2)] {
            guard tap(button(name), "filter-after-\(name)") else {
                XCTFail("导入后应能切到\(name)")
                return
            }
            let matched = waitUntil(5) { afterCards.count == expected }
            let count = afterCards.count
            log("interaction|backup-category|\(name)|expected=\(expected)|count=\(count)")
            XCTAssertTrue(matched, "导入后\(name)应有 \(expected) 件，实际 \(count)")
            closetTotal += count
        }
        log("interaction|backup-count|after_closet_total=\(closetTotal)")
        XCTAssertEqual(closetTotal, 9, "导入后衣橱应有 9 件")
        guard tap(button("灵感库"), "library-tab-after") else { return }
        let afterLooksQuery = app.buttons.matching(identifier: "look-card")
        XCTAssertTrue(waitUntil(20) { afterLooksQuery.count > 0 }, "导入后灵感库应有内容")
        scrollToTop(afterLooksQuery, topY: looksTopY, name: "looks-after")
        var lastAfterLooks = afterLooksQuery.allElementsBoundByIndex.map { $0.frame }
        for _ in 0..<10 {
            dragSlowUp(window)
            let next = afterLooksQuery.allElementsBoundByIndex.map { $0.frame }
            if next == lastAfterLooks && !next.isEmpty { break }
            lastAfterLooks = next
        }
        let afterLooks = afterLooksQuery.count
        log("interaction|backup-count|after_looks=\(afterLooks)")
        XCTAssertEqual(afterLooks, beforeLooks, "导入后灵感套数应与导出前一致")
        record("b25-backup-after-looks", "导入后灵感库", afterLooks == beforeLooks)
        checkEveryLook("导入后", shots: true)
    }
          }
