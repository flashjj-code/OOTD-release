# OOTD 2.3.0 模拟器验收

在 GitHub Actions 手动运行 **OOTD iOS IPA**（分支 `feat/ootd-v2-3` 或发版快照同名分支）。工作流无需填写 inputs。下载 `ootd-v23-acceptance`，按路径目录和三位步骤序号查看 PNG。产物同时包含原始 `.xcresult` 和 `xcodebuild` 日志。断言失败或 App 退出会使工作流失败，失败前的附件仍会上传。模拟器真图 artifact 为 `ootd-v23-sim-shots`（8 屏 1170×2532），无签名 ipa artifact 为 `OOTD-v2-unsigned`。

## 验收条目：35 条（原定 30 + 追加 3 + P4-R2 对接 2）

- 原有 **22 条**界面验收按规格 6.1 改造：**删除 2 条、改写 5 条、其余保留**；新增 **U1–U10**（规格 6.2，每条一个独立测试方法）；原定总数 **22 − 2（S5B、D07）+ 10 = 30**。
- 按总监追加要求（msg_33804d5418c0）补 3 条追加验收场景 **U11–U13**：手填稿回读、关拆分再开重新识别、第二件写入失败后重试（原定总数 33 条界面验收；另有 `OOTDTests` 单测/专项与 P3 `scripts/p3-harness` 覆盖纯逻辑，不计入界面条数）。
- 按 P4 第 2 轮对接单（coordinator msg_8b069ae09368，`b82a60c` 已并入主线 `41f946f`）补 2 条界面验收 **U14–U15**（异色低置信未决行点选/全选跳过、取消与进入最近删除保留多选、拍合照重试/取消/返回多选的临时文件清理、无候选行、失败返回多选），并扩写 **U6**（并列行点整行/全选跳过、改选 chip 不增件、成功路径临时文件清零）与 **U5**（找回后角标刷新）；总数 **35 条界面验收**。

> **关于「旧 UI 步骤在 CI 上记录为取消（原因未证实）」**：CI 取消不等于「已知不适配」，本次**不据此删减或放宽任何旧用例**。合入最新主线（含 P3 复审修复 `04bae61`、P4 第 2 轮 `41f946f`）后逐条核对旧 22 条：**20 条保留/改写（原断言保留或加强）、2 条因功能已删除（S5B、D07）且均有替代覆盖**，对照见下节；保留项与改写项的断言未因 CI 取消而降级。

## 旧 22 条覆盖对照（合入后核对）

| 原用例 | 原覆盖功能点 | 现处理 | 现覆盖位置（测试方法 / PNG 目录） | 说明 |
| --- | --- | --- | --- | --- |
| S1A | 分类失败 → 取消重试弹框 → 放弃 | 改写保留 | `testS1ARetryDialogCancelAndAbandon`（`S1A`）；「重试后仍失败 → 放弃」另由 `testD06…`（`D06`）覆盖 | 灵感页启动；`recognizeLook` 返回 nil 即识别失败（弹「重新识别/放弃识别」）；取消→回失败态→可重开；**放弃识别 → 手动灵感表单（层/款式/版型/色名）可保存**；`ingest-destination=存进灵感库` |
| S1B（含 S5A 预填） | 重试成功 → 识别结果预填 | 改写保留 | `testS1BRetryRecognizesAndS5AConfirmsPrefill`（`S1B-S5A`） | 灵感页启动；`retry` 场景 `recognizeLook` 首次 nil、重试成功；预填 款式/版型/色名/层 与保存断言沿用；追加 toast `已存为灵感`、去向断言 |
| S1C | 多件拆解失败（可编辑默认框）→ 重试识别 | 保留 | `testS1CSplitFailureAndRetry`（`S1C`）；失败后**关再开**重试另由 `testU12…`（`U12`）覆盖 | 衣橱页 `split-retry`，仍走 2 件夹具（`group_01`）；断言不变；「重试识别」按钮点击链路保留 |
| S2A | 放大查看原图、关闭后表单保留 | 保留 + 加强 | `testS2ALookZoomKeepsForm`（`S2A`）；单击关闭专项 `testU9…`（`U9`） | `zoom()` 已去 `image.tap()`；追加「重开大图→单击中心关闭→表单值保留」；原断言（`1200x1600@1.00`、pinch、版型=修身）保留 |
| S2B | 单件/批量各自打开自己的原图 | 保留 | `testS2BSingleAndBatchZoomUseTheirOwnOriginals`（`S2B`） | `zoom()` 改造后断言不变（单件 `1200x1600`；批量 `1200x1600` / `1200x1500`） |
| S3 | 七层款式菜单 + 无层默认 + 合并去重 | 保留 | `testS3StyleMenusForAllSevenLayers`（`S3`） | 不改；七层期望集合与合并去重断言原样保留 |
| S3-save | 保存四类代表款并回开核对 | 保留 | `testS3SaveRepresentativeStylesAndOpenItemDetails`（`S3-save`） | 不改 |
| S4-batch | 批量灵感保存、双封面、计数 | 保留 | `testS4BatchLookSaveClosesWithBothCovers`（`S4-batch-look`） | 启动页改为灵感页（默认）；断言不变 |
| S4-S7 | 灵感保存、列表/详情真图渲染、放大 | 保留 | `testS4S7LookSaveClosesAndListAndDetailShowClearImages`（`S4-S7`） | 页面去向调整；断言不变（`900x1200`、`已有 0 / 2`、放大 `1200x1600`） |
| S4-S5B | 单件 + 批量衣橱保存（关掉一件） | 保留 | `testS4S5BSingleAndBatchWardrobeSaves`（`S4-S5B`） | 启动页改为衣橱页；断言不变（1→3 张卡） |
| S5B | 手动去向仍识别 | **删除**（功能已不存在） | 去向由 `testU1…`（`U1`）灵感页、`testU2…`（`U2`）衣橱页覆盖；手填去向/回读见 `testU11…`（`U11`） | V2.3 B9 取消去向三选弹窗；「手动去向」不再存在，不是为凑绿 |
| S5C / S2C | 多件裁切控件（确认/取消、拖框四角、切件、增删框、放大、保存、反切回单件） | 保留 | `testS5CS2CMultiCropControlsAndSave`（`S5C-S2C`） | P3 复审后「反切回单件」改为还原原稿快照（不重新识别）；断言不变（开关 0/1/0、2 件夹克+牛仔裤、临时文件清空） |
| D01 | 灵感单张编辑 → 关闭取消保留 → 再放弃 | 保留 | `testD01DiscardSingleLookAfterCancelPreservesEdits`（`D01`） | 随页面去向（灵感页启动）；断言不变 |
| D02 | 灵感批量改第二张 → 放弃 | 保留 | `testD02DiscardBatchLooksAfterEditingSecond`（`D02`） | 同上 |
| D03 | 衣橱单件编辑 → 放弃 | 保留 | `testD03DiscardSingleItemAfterEditing`（`D03`） | 衣橱页启动；断言不变 |
| D04 | 衣橱批量关第二张 → 放弃 | 保留 | `testD04DiscardBatchItemsWithSecondDisabled`（`D04`） | 同上；`ingest-enabled-1` 判定保留 |
| D05 | 一图多件加/删/编辑框 → 放弃 | 保留 | `testD05DiscardSplitAfterAddingRemovingAndEditingCrop`（`D05`） | 同上；断言不变 |
| D06 | 识别中关闭禁用 → 失败 → 重试/放弃 | 改写保留 | `testD06CloseDisabledDuringRecognitionThenAbandonFailure`（`D06`） | 保持灵感页启动；`slow` = `recognizeLook` 睡 8s 后 nil；断言不变（识别中 `ingest-close` 禁用 → 结束后恢复；失败弹框 → 重新识别再失败 → 放弃进手动灵感表单）；补强：识别结束恢复可用、二次失败弹框等待 |
| D07 | 取消未知去向 | **删除**（功能已不存在） | 去向固定路径由 `U1`/`U2` 覆盖；取消/关闭同类路径由 D01–D05 与 `U13` 失败态保留草稿覆盖 | V2.3 B9 起去向只由页面决定，无未知去向弹窗；不是为凑绿 |
| D08 | 灵感编辑拆解季节/加槽位/删槽位 → 取消恢复 | 保留 | `testD08CancelLookEditorAfterSeasonAndSlotChanges`（`D08`） | 不改；计数法断言保留 |
| D09 | 单品编辑层/款式/颜色 → 取消恢复 | 保留 | `testD09CancelWardrobeEditorRestoresLayersStyleAndColor`（`D09`） | 不改 |
| D10 | 三个批量编辑器取消 + 删除 | 改写保留 | `testD10CancelThreeBatchEditorsAndDeletion`（`D10`）；多选清单细项由 `testU4…`（`U4`）、回收站由 `testU5…`（`U5`）覆盖 | 删除改走 `DeleteConfirmSheet`：取消不删、确认「移出 2 件」、衣橱清空、最近删除 +2；原批量编辑取消/原单品不变断言保留 |

### 删除项（已登记，不是为凑绿）

| 原用例 | 处理 | 原因 |
| --- | --- | --- |
| S5B 手动去向仍识别 | **删除**，由 U1/U2/U11 覆盖 | V2.3 B9 取消入库 sheet 的去向三选弹窗（「存为灵感 / 放进衣橱 / 取消」），去向只由当前页面决定（灵感页 → 灵感库，衣橱页 → 衣橱）；「手动去向」功能已不存在。 |
| D07 取消未知去向 | **删除**，由 U1/U2/U13 与 D01–D05 覆盖 | 同上：`Ingest.choose` 与未知去向不存在；去向固定后的打开/关闭/取消/失败保留草稿路径覆盖在 U1、U2、U11–U13 与 D01–D05。 |

## 剧目对照（35 条，与 `ios/OOTDUITests/AcceptanceTests.swift` 测试方法一一对应）

| PNG 目录 / 用例 | 测试方法 | 剧本与步骤摘要 | 关键断言 | 截图（步骤 ≤5 张 + 关键证据） | 依赖 / 备注 |
| --- | --- | --- | --- | --- | --- |
| `S1A` | `testS1ARetryDialogCancelAndAbandon` | S1 · P9-02/03：灵感页启动，`failure` 场景 `recognizeLook` 失败 → 头部「识别失败」+「重新识别 / 放弃识别」→ 取消 → 再点「识别失败」重开弹框 → 放弃识别 → 手动灵感表单填层/款式/版型/颜色 → 保存 | 失败弹框两选项出现；取消后回失败态；放弃后 `ingest-destination=存进灵感库`；手动表单可保存并新增 1 套灵感；临时文件清空 | `failure-dialog`（证据）、`destination-preserved`、`manual-slot-ready`、`save-manual-look`、`manual-look-card` | 改写（去向三选删除、失败触发条件重定义） |
| `S1B-S5A` | `testS1BRetryRecognizesAndS5AConfirmsPrefill` | S1B / S5A：灵感页启动，`retry` 场景 `recognizeLook` 首次 nil、重试成功 → 识别结果预填 | 重试后 `ingest-destination=存进灵感库`；预填 款式=夹克 / 版型=宽松 / 色名=藏青色 / 外层已选；保存后出现灵感卡 | `failure-dialog`（证据）、`retry-prefilled-valid`、`retry-result-saved` | 改写（页面去向 + `retry=recognizeLook` 首次 nil 后成功） |
| `S1C` | `testS1CSplitFailureAndRetry` | S1C：衣橱页 `split-retry`，手动一图多件首次 `recognizeMulti` 失败 → 显示可编辑默认框 → 点「重试识别」识别出 2 件 → 选第二件 | 失败文案 + `crop-center` 可操作；重试后 `牛仔蓝牛仔裤` 可选中、保存可用 | 步骤截图由 `add()`/`split()`/`retry-split` 等自动拍 | 保留；仍走 2 件夹具（`group_01`） |
| `S2A` | `testS2ALookZoomKeepsForm` | S2A：灵感表单打开原图 → `zoom()` 捏合放大/拖动/关闭 → **再打开大图单击画面中心关闭** → 回表单 | 原图 `1200x1600@1.00`、pinch >1.25、左上角关闭；单击中心关闭后表单值（版型=修身）保留 | `open-original-viewer`、`zoom-scale-increased`、`single-tap-closes-zoom`、`single-tap-dismissed` | `zoom()` 已去掉 `image.tap()`；追加单击关闭断言（U9 为主） |
| `S2B` | `testS2BSingleAndBatchZoomUseTheirOwnOriginals` | S2B：单件 `识别结果图片` 与批量 `draft-photo-0/1` 各自打开自己的原图 | 单件 `1200x1600`；批量第 1 张 `1200x1600`、第 2 张 `1200x1500`；表单保持 | `open-original-viewer`、`zoom-scale-increased`、`verified-value` 等 | `zoom()` 改造后断言不变 |
| `S3` | `testS3StyleMenusForAllSevenLayers` | S3 · Part 2.1 / P9-10：无层默认款式菜单、七层菜单、中层+内搭合并去重 | 每层菜单集合与预期完全一致；无层默认项；合并去重；选中回填 | `no-layer-catalog`、`style-suggestions`（证据）、`verify-catalog-*` | 不改 |
| `S3-save` | `testS3SaveRepresentativeStylesAndOpenItemDetails` | S3 · P3-07 / P5-06：保存外层/鞋/包/配饰四类代表款并回开核对 | 保存后卡片出现；回开字段与层选中正确 | `style-list-refreshed`（证据）、`saved-layer-verified-*` | 不改 |
| `S4-batch-look` | `testS4BatchLookSaveClosesWithBothCovers` | S4 · P9-11：灵感页（默认）批量 2 张入库 | `已存为灵感`；sheet 关闭；灵感卡 2 张；两张封面可见；临时文件清空 | `add-menu-ready`、`save-two-looks`、`second-cover-visible` | 启动页改为灵感页（默认）；页面去向 |
| `S4-S7` | `testS4S7LookSaveClosesAndListAndDetailShowClearImages` | S4 / 第七项：灵感入库、列表与详情渲染真图、详情预览 900×1200、放大原图 | 识别槽位出现；保存 toast；列表/详情图有细节（亮度标准差）；`已有 0 / 2`；放大 `1200x1600`；返回列表卡仍在 | `recognized-slot`、`list-rendered-reference-detail`、`detail-rendered-reference-detail`、`zoom-scale-increased` | 页面去向（灵感页默认） |
| `S4-S5B` | `testS4S5BSingleAndBatchWardrobeSaves` | S4 · P9-12：衣橱页单件保存 + 批量 3 张关掉第 2 张保存 2 件 | toast `已放进衣橱 · 1 件` / `· 2 件`；卡片 1 → 3 | `save-single`、`verified-1-cards`、`save-enabled-batch`、`verified-3-cards` | 启动页改为衣橱页；页面去向 |
| `S5C-S2C` | `testS5CS2CMultiCropControlsAndSave` | S5 · P9-01/06/07/08：多件开关确认/取消、拖框/四角、切件、增删框、放大、保存、反切回单件 | 开关值 0/1/0；裁切框移动并留在画布内；空白框禁用保存；保存 2 件（夹克+牛仔裤）；反切回单件后表单恢复（原稿快照还原）；临时文件清空 | 多张步骤截图（`enable-split`、`drag-*`、`two-recognized-crops` 等） | 保留；仍走 2 件夹具。**run 50074899355 修复**：确认「一图多件」后等确认弹层收起再切形态（`UploadSheet.requestSplitToggle`），`titleVisibility` 不再随 `ingest.mode` 变化；`Ingest` 的降采样/三档处理/多件裁切移出主线程（`ImagePipeline.prepareAsync/downsampledJPEGAsync/cropBatch` + `CaptureService.preCropPieces`，多件一次解码批量裁切） |
| `D01` | `testD01DiscardSingleLookAfterCancelPreservesEdits` | D-01：灵感单张编辑后关闭→取消保留，再放弃 | 取消后版型=修身；放弃后空库、临时文件清空 | `ask-to-discard`、`confirmed` 等 | 不改断言；随页面去向（灵感页启动） |
| `D02` | `testD02DiscardBatchLooksAfterEditingSecond` | D-02：灵感批量改第 2 张后放弃 | 放弃后空库、临时文件清空 | 步骤截图 | 同上 |
| `D03` | `testD03DiscardSingleItemAfterEditing` | D-03：衣橱单件编辑后放弃 | 放弃后空衣橱、临时文件清空 | 步骤截图 | 随页面去向（衣橱页启动） |
| `D04` | `testD04DiscardBatchItemsWithSecondDisabled` | D-04：衣橱批量 3 张关掉第 2 张再放弃 | `ingest-enabled-1` 0→关闭；放弃后空衣橱 | `toggle-second-off` 等 | 同上 |
| `D05` | `testD05DiscardSplitAfterAddingRemovingAndEditingCrop` | D-05：一图多件加/删/编辑框后放弃 | 放弃后空衣橱、临时文件清空 | 步骤截图 | 同上 |
| `D06` | `testD06CloseDisabledDuringRecognitionThenAbandonFailure` | D-06：灵感页 `slow` 场景（`recognizeLook` 睡 8s 后 nil）：识别中关闭禁用 → 失败弹框 → 重新识别再等 8s → 再次失败 → 放弃识别 → 手动灵感表单 | 识别中 `ingest-close` 禁用；结束后关闭恢复可用；失败头部 + 两选项；第二次失败后仍可放弃；放弃进入手动灵感表单（`存进灵感库`） | `close-disabled-during-recognition`、`select-1-…photos`（证据）、`second-failure`（证据）、`manual-form-destination` | 改写；保持灵感页启动，慢窗口改挂 `recognizeLook` |
| `D08` | `testD08CancelLookEditorAfterSeasonAndSlotChanges` | D-08：灵感编辑拆解改季节/加槽位/删槽位后取消恢复 | 计数法：删槽位后匹配按钮正好少 1；取消后原季节与槽位恢复 | `blank-slot-added`、`last-slot-removed`（证据）、`old-slot-restored`、`original-season-and-slots-restored` | 不改 |
| `D09` | `testD09CancelWardrobeEditorRestoresLayersStyleAndColor` | D-09：衣橱单品编辑层/款式/颜色后取消恢复 | 取消回开：中层未选中、款式衬衫、色名白色 | `changed-*`、`original-layer-style-color` | 不改 |
| `D10` | `testD10CancelThreeBatchEditorsAndDeletion` | D-10：三个批量编辑器取消保留；**删除改走确认清单**：多选 2 件 → 垃圾桶 → `DeleteConfirmSheet`（2 行、按钮「移出 2 件」）→ 取消不删 → 再确认「移出 2 件」→ 衣橱空、最近删除 +2 | 批量编辑取消后原单品不变；确认清单标题/行数/按钮文案；取消后仍 2 件且最近删除 0；确认后 toast `已移出衣橱 · 2 件`、`暂无单品`、最近删除角标 2、最近删除页 2 件 | `delete-confirm-opened`、`confirm-list-two-rows`、`both-still-selected`、`verified-0-cards`/`trash-two-items` | **改写**（删除改确认清单） |
| `U1` | `testU1InspirationAddDestinationAndLine` | 灵感页点加号：连线/高亮出现 → 选「测试图片 1」→ 入库 sheet 顶「存进灵感库」→ 保存 | `add-photos-line` 出现、label=`将存入灵感库`、value∈{line,highlight}、2.5s 内消失；`ingest-destination=存进灵感库`；toast `已存为灵感`；灵感库 +1 且衣橱仍 0；临时文件清空 | `sheet-destination`、`library-one-look`、`wardrobe-untouched` | 新增；连线窗口内不截图（避免吃掉 2s 计时）；菜单文案由 `DestinationTests` 单测断言。**run 50074899355 修复**：加号由「系统 `Menu` + `.simultaneousGesture`」改为「`Button` 显式 `flashAddingDestination()` + popover 来源面板」（iOS 18 上 `Menu` 吞掉 SwiftUI 手势，点加号不触发连线）；`AddingLine` 增加透明占位保证 `add-photos-line` 无障碍元素稳定存在 |
| `U2` | `testU2WardrobeAddDestinationTrimAndFailure` | 衣橱页点加号：连线指向衣橱 → 入库 `border_01.jpg`（去边）→ 保存；再以 `failure` 场景重开：衣橱页 `classify=unknown` → 识别失败 → 放弃识别 → 手动单品表单保存 | `add-photos-line` label=`将存入衣橱`；`ingest-destination=存进衣橱`；preview 长边 1200、宽度≈1200×1122/2412 ±1px（不写死 559×1200）、四角内缩 4pt 小块平均亮度 >10（非纯黑）；手动单品可保存 1 件 | `sheet-destination`、`border-preview-trimmed`、`wardrobe-failure-dialog`（证据）、`manual-item-ready`、`verified-1-cards` | 新增；去边依赖 B8 `BorderTrimmer`（已合入）。**run 50074899355 修复**：同 U1 加号连线触发；确认弹层/入库 sheet 呈现见实现注释 |
| `U3` | `testU3MultiFlatAndSplitFromLook` | 衣橱页 `multi` 场景自动进一图多件 → 3 件（酒红针织衫/驼色休闲裤/酒红围巾）→ 保存 3 件；灵感页 `multi` 场景：本机提示条出现且不自动改去向 → 点一图多件（确认）→ 去向变衣橱 → 关开关（确认「关闭」）→ 回灵感表单 | 3 件菜单与卡片；提示条 `ingest-split-hint` 出现且 `存进灵感库`/`存为灵感` 不变；一图多件后 `存进衣橱`/`放进衣橱`、`crop-canvas` 出现、提示条消失；关开关后 `存进灵感库`、`draft-0-藏青色夹克` 出现（不是单品表单）；临时文件清空 | `three-pieces`、`split-hint`、`look-split-to-wardrobe`、`restored-look-form` | 新增；本机检测器按 6.5 对 `group_` 场景注入替身（等价已启用）；关开关后为原稿快照还原 |
| `U4` | `testU4MultiDeleteConfirmList` | 多选入口确认清单（`trash-seed`）：选 1 件黑大衣 + 1 件酒红针织衫 → 垃圾桶 → 2 行；取消单项 → 「移出 1 件」→ 再取消 → 「移出 0 件」+「至少留一件」+禁用；取消清单不删；重新确认移出 2 件 | 行数 2；行原图 `delete-confirm-photo-<id>` 的 value=`Media/originals/<id>.jpg` 且图片已加载；`similar-badge-<id>=还有相似款`、顶部「其中 1 件有相似款…」、展开「衣橱里还有：黑色大衣」+ 相似缩略图；取消不删（衣橱卡仍在、回收站仍 2）；确认后 3 件、回收站角标 4、最近删除页 4 件 | `confirm-list-two-rows`、`similar-expanded`、`zero-selected`、`confirm-two-selected`、`trash-four-items` | 新增；改写自 B3 验收 1–3。衣橱 5 件种子用首屏卡片 + 卡片内容 + 回收站计数核对（两列 LazyVGrid 第 3 行不一定预渲染，不硬断言「5 张同时可见」） |
| `U5` | `testU5TrashRestorePurgeAndEmpty` | 最近删除页（`trash-seed`）：2 件（剩 3 天 / 20 天）→ 找回毛衣 → 回衣橱并核对字段/图片 → 彻底删除两步（「彻底删除」→「确认彻底删除？」→ 删）→ 空态 | `trash-title`、副标题；`trash-days-*=还剩 3 天/还剩 20 天`；卡片图已加载（媒体文件仍在）；找回 toast `已找回`、回收站剩 1、**返回衣橱后 `closet-trash-entry` 角标刷新为 1**（P4-R2 ③）、衣橱出现毛衣卡（+1）、字段 毛衣/深灰色/常规/中层选中、图仍加载；第一步不删、第二步删后 `trash-empty=回收站是空的`；角标回 0 | `trash-two-items`、`days-left-3`、`days-left-20`、`restored-item-fields`、`trash-empty` | 新增；「手动槽位不恢复」由 `TrashTests` 单测覆盖（本次种子无引用该件的灵感）；找回后抠图队列在模拟器恒回退，不碰推理；列表/角标刷新依赖 TrashView `.task + .onChange(revision)` 与 Catalog 失败也 reload（P4-R2 ③，已在主线） |
| `U6` | `testU6PhotoDeleteMulti` | 拍照批量删除（`multi-delete`：衣橱 5 件，合照 `group_02.jpg`=delete_01 识别 3 件）：清单一打开即 3 行；黑大衣行 2 个 chips（A/B）默认不勾，酒红/驼唯一默认勾选；**点并列行整行不勾；取消两行后「全选」只恢复有明确默认的行（仍跳过并列行）；点 A→3 件+相似高亮；取消全选只清可操作项保留显式 A（1 件）→ 再全选恢复 3 件且仍保留 A；改选 B 不增件+相似高亮切到 B；再点回 A** → 移出 | 3 行；`delete-confirm-row-piece-0=未勾选`、`piece-1/2=已勾选`；chips 共 4 个（A/B/酒红/驼）；`并列候选，点选一件`；点整行后仍 `未勾选` 且仍 `移出 2 件`；取消两行→`移出 0 件`+禁用+`至少留一件`；**全选后仅 piece-1/2 已勾、piece-0 未勾、A/B chips 未勾、`移出 2 件`；有可操作项时全选按钮 `isEnabled == true`，可操作项全选后文案「取消全选」**；点 A：row0 `已勾选`、`移出 3 件`、`similar-badge-seed_black_coat_a`+提示条；**P4-R3**：点「取消全选」→ `移出 1 件`、row0/A 仍已勾、row1/2 未勾、文案回「全选」；再点「全选」→ `移出 3 件`、row0/A 保留且 row1/2 恢复已勾、文案「取消全选」；改选 B：B 已勾/A 未勾、仍 `移出 3 件`、`similar-badge-seed_black_coat_b` 出现而 A 的消失；再点回 A；移出 toast `已移出衣橱 · 3 件`、衣橱 2 件、回收站 3 件、**临时文件 `tmp:0`**、最近删除页 3 件 | `photo-delete-confirm`、`select-all-skips-tied`、`cancel-select-all-keeps-explicit-tie`、`photo-delete-three-selected`、`trash-three-items` | 新增；B3 验收 9；**P4-R2 ①④**（并列未决行点整行/全选跳过、必须点具体 chip、改选不增件、成功路径临时文件清理）；本场景黑大衣 A/B 为同色并列（异色低置信见 U14）。**run 50074899355 补充**：与 U14（无可操作项→全选禁用）成对覆盖 P4-R3「有可操作项→全选可操作、只作用可操作项、保留显式选择」与「无可操作项→禁用」两状态 |
| `U7` | `testU7TripSelectedLooks` | 出游自选（`trip-seed`，3 晚，最多算 4 套）：打包得 4 套 → 调整灵感取消 1 套重算 3 套 → 重开：全选超 M 置灰、清空 0 套禁用 → 选 3 套（含零匹配）重算跳过 → 切「冬」清空并重算 | 初始 `极简 · 7 件 / 4 套`；取消 complete_2 后 toast `已按 3 套灵感重算`、`极简 · 6 件 / 3 套`、驼色休闲裤消失、藏青针织衫保留；全选 `已选 5 套 · 最多算 4 套` + `最多选 4 套` + 确定禁用；清空 `至少选一套` + 禁用；含零匹配：toast 含 `已按 2 套灵感重算`+`已跳过`、`极简 · 3 件 / 2 套`；切冬：`极简 · 1 件 / 1 套`、挑选列表只剩冬季 1 套并勾选 | `initial-minimal-stats`、`three-looks-result`、`pick-exceeded`、`pick-empty`、`winter-pick` | 新增；B5 |
| `U8` | `testU8TripTendenciesAndThemeColor` | 三个倾向 + 主题色（`trip-seed`）：极简/多面/主题色精确件数套数；切主题色未选色禁用；色系行只列衣橱实际色系；军绿色 themeEmpty；藏青色有匹配；空衣橱主题色置灰 | `极简 · 7 件 / 4 套`、`多面 · 7 件 / 4 套`（多面 ≥ 极简）；未选色：`trip-theme-hint=选一个色系后重算` 且 `打包` 禁用；色系按钮恰为 `黑色/白色系/棕驼系/藏青色/蓝色系/军绿色`（显示名一致），无 `深灰色/浅灰色/米卡其系/酒红色`；军绿：`trip-theme-empty=本季灵感里没有军绿色，换个色系或选极简`、`主题色 · 军绿色 · 0 件 / 0 套`；藏青：`主题色 · 藏青色 · 3 件 / 2 套`；空衣橱：`trip-tendency-theme` 禁用、`极简 · 0 件 / 0 套` + `本季暂无可搭灵感` | `minimal-stats`、`versatile-stats`、`theme-needs-color`、`theme-empty`、`theme-navy` | 新增；B6。**自定义色展示/`custom:` 原值** 未在 `trip-seed` 里出现（6.5 种子无自定义色单品，未改 `AcceptanceFixture`），由 `TripTendencyTests` 覆盖；如需界面覆盖需在种子加 1 件自定义色单品 |
| `U9` | `testU9ZoomSingleTapDismiss` | 放大单击关闭（灵感表单 `draft-photo-0`）：中心单击关闭；四角各一次均关闭；双击只复位不关闭；复位后单击关闭；缩放后单击关闭；捏合+拖动不误关；左上角「关闭大图」仍可用 | 每次 `zoom-image` 值 `1200x1600@1.00`；单击（中心/四角/缩放后）后元素消失；双击后仍在且回到 `@1.00`；捏合/拖动后元素仍在；左上角关闭后消失 | `tap-center`、`tap-corner-*`、`double-tap-reset`、`zoomed-and-dragged-still-open`、`close-top-left` | 新增；B7 · `zoom-dismiss-tap` 热区在 PreviewZoomPhoto 的 ZStack 上 |
| `U10` | `testU10AISwitchesInSettings` | 验收模式进设置页：默认查看开/改动关；三个提示文案可见；切换改动开（查看不变）、关查看（改动不变）、恢复查看；关设置页再打开值仍在 | `ai-read-toggle=1`、`ai-write-toggle=0`；`AI 助手`、三段提示文案存在；切换后值即时变化且互不影响；重开设置页 `ai-write-toggle=1`、`ai-read-toggle=1` | `ai-defaults`、`ai-write-on`、`ai-read-off`、`ai-reopened-persisted` | 新增；**依赖 P2 合入** SettingsView 的 AI 助手区块与 `ai-read-toggle`/`ai-write-toggle`（P2 分支已实现，尚未合入基线）。**跨进程重启持久化**：验收模式是内存库（`LocalStore.inMemory`），重开 App 会重置，故不在 UI 断言；按 B4 验收 5 / 6.2 由 P2 的 `AISwitchPersistenceTests` 覆盖 |
| `U11` | `testU11ManualDraftReadback` | **追加（手填稿回读：季节、槽位及去向）**：灵感页 `failure` → 放弃识别 → 手动灵感表单填 季节=冬、槽位=外层/夹克/常规/白色 → 开一图多件（`failure` 场景 `recognizeMulti` 默认 2 件成功，去向变衣橱）→ 关一图多件（快照还原）→ 回读 → 保存 → 切冬回读 | 放弃后 `ingest-destination=存进灵感库`；手填后槽位标题 `draft-0-白色夹克`；开一图多件后 `存进衣橱`/`放进衣橱`、`crop-canvas` 出现；关一图多件后 `存进灵感库`/`存为灵感`、季节 `冬` 仍选中、槽位 `draft-0-白色夹克` 仍在、款式=夹克/版型=常规/色名=白色/外层选中；保存 toast `已存为灵感`、切冬后 `look-card` 1 张且 `1 缺失`、详情季节=冬 + 槽位 `白色夹克` + `缺失`；衣橱仍 0 件；临时文件清空 | `sheet-destination`、`manual-destination`、`manual-to-multi`、`readback-slot`、`library-winter-look`、`detail-readback` | 追加；依赖 P3 复审 ① 快照还原（`04bae61` 已合入主线，不需新依赖）；证明手填季节/槽位/去向在「开→关」往返后原样回读；同场景纯逻辑另有 P3 r2 单测 `testManualBlankDraftRoundTripKeepsSeasonAndSlots` |
| `U12` | `testU12SplitReopenReRecognizesAndKeepsEdits` | **追加（关拆分再开重新识别：拆分失败后关再开可重试、手填内容保留）**：灵感页 `split-retry`（`recognizeMulti` 首次失败、二次成功）；手填 季节=冬、外层槽位改 大衣/修身 → 开一图多件首次失败（空白默认框、保存禁用）→ 关一图多件（还原灵感稿）→ 再开一图多件应**重新识别**成功 2 件 → 保存 2 件进衣橱 | 首次失败：`识别失败，请手动调整裁切框`、`crop-center` 存在、保存禁用；关掉后：`存进灵感库`/`存为灵感`、季节 `冬` 仍选中、槽位 `draft-0-藏青色大衣` 仍在、版型=修身/款式=大衣；**再开后**：`存进衣橱`、失败文案消失、`crop-picker` 出现且可切 2 件（`藏青色夹克`/`牛仔蓝牛仔裤`）、保存可用；保存 toast `已放进衣橱 · 2 件`、衣橱 2 卡（夹克 1 / 牛仔裤 1）、临时文件清空、灵感库仍空、回收站 0 | `split-retry-failed`、`edits-preserved-after-split-fail`、`reopened-recognized`、`reopened-wardrobe-two` | 追加；**依赖 P3 r2（`af357ed`，未合入主线）**：`SplitWorkspace`/`IngestFlowRules.toggleSplit` 对拆分失败过的 `multi` 快照 `invalidate`，关掉后再开必须重新识别；未合入前旧实现会还原空白失败快照，U12 前段（手填保留/去向/还原）照跑并断言，后段观察到旧行为（保存仍禁用）时附诊断并 `XCTSkip`（跳过不算通过）；合入后自动全量断言（缺口见下节） |
| `U13` | `testU13SecondPieceSaveFailureThenRetry` | **追加（第二件写入失败后重试：落盘中途失败 / 插库失败 → 保留草稿 → 重试）**：衣橱页 `multi` 3 件；分别以 `stage`（第二件落盘中途失败）与 `insert`（第二件插库失败）各跑一遍：保存失败 → 弹层不关/草稿保留/去向不变/出现「重试」→ 点「重试」→ 3 件入衣橱 | 失败态：`ingest-close` 仍在、`crop-picker` 仍在、`ingest-destination=存进衣橱`、`重试` 可点；重试后：toast `已放进衣橱 · 3 件`、`assertCards(3)`、针织衫/休闲裤/围巾各恰好 1 件（无重复）、`closet-trash-entry=0`（失败半批不回滚进回收站）、临时文件 `tmp:0`、灵感库仍空 | `save-failed-stage`、`save-failed-insert`、`retry-wardrobe-stage`、`retry-wardrobe-insert` | 追加；**依赖 P3 r2（`af357ed`，`feat/v23-ingest-r2`，未合入主线）+ UI 失败注入钩子**：核心事务回滚/重试/无重复行与文件已由 P3 r2 的 `DestinationTests`（`testCaptureServiceStageFailureRollsBackThenRetry`、`testCaptureServiceInsertFailureRollsBackThenRetry`、`testIngestSaveIsAtomicAcrossDraftsAndKeepsDraft`、`testRollbackKeepsPreExistingRowsAndFiles`）与 `scripts/p3-harness` 覆盖；P3 的 `CaptureService.FaultInjection` 目前只是单测入参、无 UI 环境变量入口，钩子未提供时 U13 观察到保存直接成功 → `XCTSkip` 并写明缺口（不算通过，不误报产品红）。UI 侧负责表单保留草稿 +「重试」入口 + 件数/去向/无重复卡/回滚不进回收站/临时文件清零 |
| `U14` | `testU14LowConfidencePhotoDeleteAndMultiSelectRetention` | **P4-R2 对接（①⑥⑤④）**：`trash-seed` 多选 2 件（黑大衣+酒红针织衫）→ 进最近删除再返回 → 拍合照入口（`trash-seed` 自动识别 2 件：夹克/牛仔裤，与种子黑大衣 A/B、驼色裤均为**异色低置信**）→ 取消确认清单 → 离开多选 | 进最近删除再返回：`2 件` 仍显示、`删除所选单品` 仍在、头部`取消`而非`多选`；拍合照 2 行：`piece-0/1` 均 `未勾选`、`delete-confirm-low-confidence-piece-0/1` 存在、文案 `并列异色候选，请确认后点选`/`异色候选，请确认后点选`、chips 共 3（黑大衣 A/B + 驼色裤）均未勾、`移出 0 件`+禁用+`至少留一件`；点两行整行仍 0 件；**P4-R3**：无任何可操作项时 `delete-confirm-select-all` **存在、文案「全选」、`isEnabled == false`（不 tap）**，两行与 chips 仍未勾；点 A chip→row0 `已勾选`、`移出 1 件`、`similar-badge-seed_black_coat_a`+提示条；点驼色裤 chip→row1 `已勾选`、`移出 2 件`，且显式 chip 不算可操作项、全选仍禁用、两行仍已勾；取消后回衣橱仍 `2 件`+`删除所选单品`、卡片仍在、`closet-trash-entry=2`；离开多选后 `多选` 出现且临时文件 `tmp:0` | `multiselect-kept-after-trash`、`low-confidence-defaults-unchecked`、`select-all-disabled-no-actionable`、`low-confidence-chips-selected`、`photo-cancel-temps-clean` | **P4-R2 新增；无新依赖（`b82a60c`/`41f946f` 已在主线）**。`trash-seed` 经 `PhotoDeleteFlow` 验收自动识别默认 2 件（夹克/牛仔裤），与 5 件种子形成异色低置信：夹克→黑大衣 A/B 并列异色；牛仔裤→驼色裤单候选异色；同时覆盖取消拍合照/进入最近删除保留多选与临时文件清理。**run 50074899355 修复**：P4 第 3 轮起全选只作用可操作项、无任何可操作项时禁用；U14 原「tap 全选」改为断言 `delete-confirm-select-all` 存在且 `isEnabled == false`（「全选跳过未决」语义由 `PhotoDeleteMatcherTests.testSelectAllDisabledAndNoOpWhenNoActionableRows` 与 U6 混合可操作项场景共同锁定） |
| `U15` | `testU15PhotoDeleteRetryNoCandidateAndFallbackToMultiSelect` | **P4-R2 对接（④⑤）**：衣橱为空（`split-retry`：`recognizeMulti` 首次失败、二次成功）——[A] 拍合照首次失败 → `重新识别`（复用临时三档）→ 2 行无候选 → 取消 → 切 tab 核对临时文件；[B] 重开后再次失败 → `返回多选` → 回衣橱进入多选态 → 离开多选 → 临时文件清零 | [A] `photo-delete-failure=识别失败`、`photo-delete-retry`/`photo-delete-fallback` 存在；重试后 2 行：`delete-confirm-missing-piece-0/1` 存在（衣橱里没找到这件）、chips 0、两行 `未勾选`、`移出 0 件`+禁用+`至少留一件`；取消回衣橱（`暂无单品`、灵感库仍空）、切 tab 后 `tmp:0`；[B] 失败页 → 点 `photo-delete-fallback` → 衣橱进入多选态（头部`取消`、无`多选`、`暂无单品`、`closet-photo-delete` 仍在）；离开多选后 `多选` 重现且 `tmp:0` | `photo-recognize-failed`、`no-candidate-rows`、`photo-retry-cancel-clean`、`photo-fallback-source-failed`、`photo-fallback-temps-clean` | **P4-R2 新增；无新依赖（`41f946f` 已在主线）**。覆盖 ④ 重试复用/取消清理无残留（若重试重复落临时档或裁切临时图泄漏，`tmp:0` 会失败）、无候选行（`衣橱里没找到这件`、不可勾选、0 件禁用）、⑤ 失败「返回多选」；相机/相册权限区分由 P4 `PhotoDeleteFlowTests` 单测覆盖（验收模式拍合照自动开始、源页不可达，见下节 gap） |

### 追加场景详细步骤与断言（U11–U13，总监 msg_33804d5418c0）

**U11 手填稿回读（季节槽位及去向）** — 无新依赖（P3 复审 ① 快照还原已随 `04bae61` 合入主线）
1. 灵感页 `failure` 启动 → 加号选「测试图片 1」→ 识别失败弹框「重新识别 / 放弃识别」→ 点`放弃识别` → 进入手动灵感表单（`draft-0-blank-slot`，`ingest-destination=存进灵感库`）。
2. 手填：季节点`冬`（选中态）；展开空白槽位，填 外层 / 夹克 / 常规 / 白色（保存可用，槽位标题变为`白色夹克`）。
3. 点一图多件开关→确认`一图多件`：`failure` 场景 `recognizeMulti` 走默认 2 件成功 → `ingest-destination=存进衣橱`、`放进衣橱`、`crop-canvas` 出现、toast `将存进衣橱`。
4. 关一图多件（确认`关闭`）：**回读** `ingest-destination=存进灵感库`、`存为灵感`、季节`冬`仍选中、槽位`draft-0-白色夹克`仍在；展开回读 款式=夹克 / 版型=常规 / 色名=白色 / 外层选中（快照还原，不重新识别）。
5. 保存：toast `已存为灵感`；库当前春秋无卡，切`冬`→ `look-card` 1 张且 `1 缺失`；进详情：季节`冬`选中、槽位`白色夹克`、标签`缺失`；返回切衣橱仍`暂无单品`；临时文件 `tmp:0`。
- 覆盖要求：手填季节、槽位（层/款式/版型/颜色）与保存去向在「灵感表单 ↔ 一图多件」往返后原样回读并持久化到灵感库，不串到衣橱。

**U12 关拆分再开重新识别（拆分失败后关再开可重试、手填内容保留）** — 后段依赖 P3 r2（`af357ed`，未合入主线）；前段在 `04bae61` 已可跑
1. 灵感页 `split-retry` 启动 → 选「测试图片 1」→ `recognizeLook` 成功 2 槽位。
2. 手填：季节`冬`；展开外层槽位改 款式=`大衣`、版型=`修身`（槽位标题变为`藏青色大衣`）。
3. 开一图多件：`recognizeMulti` **首次失败** → `识别失败，请手动调整裁切框`、`crop-center` 空白默认框、保存禁用。
4. 关一图多件（确认`关闭`）：还原灵感稿（不重新识别）→ `存进灵感库`/`存为灵感`、季节`冬`仍选中、`draft-0-藏青色大衣`仍在、款式=大衣/版型=修身。
5. **再开一图多件**：失败过的 `multi` 脏缓存必须作废 → **重新识别**（第二次 `recognizeMulti` 成功 2 件）→ `存进衣橱`、失败文案消失、`crop-picker` 可切`藏青色夹克`/`牛仔蓝牛仔裤`、保存可用。
6. 保存 2 件：toast `已放进衣橱 · 2 件`；衣橱 2 卡（夹克 1 / 牛仔裤 1）；灵感库仍空；回收站 0；临时文件清空。
- 依赖缺口：主线当前（`d4ed845` 快照还原）在步骤 5 会还原步骤 3 的空白失败快照（不重新识别、保存仍禁用）；此时 U12 在完成步骤 1–4 全部断言后附诊断并 `XCTSkip`（跳过不算通过，日志/附件写明缺口）。P3 r2（`af357ed`，`feat/v23-ingest-r2`，**已提交、未合入主线**）的 `SplitWorkspace` + `IngestFlowRules.toggleSplit` 在关掉拆分时对 `multiRecognitionFailed` 作废 `multi` 脏快照（单测 `testSplitRecognitionFailureInvalidatesCacheSoReopenRetries`），合入后步骤 5–6 自动全量断言。

**U13 第二件写入失败后重试（落盘中途失败 / 插库失败）** — 依赖 P3 r2（`af357ed`，未合入主线）+ UI 失败注入钩子
1. 启动参数：场景 `multi`（衣橱 3 件一图多件：酒红针织衫/驼色休闲裤/酒红围巾）+ 环境变量 `OOTD_ACCEPTANCE_SAVE_FAIL_KIND`（`stage` / `insert` 各跑一遍）、`OOTD_ACCEPTANCE_SAVE_FAIL_AT=1`。
2. 衣橱页点加号选「测试图片 1」→ 3 件一图多件编辑；`ingest-destination=存进衣橱`；点保存。
3. **第二件（下标 1）写入失败**：`stage`=先写部分临时档再抛错并清掉临时档（落盘中途失败）；`insert`=插库失败；系统层失败 → 整批回滚（删本批已插入行与已落盘媒体，一件不留）；弹层不关闭、草稿保留（`crop-picker` 仍在）、去向不变、出现`重试`按钮；库/文件无半批残留（回收站 0）。
4. 点`重试`（界面上的「重试」按钮，重新执行保存）：3 件全部入库 → toast `已放进衣橱 · 3 件`、衣橱恰 3 卡、每款恰好 1 件（无重复行）、回收站仍 0、临时文件 `tmp:0`、灵感库仍空。
- 失败注入钩子约定（供 P3 r2 / 协调后续暴露，仅 `DEBUG && simulator` 且验收模式生效）：
  - `OOTD_ACCEPTANCE_SAVE_FAIL_KIND=stage|insert`：`stage` 在第 `at` 件落盘中途失败（已写临时档须清掉）；`insert` 在第 `at` 件插库时失败；
  - `OOTD_ACCEPTANCE_SAVE_FAIL_AT=<index>`：0 起件下标（默认 1 = 第二件）；
  - 仅本次启动**第一次**保存生效；失败后的重试必须成功。
- 缺口与归属：P3 r2（`af357ed`）已实现 `CaptureTransaction` + `CaptureService.FaultInjection`（仅作为 `saveItem/saveLook/savePieces` 的**单测入参**）与「系统层失败整批回滚+保稿」；**但未提供 UI 环境变量入口**，故钩子未提供时 U13 观察到「点保存直接成功」→ `XCTSkip`（日志/附件写明缺口，不算通过）。事务回滚/重试/无重复行与文件由 P3 r2 `DestinationTests`（`testCaptureServiceStageFailureRollsBackThenRetry`、`testCaptureServiceInsertFailureRollsBackThenRetry`、`testIngestSaveIsAtomicAcrossDraftsAndKeepsDraft`、`testRollbackKeepsPreExistingRowsAndFiles`）+ `scripts/p3-harness` 覆盖（P3 范围）；UI 侧 U13 负责表单保留草稿 +「重试」入口 + 件数/去向/无重复卡/回滚不进回收站/临时文件清零。**文件级无重复/无孤图无法从 XCUITest 直接计数**，以卡片无重复 + 回收站 0 + `tmp:0` 间接核对，文件级由 P3 单测/harness 断言。若 P3 把 `FaultInjection` 以 `OOTD_ACCEPTANCE_SAVE_FAIL_KIND/AT` 暴露（建议在 `Ingest.capture` 取 `CaptureService` 时按环境变量传 `FaultInjection(step:index:)`，仅本次启动首次保存生效），U13 无需改动即可全量执行。

### P4 第 2 轮对接点覆盖（`b82a60c` 已并入主线 `41f946f`；coordinator msg_8b069ae09368）

> P4-R2 报告对 P7 的对接点：① 并列/异色未决行只能明确点选（点整行/全选跳过）；② 提交按实际移出件数、件数不等提示复核、读失败抛错；③ `purgeExpiredTrashIfNeeded` 总 reload、TrashView `.task + .onChange(revision)`、角标读失败「最近删除 未知」、跨到期 notFound 刷新；④ 裁剪/原稿临时文件清理（重试复用、取消/成功无残留）；⑤ 失败「返回多选」+ 取消/进入最近删除保留多选 + 无相机/拒权区分；⑥ TrashView 原图优先 + 同色优先/异色低置信不默认勾选。

| 点 | 内容 | 界面验收覆盖 | 单测/专项覆盖（P4/P1，已合入主线） | 本机 UI 不可直接触发项与原因 |
| --- | --- | --- | --- | --- |
| ① | 并列候选行 chips 默认不勾；点整行/「全选」跳过未决，必须点具体 chip；改选不增件 | **U6**（`multi-delete` 同色并列 A/B：初始未勾 → 点整行仍 2 件未勾 → 取消两行→全选只勾 2 件且 A/B 仍不勾 → 点 A→3 件 → 改选 B 仍 3 件且相似高亮切 B → 点回 A）；**U14**（`trash-seed` 异色低置信：并列异色行 + 单候选异色行初始全不勾、点整行/全选仍 0 件、必须点 A/驼色裤 chip） | `PhotoDeleteMatcherTests`（`selectAll`/`toggleRow` 跳过未决、改选/取消、异色低置信）、`DeleteSelectionModel` 纯逻辑 | 异色低置信已由 U14 界面覆盖；`multi-delete` 场景本身无低置信行（3 件均有同色匹配） |
| ② | 提交按**实际移出件数**回调；移出≠勾选时 toast/「请复核」；读失败抛错不假成功 | **U6/U4/D10/U14** 正常路径断言 toast 用实际件数（`已移出衣橱 · 2/3 件`），U6/U14 校验按钮 `移出 N 件` 随勾选数变化 | `PhotoDeleteStoreTests`（实际计数/缺失 id/`A/B` 状态变化/读失败抛 `.storage`/Catalog 实际计数）、`PhotoDeleteMatcherTests.testSubmitOutcomeUsesActualRemovedCountAndPromptsReviewOnMismatch`、`PhotoDeleteStoreTests.testABConfirmThenBMovedBeforeSubmitReturnsOneAndPromptsReview` | **件数不等/读失败**在界面层不可触发：需在确认清单打开期间把已勾单品从别处移走或注入 `LocalStore.itemFetchFailureForTesting`（`AcceptanceFixture`/业务代码 P3/P4 范围，本轮未改）；由 P4 单测覆盖并在此登记 |
| ③ | `Catalog.purgeExpiredTrashIfNeeded` 零清理也 reload；TrashView `.task + .onChange(revision)` 刷新；角标读失败「最近删除 未知」；跨到期 notFound 刷新列表与角标 | **U5**（找回后返回衣橱角标 `2 → 1`；彻底删除后空态与角标 `→ 0`；列表在找回/彻删后自动收缩，依赖 `.onChange(revision)` 刷新）；**U14**（进入最近删除再返回不丢多选，角标仍 2） | `PhotoDeleteStoreTests.testCatalogTrashFailuresRefreshRevisionAndZeroCleanupStillRefreshes`（零清理 revision、跨到期 `restoreTrashItem`/`purgeTrashItem` notFound 刷新、读失败重试）、`PhotoDeleteMatcherTests.testTrashBadgeShowsUnknownOnReadFailureInsteadOfZero`、`TrashTests` | **读失败/跨到期**界面不可触发：`trash-seed` 固定为剩 3/20 天且无回收站读失败注入；`TrashBadge.unknown`（`最近删除 未知`）与 `TrashView` 错误态（`trash-error`/`trash-retry`）由 P4 单测覆盖；`08-trash` 截图宿主方式已核对不受 `.task/.onChange` 改动影响 |
| ④ | 拍合照临时文件账本：重试复用 prepared、重新 prepare 清旧图、裁切临时文件读完即删、取消/成功/失败退出无残留 | **U6**（成功移出 3 件后 `tmp:0`）；**U14**（取消确认清单后离开多选 `tmp:0`，覆盖原稿三档 + 裁切临时图）；**U15[A]**（失败→重新识别→取消，`tmp:0`；若重试重复落临时档或裁切图泄漏则 `tmp>0` 失败） | `PhotoDeleteFlowTests`（`testRetryTwiceThenCancelLeavesNoOrphans`、`testSuccessCleansPreparedAndCropTempsLeavesNoOrphans`、`testNewPrepareDiscardsPreviousPreparedFiles`、`testCameraImagePrepareAndCancelCleansTemps`） | 成功/取消/失败重试路径已由 UI 覆盖；`重新 prepare`/拍照 `UIImage` 来源在验收模式不可直达（拍合照自动开始），由 P4 单测覆盖 |
| ⑤ | 两入口（最近删除/拍合照）保留多选与已选；识别失败「返回多选」；确认清单取消保留多选；无相机 vs 拒权区分 | **U14**（多选 2 件→进最近删除再返回：`2 件`/`删除所选单品`/头部`取消`；→拍合照→取消确认清单：仍 `2 件`+卡片仍在+回收站 2）；**U15[B]**（失败页点 `photo-delete-fallback`「返回多选」→衣橱进入多选态、头部`取消`、无`多选`） | `PhotoDeleteFlowTests`（`PhotoDeleteCameraGate`：无相机不请求权限且文案专属、拒权/取消文案不同、允许进入相机）；`PhotoDeleteMatcherTests` 多选入口全选/取消全选语义 | **无相机/拒权**在验收模式不可达：`PhotoDeleteFlow` 在验收模式自动开始（源页不出现），且模拟器无相机；由 `PhotoDeleteFlowTests` 覆盖并在此登记；「返回多选」保留既有已选在本轮 U15 为空选（`split-retry` 无种子）；保留已选由 U14 的取消路径覆盖 |
| ⑥ | TrashView 卡片原图优先 `originalImagePath`；同色优先/异色低置信不默认勾选 | **U5**（`trash-photo-*-loaded` 卡片图加载成功；种子三档同图，无法从像素区分原图/预览）；**U14**（异色低置信不默认勾选、可明确点选） | `PhotoDeleteMatcherTests`（同色 60 优先、异色低置信、跨色/跨层、`delete_01` 种子对拍）、`PhotoDeleteStoreTests`（共享媒体彻删保护） | 原图/预览档区分为 240×320 同图种子（6.5 种子固定），UI 仅能验证卡片图加载；原图优先由代码路径与 P4 报告/单测核对 |

另：P4-R2 报告 §4.2 建议新增「并列点整行/点全选」断言——已加入 **U6**（同色并列）与 **U14**（异色低置信）；§4.5「返回多选」与 §4.3 异色低置信 UI 表现——已加入 **U15[B]** 与 **U14**。

### 8 屏真图（`ScreenshotTests.testEightScreens`，1170×2532）

| 屏 | 宿主 | 数据 | 断言 |
| --- | --- | --- | --- |
| `01-looks` | `Album` | 8 套春秋灵感 | `Album` 根视图整屏渲染；尺寸/内容方差/文件大小 |
| `02-look-detail` | `Album`（路由 `look01`） | 灵感详情 | 同上 |
| `03-wardrobe-all` | `Album` | 13 件衣橱 + 多选 2 件 | 多选态与底部操作栏在渲染前成立 |
| `04-wardrobe-trip-result` | `Album`（衣橱→出游） | 3 晚极简出游结果 | 匹配灵感/打包单品非空、`tendency == .minimal`（倾向行）、衣橱色系非空（主题色色系行）；含「调整灵感」 |
| `05-wardrobe-needs` | `Album`（衣橱→添置） | 添置扫描结果 | 渲染非空白 |
| `06-wardrobe-declutter` | `Album`（衣橱→断舍离） | 断舍离结果（20 天前入库） | 渲染非空白 |
| `07-settings-ai` | 直接宿主 `SettingsView` | 内存库 `Catalog`（默认设置） | AI 默认值：查看开、改动关；整屏渲染。**AI 助手区块随 P2 合入 SettingsView 后出现在真图中**（P2 未合入时该屏只含识图/备份/版本） |
| `08-trash` | `NavigationStack { TrashView }` | 2 件软删种子（剩 3 天 / 20 天各 1） | 回收站 2 件且剩余天数 `[3, 20]`；整屏渲染 |

工作流 `ios-ipa.yml` 在单测后新增「校验 8 屏真图断言」：恰为 01–08 这 8 个 PNG、均为 PNG、尺寸 1170×2532、体积 > 40000 字节（`07-settings-ai` 为纯文字/控件页，按 20000 字节兜底），再上传 `ootd-v23-sim-shots`。

## 验收夹具与场景（规格 6.5，`AcceptanceFixture.swift`）

- 场景与选图前缀：`look`/`retry`/`slow` → `insp_`；`split`/`split-retry`/`multi`/`multi-delete` → `group_`；`border` → `border_01.jpg`；其余 → `item_`；缺目录/缺锁图报错（不再静默回退条纹图）。
- 验收模式的内存库按场景放种子：`multi`（无种子，锁 `group_01.jpg`）、`multi-delete`（衣橱 5 件：黑大衣 A/B、酒红上装、驼色下装、白衬衫；锁 `group_02.jpg`）、`trash-seed`（同上 + 灵感 2 套 + 回收站 2 件：毛衣剩 3 天、西裤剩 20 天）、`trip-seed`（出游固定衣橱 9 件 + 灵感 5 套春秋 + 1 套冬，含齐全/缺件/零匹配/手动指定）、`border`（去边夹具）。
- 场景用途：`failure` → S1A（灵感页）、U2（衣橱页）、U11（手填稿回读）；`retry` → S1B/S5A；`slow` → D06；`split-retry` → S1C、U12、U15（拍合照：首次识别失败→重新识别/返回多选，衣橱为空→无候选行）；`multi` → U3、U13；`multi-delete` → U6（拍合照 3 件同色/并列）；`trash-seed` → U4/U5/U14/D10（U14 拍合照自动识别默认 2 件→异色低置信）；`trip-seed` → U7/U8；`border` → U2。
- 验收模式拍合照 `PhotoDeleteFlow` 固定读 `group_02.jpg`，识别结果取 `FixtureVision` 当前 scenario 的 `recognizeMulti`：`multi-delete`→3 件（同色匹配，U6）；其余场景（如 `trash-seed`、`split-retry`）→默认 2 件（夹克+牛仔裤）或 `split-retry` 首次 nil 后 2 件；衣橱为空（`split-retry`）时行内显示 `衣橱里没找到这件` 且不可勾选（U15）。
- 验收模式 `SettingsView` 也挂载（`OOTDApp.swift` 去掉 `AcceptanceFixture.scenario == nil` 门），供 U10 与 07 屏。
- `border_01.jpg`（1170×2532，上下 60px + 左右 24px 纯黑，内容 `insp_05` 缩放到 1122×2412；裁后期望 1122×2412）与 15 张夹具清单见 `ios/OOTDUITests/Fixtures/README.md`。

## 截图预算与证据

- 每条用例步骤截图预算 **5 张**（`capture`，同 label 去重）；关键证据（失败弹框、风格建议、列表刷新、末槽删除、相似款展开、去边预览、手填回读、拆分失败/重开、保存失败/重试等）走 `captureEvidence`，不计入 5 张预算。
- 失败诊断截图（`forceCapture`）不受预算限制；`captureInteractionFailure` 同时把元素与可访问性树打到 stdout 并附 `.txt`/`.txt` 附件，便于从日志定位。
- U1/U2 的连线 2.5s 消失断言窗口内**不截图**（截图耗时会影响计时）；证据截图取自入库 sheet 顶文案、去边预览与结果页。
- `ios/scripts/export-acceptance-shots.py` 导出所有符合 `<路径>-<三位序号>-<标签>` 的 PNG 附件，路径和标签使用英文字母、数字和连字符。S、D、U 及 BatchMoreAnchor、RetryAnchor 等沿用 `<路径>/<三位序号>-<标签>.png`。两条混合导入用例写入 `BatchImport/<用例名>/`，避免同名覆盖。没有命名截图时导出失败。可用 `--self-test` 自检。

## V2.3 验收失败修复（CI run 50074899355 / 快照 3b63975；分支 `fix/v23-acceptance-4`）

本轮只修 4 个失败用例（其余 31 通过），不改 P2 AppStore 语义、不改 P1/P3/P4/P7 既有契约与守卫：

- **U1/U2（`add-photos-line` 缺失）— 实现 bug**：原实现把 `book.flashAddingDestination()` 挂在系统 `Menu` 的 `.simultaneousGesture(TapGesture())` 上；对 3b63975 的 XCUITest 录屏逐帧核对（U1 点加号后 0.3–0.8s 底栏无指向短线、加号下箭头仍为 45% 灰、无连线/高亮；U2 衣橱页同样无高亮）证明 iOS 18.5 上 `Menu` 吞掉该手势，`addingDestination` 从未置位。改为 `Button` 显式 `flashAddingDestination()` + popover 来源面板（iOS 上强制 `.popover` 形态，贴在加号上方，底栏与连线保持可见；选来源后等面板收起再呈现入库 sheet / 相册 / 相机）；`AddingLine` 加透明占位保证 `add-photos-line`（含 `highlight` 降级）无障碍元素稳定存在。连线是生产 UI/无障碍实现（不是测试后门）：真画线 `Path` 0.5pt 墨色 + `BottomTab` 短横线/全墨高亮；缺锚点/减少动态效果报 `highlight`；`add-photos-line`/label（将存入灵感库|将存入衣橱）/value（line|highlight）常开暴露给辅助功能。出现/停留时限由 `IngestFlowRules`（2s；0.3s/2.5s 口径）+ 单测 `testAddPhotosLineStateReportsLineOnlyWhenDrawn`/`testFlashAddingDestinationFollowsPageAndExpires` + `scripts/p3-harness` check 17/18 锁定。U1/U2 断言与 2.5s 窗口**不放宽**。
- **U14/U6（`delete-confirm-select-all` 两状态对齐 P4-R3）**：`DeleteSelectionModel.hasActionableRows` / `toggleAll` 与 `DeleteConfirmSheet` 的 `.disabled(!selection.hasActionableRows || busy)` 已是第 3 轮语义（全选只作用可操作项；保留显式选择；无任何可操作项时禁用）。**无可选项**：`trash-seed` 拍合照两行均为异色低置信未决（`defaultSelection == nil`）→ U14 改为断言 `delete-confirm-select-all` 存在、文案「全选」、`isEnabled == false`、0 件不变，并在显式点 A/驼色裤 chip 后再次断言全选仍禁用且显式选择保留；不 tap 禁用按钮、不改实现。**有可选项**：U6（`multi-delete`：1 行并列未决 + 2 行可操作）补断言全选 `isEnabled == true`、可操作项全选后文案「取消全选」、点 A 显式选择后「取消全选」只清可操作项（剩 A=1 件、A 保留）→ 再「全选」恢复 3 件且仍保留 A。
- **S5C（确认「一图多件」后主线程 busy 90s）**：阶段定位（日志 `ci-50074899355.log:6567-6579` + 录屏逐帧）：`t=38.66` 点确认→`t≈38.9–39.35` 弹层 dismiss 动画正常渲染→`t≈39.35–39.40` 起画面停在旧 quick 表单、`t=40–129s` 完全静止；测试首个 post-tap 查询（`value(toggle,"1")` 内 `isPlacedAndHittable`，日志 `:6577` 行 1866）即 30s busy ×3；测试从未走到拖框/放大/保存，故 busy 发生在「确认弹层收起 → `Ingest.toggleSplit()` 同步段 / 随后的视图更新」窗口，不是裁切/保存/放大阶段，也不是 XCUITest 偶发超时。根因两层：① 弹层 dismiss 未完成时立即改 `ingest.mode` + `titleVisibility`（依赖 mode）并整段替换已滚动 ScrollView 内容为含 `GeometryReader` 的 `MultiCropEditorView`（同路径 D05 未先取消弹层/未滚动则通过）；② `Ingest.toggleSplit()` 到首个 `await`（`recognizeMulti`）之间的同步段含主线程 `ImagePipeline.downsampledJPEG` 解码/编码，且其后 SwiftUI 可能先渲染「multi 但 image/drafts 仍旧」的中间视图；更普遍的主线程重活还有 `prepare` 三档/去边/写盘与多件保存逐件重复解码+裁切+三档编码（`CaptureService`）。修法：① `requestSplitToggle` 等 `confirmation` 归零+余量再 `toggleSplit`；`titleVisibility` 不再随 mode 变化；`ScrollView.id(ingest.mode)` 形态切换重建回顶；`startMulti`/`applyRecognition("multi")` 把 mode/drafts/image **一次性提交**（识别结果与预览图就绪后再切，不渲染 multi 无图中间态）；② 重活移出主线程：`ImagePipeline.prepareAsync/cropAsync/downsampledJPEGAsync/cropBatch`（一次解码批量裁切）、`CaptureService.preCropPieces` 预裁切 + 原同步事务、`PhotoDeleteFlow` 同步/异步双入口（同步保留给单测）。
- **本机验证边界**：无 Xcode/模拟器，已做 `swiftc -parse` 全部改动文件、`scripts/p3-harness` 89 checks / 0 failures、静态对照；4 条 UI 用例仍**需 CI 实跑**确认（尤其 popover 下 `add-photos-line` 在树内可见、选来源后入库 sheet 呈现、S5C 确认后无主线程卡顿与多件保存）。

## 依赖与本地运行

- **P2（尚未合入主线）**：`SettingsView` 的「AI 助手」区块与 `ai-read-toggle` / `ai-write-toggle`（U10）、07 屏真图的 AI 区块、`Info.plist` 版本 2.3.0 与 `ios-ipa.yml` 的版本断言、`AISwitchPersistenceTests`。P2 合入前：U10 与版本断言会红，07 屏真图不含 AI 区块；其余 32 条与 7 屏不受影响。
- **P3 复审修复（`04bae61`，已合入主线）**：页面去向、连线独立降级（`line`/`highlight`）、本机提示条、失败重定义、快照还原保原稿/去向（U1–U3、U11、S1A/S1B/D06、S5C 反切回单件）。U12 的前半（手填保留/还原）已验证；后半需要 P3 r2。
- **P4 第 2 轮（`b82a60c`，已合入主线 `41f946f`）**：并列/异色未决行只可明确点选（U6/U14）、实际件数 toast（U4/U6/D10/U14）、TrashView `.task+.onChange(revision)` 刷新与角标刷新（U5/U14）、拍合照临时文件清理（U6/U14/U15[A]）、取消/进入最近删除保留多选与失败「返回多选」（U14/U15[B]）、无候选行（U15[A]）。**UI 不可直接触发项**（件数不等复核文案、读失败 toast/`最近删除 未知`/`trash-error`+`trash-retry`、跨到期 notFound、无相机/拒权、原图 vs 预览档区分）已在上节「P4 第 2 轮对接点覆盖」逐项登记并对应 P4 单测；实现已核对无标识符冲突，`08-trash` 宿主方式不受刷新机制改动影响。
- **P3 r2（提交 `af357ed`，分支 `feat/v23-ingest-r2`，已提交、未合入主线）**：
  - `SplitWorkspace` + `IngestFlowRules.toggleSplit`（失败过的 `multi` 快照作废 → 关再开重新识别；单测 `testSplitRecognitionFailureInvalidatesCacheSoReopenRetries`）→ **U12 后段依赖**；未合入前 U12 前段（手填保留/去向/还原）照跑、后段 `XCTSkip` 并写明缺口（不算通过，见上）。
  - `CaptureTransaction` 接入 `CaptureService`/`Ingest`（系统层失败整批回滚、保稿可重试；`FaultInjection` 仅单测入参）+ 单测 `testCaptureServiceStageFailureRollsBackThenRetry` / `testCaptureServiceInsertFailureRollsBackThenRetry` / `testIngestSaveIsAtomicAcrossDraftsAndKeepsDraft` → **U13 逻辑依赖**；UI 触发还需环境变量失败注入钩子（`OOTD_ACCEPTANCE_SAVE_FAIL_KIND=stage|insert`、`OOTD_ACCEPTANCE_SAVE_FAIL_AT=1`，仅首次保存生效），未提供前 U13 `XCTSkip` 并写明缺口（跳过不算通过）。
  - 合入注意：`af357ed` 基于 `2bd7369`（早于 P4 第 2 轮 `41f946f` 与 P7/P7a 合并），与主线合并时 `LocalStore.swift`/`AcceptanceFixture.swift` 等可能需解冲突；合入后 U12 自动升级为全量断言，U11/U3/S1A/S1B/D06/S5C 应保持通过（`ingest-close` 禁用改由 `IngestFlowRules.canClose` 统一口径，语义不变）。
- **B8 去边**（`BorderTrimmer` 已合入）：U2。
- 测试启动参数只在 Debug iOS 模拟器有效。每个用例用独立内存数据库、独立临时媒体目录、真实夹具图与确定性 `VisionService`；真机、系统相册及相机权限、真实视觉模型、实拍清晰度、附录 B 真机冒烟以原剧本单独验收。

本地有 Xcode 的情况下，可在 `ios/` 目录执行以下命令。

```bash
xcodegen generate
xcodebuild test -project OOTD.xcodeproj -scheme OOTD -configuration Debug \
  -only-testing:OOTDUITests -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,id=<iPhone UDID>'
```

只跑 8 屏真图：

```bash
xcodebuild test -project OOTD.xcodeproj -scheme OOTD -configuration Debug \
  -only-testing:OOTDTests/ScreenshotTests \
  -destination 'platform=iOS Simulator,id=<iPhone UDID>'
```

## V2.3 第三版返工收尾（7 项补齐；标识与流程变更）

- **衣橱/灵感库表头**：普通态右上角并排「...」更多菜单（`closet-more-menu` / `look-more-menu`，无障碍标签「更多」）与齿轮（`closet-settings-gear` / `look-settings-gear`，标签「设置」）；选态顶部整体替换为「取消」（`closet-select-cancel` / `look-select-cancel`）+ 居中「已选 N 张/件」（N=0 不显示），下方保留大标题与季节/分段栏，更多菜单与齿轮隐藏。
- **衣橱菜单**：原来的顶部 `closet-trash-entry`（最近删除角标）与 `closet-photo-delete`（拍照批量删除文字入口）已删除；「选择」「拍照批量删除」「最近删除」都从「...」菜单进入，「选择」仅在「全部」分段提供且固定进入选择态并清空已选。UI 测试统一用 `openClosetMenu` + `tapClosetMenuItem`（同时兼容 `menuItems` 与 `buttons`）；「最近删除」不再有菜单角标断言，改为实际进入最近删除页核对件数/空态后返回（D10/U4/U5/U6/U13/U14/U15）。
- **灵感库选择态**：选择态底栏只有「删除」（`look-batch-delete`，N=0 禁用），全局 Tab 底栏在 `lookSelecting`（含 N=0）时收起；删除逐条 `try deleteLook`，失败项留在已选中并显示红字「删除失败，请重试」，全部成功才退出选择态。切换季节（`Catalog.choose`）与用户点底栏 Tab（`BottomTab` → `Catalog.selectTab`）复位选择态并清空已选（同时复位衣橱选择态）；不再用 `Album.onChange(of: tab)` 监听复位，程序化改 `tab`（截图/单测预置多选态）不会被清。
- **U14**：改为普通态先经菜单进「最近删除」再返回，再进选态；断言选态表头（取消、已选 2 件、大标题/分段栏、无更多/无齿轮/无最近删除入口）；拍照批量删除改由顶部更多菜单打开；取消确认清单后保留 2 件选中与「删除所选单品」，退出选择后更多菜单回来且含「选择」，再从菜单进最近删除核对仍 2 件并核对 `tmp:0`。
- **U15[B]**：失败「返回多选」进入选态（0 选中）后断言取消存在、大标题/分段栏仍在、不显示「已选 0 件」、更多菜单/齿轮隐藏；取消退出后更多菜单回来且打开可见「选择」，再核对 `tmp:0`。
- **U10**：不再断言三段旧文案；改为断言它们不存在（含底部灰字），点 `ai-read-help` / `ai-write-help`（无障碍标签「说明」）依次出现定稿说明且同时只展开一个，再点问号收起，点说明文字不收起，点说明外区域收起；开关默认值/切换/重开持久断言保留。
- **M8**：灵感页不再运行本机多件平铺提示判断（`Ingest` 去掉 `detectSplitHint` / `scheduleSplitHint`，`waitForSplitHint()` 保留为 no-op）；`DestinationTests` 失配用例改为 `testLookPageNoLongerRunsLocalSplitHintWithoutVision` / `testLookPageNoLongerRunsLocalSplitHintAfterAbandon`（断言 `splitHint == false` 且检测器调用次数 0）。
- **N2**：衣橱单品 `startItems` 在 `recognizeSingle` 返回 nil 或取图失败时保留空白 Draft（enabled、可手填保存），不标失败、不计数、不弹窗；批量灵感 `startLook` 恢复逐张失败标记/计数与全失败 `markFailure`、部分失败 notice「部分图片识别失败」。

## 91ed182 快照 CI 修复（run 50638488490；1 单测 + 12 UI 用例）

- **ScreenshotTests.testEightScreens（03 屏多选态）**：把「切换 Tab 复位两页选择态」从 `Album.onChange(of: book.tab)` 移到用户点 Tab 的 `Catalog.selectTab(_:)`（`BottomTab` 调用），程序化 `book.tab = 1` + 预置 `closetSelecting/closetSelection` 不再被渲染 settle 清掉。
- **D10/U4/U5/U6/U13/U14/U15（`look-more-menu` Not hittable）**：`moreMenuButton` 改为按精确 identifier 查询；两页同有「更多」标签且隐藏页节点仍留在无障碍树里，旧谓词 + `firstMatch` 会跨页命中不可点的 `look-more-menu`。U14/U15 选态隐藏菜单/齿轮断言改为「没有可点的更多菜单/齿轮」（`hasVisibleMoreMenu` / `hasVisibleGear`），`openSettings` 同样优先可点齿轮。
- **S5C（multi 态点开关无确认弹层）**：确认「一图多件」后 `requestSplitToggle` 延迟切 mode，期间 `ingest.preparing` 使开关禁用；旧脚本在确认后 0.9s 就点开关，点按被吞掉，弹层从未触发。确认弹层文案在弹出时锁定（`Confirmation.split(closing:)`），测试新增 `waitForSplitReady`（recognizing 消失 + 开关=1 + 裁切框就绪）再点开关；`dialogButton("关闭")` 兜底排除导航栏 `ingest-close`。
- **S1A/U11（手动槽位展开后 `白色` 不可点）**：旧 `scrollSheetUp` 从窗口 (0.5, 0.62) press-drag，起点正好压在 DisclosureGroup 标题行（y≈507–560），标题按钮吃掉手势导致槽位折叠且 ScrollView 没滚动。`Breakdown` 改为显式 `@State expandedSlots: Set<String>`（按 `slot.selfKey` 绑定 `DisclosureGroup(isExpanded:)`，删槽位同步清理），`scrollSheetUp` 改为对入库 sheet 的 ScrollView（`ingest-scroll`）做系统 swipe。
- **U3/U11/U12（灵感页已无一图多件开关）**：按第三版原型迁移。U3 灵感页确认无该开关（`toggleSwitch("一图多件").exists == false`），改在衣橱页 `item` 场景验证开→关回到来源单品表单、编辑保留、去向仍衣橱；U11 保留手填灵感表单保存与冬季/槽位/详情回读，去掉不可达的灵感页往返段（快照往返由 S5C/U12/U3 覆盖）；U12 迁到衣橱页 `split-retry`（首次失败→关→还原单品原稿并保留手改版型→再开作废脏快照重新识别成功 2 件→保存 2 件不污染灵感库），去掉 `XCTSkip` 兜底改为硬断言。

## 98efde8 快照 CI 修复（run 50646142263；7 条衣橱菜单 + U11）

- **D10/U13/U14/U15/U4/U5/U6（`closet-more-menu` Not hittable）**：失败树显示 SwiftUI `Menu` 暴露为嵌套按钮 `Button(closet-more-menu) → Button → Other → Image(ellipsis)`，外层 Button `enabled=true` 但 `isHittable=false`（命中落到内层 Button）；真实用户可正常点开，隐藏页节点虽仍在无障碍树里但不拦截命中（U4 仅一个窗口仍复现）。`openClosetMenu` 改为与 `tapAddMenu` 一致的窗口归一化坐标点按菜单中心：先等元素存在且在屏内，点后等任一菜单项露出，未展开重试一次，仍失败保留诊断截图/无障碍树；菜单项仍走 `tapClosetMenuItem`（等出现→点→等菜单关闭）。`isOnScreen` 统一判断「exists + 非空 frame + 中心在窗口内」，`hasVisibleMoreMenu` / `hasVisibleGear` 按本页专属 identifier（`closet-more-menu` / `closet-settings-gear`）与屏内可见性判定，不再依赖恒为 false 的 Menu `isHittable`，也不被另一页残留节点误判。
- **U11（1271 `1 缺失` 断言）**：第三版定稿已从灵感库首页移除缺失区块/缺失计数（`Look.Counts.libraryCaption` 只拼 `已有`/`平替`，`缺失` 只在详情页槽位 `match.tags` 显示）。首页改为断言手填冬季灵感卡存在且首页无任何「缺失」字样；详情页保留并强化回读断言（季节=冬、槽位行「白色夹克」+「缺失」滚动到屏内后断言文案存在且在屏内可见）。衣橱仍空、只进灵感库、临时文件清零断言保持不变。


## 2026-12-21 fit 与多选底栏更新

版型字段已从用户界面移除，相关版型选择和断言已删除，底层兼容字段由生产代码保留。衣橱多选底栏仅保留件数与删除，拍照批量删除测试从顶部菜单进入，功能层、颜色、版型和底栏相机断言不再适用。
