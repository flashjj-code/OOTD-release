# OOTD V2.3 P2 集成联调报告（AICapture / AIScenarioTests / 双 CutoutQueue 竞态追加轮）

- 分支：`feat/v23-p2int`（基线 `999b6a4`；**未 push、未动 main**）
- 工作区：`C:/Users/jimmy/orca/workspaces/OOTD/menhaden`
- 集成 commit（时间顺序）：

| Commit | 内容 |
|---|---|
| `e532b69` | Merge `flashjj-code/v23-p2-ai`（实际 tip `7cd9361`，父 `94cc340`）→ `feat/v23-p2int`（基线 `999b6a4`）；零冲突 |
| `d414ba8` | AICapture 接入 P3 `CaptureService` + `AIScenarioTests` 补全（默认/显式 split、B2 回退/清理、A–G 开关、附录 C） |
| `7f45e29` | Windows 无 Xcode 桩验证工具（`ios/scripts/p2int-stub/`） |
| `1df007b` | 首轮集成报告 |
| `caaa3f3` | Merge 主线 `feat/ootd-v2-3@04bae61`（P3 复审修复：CaptureService/AddPhotosLine/默认 multi/夹具锁图/P1 迁移测试修复）；零冲突 |
| `0a96e66` | Merge 最新主线 `feat/ootd-v2-3@2516f62`（并入 P4 第2轮、P7 界面验收含 `OOTDApp` 验收模式挂载 `SettingsView`、P7a 修复）；零冲突 |
| `9b01c03` | 双 `CutoutQueue` 同库同 ID 竞态保护 + `CutoutQueueRaceTests` + `CutoutRaceDriver`（Windows stub） |
| `0a66a11` | `AIScenarioTests` 补测：临时 SQLite 拒写、C 白底像素、默认/显式 multi 响应契约字段 |
| `1452764` | Merge 最新主线 `feat/ootd-v2-3@96ba012`（P3 二审：`CaptureTransaction` 整批回滚、`CaptureService` 新语义、`FixtureLibrary`、`IngestFlowRules`、P7a 方案 A）；零冲突 |
| `5e18f81` | AICapture 适配 P3 二审 `CaptureService` 新语义（存储错误回滚→`storage_failed`，内容 skipped 不变）+ `AICaptureTestHooks.fault` + 桩驱动 case16–19 |
| `2d83162` | `AIScenarioTests` 新增 `testCaptureStorageFaultRollsBackAndReportsStorageFailed`（A–G B/C 保存失败 `storage_failed`/回滚/内容 skipped/映射） |
| 本次报告提交 | 更新 `REPORT.md` / `README.md`（`git log --oneline -1` 可见 HEAD） |

> 主线推进说明：总监消息时 `feat/ootd-v2-3` head 为 `04bae61`，随后主线又合入 P4 第2轮 / P7 界面验收 / P7a 修复，
> head 前进到 `2516f62`。本分支先按 `04bae61` 合并（`caaa3f3`，`git merge feat/ootd-v2-3`），
> 再补合最新 `2516f62`（`0a96e66`），两次均零冲突；`OOTDApp` 已随 P7 合入「验收模式挂载 SettingsView」。
> 之后主线又合入 P3 二审修复到 `96ba012`（含 `CaptureTransaction`/`CaptureService` 新语义/P7a 方案 A docs），
> 本分支再合入 `1452764`（仍零冲突）；`CaptureService.swift` 以主线 `96ba012` 为准（相对主线 diff 为 0）。

## 1. 合并冲突与解决方式

| 合并 | 结果 | 说明 |
|---|---|---|
| `flashjj-code/v23-p2-ai@7cd9361` → `feat/v23-p2int`（`e532b69`） | **零冲突** | 主线自 `d41b4f5` 后未改 `AppStore/LocalStore/SettingsView/Info.plist/Intents*`，仅改 `AcceptanceFixture/Catalog/UploadSheet/ImagePipeline`（P3/P4/P5/P6/P7a/B8）；双方文件不相交 |
| `feat/ootd-v2-3@04bae61` → 分支（`caaa3f3`） | **零冲突** | P3 复审修复：`AcceptanceFixture/Catalog/AddPhotosLine/UploadSheet/LocalMultiFlatDetector/DestinationTests/TrashTests` 自动合入；`Media/CaptureService.swift` 与我们在 `d414ba8` 取自 `d4ed845` 的内容 **逐字节一致**（自动取同文件，无冲突） |
| `feat/ootd-v2-3@2516f62` → 分支（`0a96e66`） | **零冲突** | P4 第2轮/P7 界面验收/P7a：`Catalog/OOTDApp/LocalStore/PhotoDeleteFlow/...` 自动合入；`LocalStore` 的 P2 扩展 `aiItems/aiLooks/insertCapturedItems` 保留，P4 的 `deleteItems` 返回实际件数等改动同时保留；`OOTDApp` 取得验收模式挂载 `SettingsView`（U10/6.5） |
| `feat/ootd-v2-3@96ba012` → 分支（`1452764`） | **零冲突** | P3 二审：`Media/CaptureService.swift` 自动更新为主线新语义（我们自 `d414ba8` 起未再改它，与 `04bae61` 版本一致，故按主线覆盖无冲突）；新增 `Media/CaptureTransaction.swift`、`App/FixtureLibrary.swift`、`Features/IngestFlowRules.swift`、`scripts/p3-harness/*`；`LocalStore` 新增 `rollbackInsertedItem/Look`；`AcceptanceFixture/UploadSheet/AddPhotosLine/Catalog/DestinationTests` 自动合入；P2 扩展与 CutoutQueue 竞态修复保留 |

### 跨文件语义对接（无自动冲突但需说明）

- **`Info.plist`**：`CFBundleShortVersionString = 2.3.0`（P2 改动，主线同版本）；`SettingsView.bundleVersion` / `BackupService.currentAppVersion()` 一致。
- **`SettingsView.swift`**：保留 P2 的 `assistantSection`（`ai-read-toggle`/`ai-write-toggle`、B4 文案）、Bundle 版本号、导入清空回收站提示；与 P4 适配后的 `Catalog.trashCount()` throws 兼容。
- **`OOTDApp.swift`**：首轮时主线门控为 `AcceptanceFixture.scenario == nil`（验收模式不挂载设置页），本块未改；合入最新主线 `0a96e66` 后已为**验收模式也挂载 `SettingsView`**（P7 `b1ff8cb`），该项已满足，无需本块再改。
- **`Media/CaptureService.swift`**：首轮主线 999b6a4 无此文件，本块在 `d414ba8` 从 `feat/v23-ingest@d4ed845` **原样**取入；主线 `04bae61` 合入同一文件后内容一致；`96ba012`（P3 二审）将其更新为 `CaptureTransaction` 整批回滚新语义，本分支合并后 **完全以主线为准**，`git diff 96ba012..HEAD -- ios/OOTD/Media/CaptureService.swift` 为 0 行；AICapture 已适配（见第 3 节新增小节）。
- **`LocalStore.swift`**：P2 只在文件尾追加 `aiItems/aiLooks/insertCapturedItems`；P1 第2轮与 P4 第2轮改动全部保留；`insertCapturedItems` 目前无调用方（AICapture 改走 P3 `CaptureService.savePieces` 逐件 `insertItem`），保留不删。
- **`CutoutQueue.swift`**：本块追加竞态修复（见第 3 节）；`Catalog.swift`/`AIAccess.swift` 未改。
- **未改四文件**：`AppStore.swift`、`AIService.swift`、`IntentsTests.swift`、`AISwitchPersistenceTests.swift` 保持 P2/工程师版本（`7cd9361`），待工程师增量覆盖。

## 2. P2 首审四文件修复确认（防重复合入）

`flashjj-code/v23-p2-ai` 的 `94cc340..7cd9361` 恰好是以下四个文件的首审修复修正：

| 文件 | 提交区间改动 |
|---|---|
| `ios/OOTD/Storage/AppStore.swift` | 可注入 `openMedia` / `temporaryRoot`；临时目录 SQLite 不算持久库（`isPersistentStore` 仅 `injected` 或 `location == .persistent`） |
| `ios/OOTD/Intents/AIService.swift` | 切图/JPEG 白底导出、接口契约相关修正（+28/-） |
| `ios/OOTDTests/IntentsTests.swift` | 补齐临时/回退库、白底 JPEG、接口契约等测试（+218） |
| `ios/OOTDTests/AISwitchPersistenceTests.swift` | 临时 SQLite 拒写、真实回退拒写、首次解析持久库写入、导入保留开关（+44） |

确认方式：
- `e532b69` 父提交：`999b6a4872b3846e30c146b0409c01d97aee3767`（基线）与 `7cd93614704764502939e11d9749d44241e152f3`（P2 分支 tip）→ `7cd9361` 是其直接父提交；
- `git merge-base --is-ancestor 7cd9361 HEAD` 退出码 0（是当前分支祖先）；
- `git diff --stat 94cc340 7cd9361` 仅含上述 4 文件（320 insertions / 33 deletions）；
- `7cd9361` 是 `e532b69` 的父提交，已在分支历史；
- `git diff --stat 7cd9361 HEAD -- AppStore.swift AIService.swift IntentsTests.swift AISwitchPersistenceTests.swift` 为 **0 行**（合入主线 `04bae61`/`2516f62`/`96ba012` 均未改这四文件，本块也未改）；
- `AISwitchPersistenceTests` 保留且有效：4 个用例 `testFirstResolutionOpensPersistentStoreAndWrites`、`testRealFallbackSurvivesInjectionAndRejectsWrites`、`testMediaFailureWithWorkingTemporarySQLiteStillRejectsWrites`、`testImportPreservesLocalSwitches`；`swiftc -parse` 通过；覆盖 U10 所需的「开关写入持久库后重建 store 仍在」与临时 SQLite/真实回退拒写，本块未改其语义；
- 结论：**四文件修复已在集成分支，不需重复合入**；待工程师在其上增量覆盖。

## 3. 双 CutoutQueue 同库同 ID 竞态（追加重点）

### 3.1 拓扑与风险（修复前）

- 生产拓扑：`Catalog.init` 创建 `cutouts = CutoutQueue(store:media:)`；`AIServiceProvider.enqueue` 另建 `activeQueue = CutoutQueue(store: store.media)`；两者共享同一 `LocalStore`/`MediaStore`。
- 修复前 `running` 去重只存在于**队列实例内**；`finish` 无条件 `media.saveCutout` + `store.setCutout`，因此存在：
  1. 同库同 id 同图两队列同时跑：重复推理；晚到的 `fallback` 把已 `done` 降级、或 `done` 覆盖成功 PNG；
  2. 旧任务（删除前启动）在项已被删除后完成：先写 PNG 再靠 `setCutout` 抛错删（中间态有孤儿风险）；同 id 重建/换图时 `setCutout` 会成功 → 把旧图抠图写到新项；
  3. 找回：删除前旧任务在找回后回写，可能覆盖找回的 `done` 快照或新任务结果；
  4. 同 id 不同 `LocalStore`（`AppStore.shared` 单例 vs 测试/验收库）若按 id 全局去重会互相误伤。

### 3.2 修复（仅改 `ios/OOTD/Media/CutoutQueue.swift`，`Catalog`/`AIAccess` 未改）

1. **跨实例协调表**：`@MainActor static storeFlights: [ObjectIdentifier(store): StoreFlights]`；`StoreFlights` 持 `weak store` + `flights[itemId]`（`token` + 图像身份签名）；按 `LocalStore` 实例分桶，跨库同 id 互不影响。
2. **图像身份签名**（`ImageSignature`）：`originalImagePath / previewImagePath / thumbImagePath / createdAt`。
   - 删除→找回：快照保留三档路径与 `createdAt` → 同一身份；
   - 同 id 重建/换图：`createdAt` 与/或路径变化 → 旧任务写回被拒。
3. **单调 token**：每次真正投递 `nextToken += 1`；更新任务入队后旧 token 立即失效（旧任务完成时只清理自身 `running` 项，不写库/不落 PNG）。
4. **跨实例去重**（默认 `crossInstanceDedupe = true`，内部 init 参数供测试关掉制造交错）：同库 + 同 id + 同签名的在途任务只跑一次（Catalog 队列与 AI 队列/多个队列均生效）。
5. **写回 guard（先判后写 PNG，全部在 @MainActor 同步完成，无交错）** `finish`：
   - 必须是该 `(库, id)` 当前 token；
   - 单品仍存在（`store.item(id:) != nil`）；
   - 当前图像身份 == 任务签名；
   - 有效 `done` 且抠图文件存在：幂等保留，`done`/`fallback` 结果都不再改写（**不降级、不覆盖新 PNG**）；
   - `fallback` 可把 `pending`/`fallback` 置 fallback；`done` 可把 `pending`/`fallback` 升级 done；`done` 路径失效时允许重建；
   - 删除期间完成的任务在 guard 处直接丢弃：**不写 PNG、不写回收站快照、不留孤儿**；
   - 写入失败仍删除本次 PNG 并 `markFallback`（保留原有兜底）。
6. **`enqueue`**：项不存在静默返回；已有有效 `done` 直接返回（不重复推理、不降级）；无可用图时走 `finish` fallback 收口；任务强持有 `self` 直到 finish，确保协调表一定清理（避免弱引用丢失导致永久去重）。
7. **调度语义**：同库同 id 同图第二个队列入队被去重时，不增加该队列 `activeCount`、不触发其 `onChange`；完成回调由实际执行队列触发——生产上 AI 队列 `onChange` post `.ootdStoreChanged`、Catalog 队列 `onChange` 刷新衣橱，均可收敛。`AIServiceProvider.activeQueue` 仍是单库缓存（未改），旧队列任务只持有旧 `store`/`media` 并只写旧库，不会跨库。

### 3.3 文件改动

- `ios/OOTD/Media/CutoutQueue.swift`（+148/-，核心修复）
- `ios/OOTDTests/CutoutQueueRaceTests.swift`（新增，12 个 XCTest 方法，含 2 个循环子用例）
- `ios/scripts/p2int-stub/CutoutRaceDriver.swift`（新增，Windows 纯逻辑驱动，编译真实 `CutoutQueue.swift`）
- `ios/scripts/p2int-stub/{Run.ps1,Stubs.swift,typecheck/Extra.swift,typecheck/Stubs.swift}`（扩展桩与脚本）
- **未改** `Catalog.swift`、`AIAccess.swift`、`CutoutEngine.swift`、`LocalStore.swift`（除既有 P2 扩展外）。

### 3.4 可控顺序测试证据

**XCTest（`ios/OOTDTests/CutoutQueueRaceTests.swift`，本机未运行，待 macOS CI；已通过 Windows 桩类型检查）**：

| 测试 | 序列 / 断言 |
|---|---|
| `testDualQueuesDeduplicateSameStoreSameItemAndKeepDone` | AI/Catalog 两队列同库同 id 同图入队：引擎只调用 1 次；done 落库后另一实例再入队（fallback 引擎）不启动（调用 0）；status/path/bytes 不变 |
| `testForcedSuccessThenFallbackKeepsDone` | 强制双任务（去重关）：旧失败手（token1）与新成功手（token2）同时在途；成功先完成落库 done，旧 fallback 后完成 → 仍 done、路径/PNG 不变（先成功后失败不降级） |
| `testForcedFallbackThenSuccessUpgradesToDone` | fallback 先落库（无 PNG）→ 新任务 done 后完成 → 升级 done、PNG 写入（先失败后成功） |
| `testOlderDoneTaskCannotOverwriteNewerDonePNG` | 旧 done(token1)/新 done(token2) 同时在途；新先完成 PNG2；旧后完成不得覆盖 PNG（文件仍 PNG2） |
| `testNewerEnqueuedTaskWinsEvenIfOlderFinishesFirst` | 旧 done 先完成但 token 已失效 → 项仍 pending、无 PNG；新任务完成后 done=PNG2 |
| `testOldTaskOnDeletedItemLeavesNoOrphanAndRestoreCompletes` | 任务在途 → 删除：旧任务完成不写回、回收站快照仍 pending/nil、无 `Media/cutouts/<id>.png`；找回后重新入队正常 done |
| `testRestoreWhileOldTaskInFlightDeduplicatesAndCompletesSameImage` | 任务在途 → 删除 → 找回（同图 pending）→ Catalog 入队被跨实例去重（引擎 0 次）→ 旧任务完成后写回 done（同图有效结果） |
| `testRestoredDoneSnapshotIsNotOverwrittenByOldTask` | 在途时外部已写 done（PNG22）→ 删除/找回保留 done 快照 → 旧任务（done 与 fallback 两轮）完成均不覆盖：仍 done/PNG22 |
| `testOldTaskIsStaleAfterRestoreStartsNewerTask` | 在途旧 done → 删除/找回 → 新任务（去重关，token2）fallback 落库 → 旧 done 后完成被丢：仍 fallback、无 PNG |
| `testRecreatedSameIdOldTaskCannotWriteBackToNewItem` | 在途旧 done → 删除 → 同 id 新图/新 `createdAt` 重建 → 新任务 done=PNG2 → 旧任务后完成不得写新项/覆盖 PNG2 |
| `testOldTaskFinishingBeforeNewItemTaskDoesNotBlockIt` | 同上重建，但旧任务先完成：新项保持 pending、无 PNG；新任务随后正常 done=PNG2 |
| `testSameItemIDInDifferentStoresDoesNotCrossDedupeOrWrite` | 两库（不同 media root）同 id：各自引擎都被调用（共 2 次），各自 done/PNG（A1/B1）互不串写 |

**Windows stub 驱动（`CutoutRaceDriver.swift`，真实 `CutoutQueue.swift` + 内存 `LocalStore/MediaStore` 桩）**：
`pwsh -File ios/scripts/p2int-stub/Run.ps1` 第 2 步输出 `ALL CUTOUT RACE CASES PASSED`，11 组序列（含 case8 done/fallback 两轮、case10 两种完成顺序）全部 PASS：
跨实例去重与 done 稳定、先成功后失败、先失败后成功、旧 done 不覆盖新 PNG、新任务入队后旧任务先完成也失效、删除无孤儿、找回去重完成、找回 done 快照不被覆盖、找回新任务后旧任务失效、重建两顺序、跨库隔离。

## 3.5 P3 二审 `CaptureService` 新语义适配（`96ba012`，`5e18f81` / `2d83162`）

P3 二审（`af357ed` → 主线 `96ba012`）变化：
- 公开方法 `saveItem/saveLook/savePieces` **仅新增带默认值的 `fault:` 参数**（源兼容）；`PiecesResult`/`MediaStaging`/`normalizeColor` 未变；
- 新增 `CaptureTransaction`（纯逻辑补偿事务）、`CaptureService.{CapturedKind,CapturedRow,FaultInjection,rollback}`、`CapturePieceSkip`、`CaptureRollbackFailure`；`LocalStore` 新增 `rollbackInsertedItem/Look`；
- **语义变化**：内容问题（`invalid_garment` / `crop_failed`）仍按件进 `skipped`；落盘/插库等**存储错误不再被吞成 `skipped.crop_failed`**，而是整批回滚后抛 `AppFailure.storage`（回滚不净抛 `CaptureRollbackFailure`）。

AICapture 适配（`ios/OOTD/Intents/AICapture.swift`，`5e18f81`）：
- 新增内部测试钩子 `AICaptureTestHooks.fault`（生产恒 `nil`），并把它作为 `fault:` 传给 `saveLook/savePieces/saveItem`，用于 Intent 级验证 P3 新语义；
- 错误映射（三条保存路径一致）：
  - `AIFailure` → 原样抛出（`write_disabled`/`read_disabled`/`vision_failed`/`识别超时` 等）；
  - `AppFailure.invalid` → 内容问题：多件「全部件 skipped」→ `vision_failed`（B2「全部失败才 vision_failed」）；单件/灵感识别内容非法 → `vision_failed`；
  - `AppFailure.storage` 与 `CaptureRollbackFailure` → **明确映射 `AIFailure.storage`（`storage_failed`）**，绝不当内容 skipped/成功；其余未知错误亦归 `storage_failed`；
  - 部分内容跳过保持原语义：返回 `ok:true`、`items/count` 为成功件、`skipped=[{reason}]`（`invalid_garment`/`crop_failed`）；
- `CaptureBatch.deliver` 仍兜底清理本次新增媒体文件并保留原始错误：P3 已回滚时不产生残留；若出现 `CaptureRollbackFailure` 残留，deliver 尽力清孤儿文件但**仍上报 `storage_failed`**，不假装成功；
- `saveInspiration`/`saveWardrobeItem` 成功响应字段、dialog、cutout 入队保持不变。

实际错误码依据（附录 C 错误码：`read_disabled/write_disabled/invalid_parameter/not_found/already_exists/vision_failed/storage_failed`）：

| 场景 / 断言 | 接口返回 code（实际） | 规格条款 / 依据 |
|---|---|---|
| `saveWardrobeItem` 多件 stage/insert 存储失败（`FaultInjection` 或 `finalize`/`insert` 抛错） | `storage_failed`；整批回滚，无半批/无媒体残留 | C 错误码 `storage_failed`；B2「超时/失败不落盘」；P3 二审 `CaptureTransaction` + `AICapture` 显式映射 |
| `saveWardrobeItem` 单件 insert 存储失败 | `storage_failed`；无单品/无残留 | 同上 |
| `saveInspiration` insert 存储失败 | `storage_failed`；灵感 `total` 不变、无残留 | B1 失败不存半成品 + C `storage_failed` |
| `CaptureRollbackFailure`（回滚不净） | `storage_failed`（`AIFailure.map` 归 storage） | C `storage_failed`；P3 二审要求上层报错保稿 |
| 多件部分内容问题（`styleType=""` / `bbox=[]`） | `ok:true`，`count=1`，`skipped=[invalid_garment, crop_failed]` | B2「失败的件进 skipped，其余入库」 |
| 多件全部内容失败 | `vision_failed` | B2「全部失败才返回 vision_failed」；`CaptureService.savePieces` 抛 `AppFailure.invalid` → AICapture 映射 |
| 识别 nil/空结果/单次或总超时 | `vision_failed`（超时 `识别超时`） | B1/B2/3.4 |

测试与证据：
- `AIScenarioTests.testCaptureStorageFaultRollsBackAndReportsStorageFailed`（`2d83162`，XCTest 待 macOS CI）：
  多件 insert 故障（第 2 件）/多件 stage 故障（第 3 件，前 2 件已入库）/单件 insert 故障/存为灵感 insert 故障 → 均 `storage_failed`、`data` 为空、`aiItems/aiLooks/mediaFiles` 与失败前完全一致；内容部分失败 → 1 件成功 + `skipped` 原因保持；全部内容失败 → `vision_failed`；并断言 `AIFailure.map(AppFailure.storage)` / `AIFailure.map(CaptureRollbackFailure(residuals:))` → `storage_failed`、`conflict` → `invalid_parameter`、`exists` → `already_exists`、`vision` → `vision_failed`。
- 既有 `testCPartialSkippedReasons` 继续断言内容 skipped；`testCDefaultMulti`/`testCExplicitSplitStoresThree`/`testBInspiration` 等覆盖成功路径。
- Windows 桩驱动（`Driver.swift`，编译真实主线 `CaptureService.swift` + `CaptureTransaction.swift` + `AICapture.swift`）新增 **case16–19**：
  case16 多件 insert 故障（第 2 件）→ `storage_failed`、0 件残留、无媒体残留、无 cutout 入队；
  case17 多件 stage 故障（第 3 件，前 2 件已插入）→ 2 件行与媒体全部回滚；
  case18 单件 insert 故障 → `storage_failed`、0 件、媒体回滚；
  case19 灵感 insert 故障 → `storage_failed`、0 套、媒体回滚；
  既有 case1–15 全过（AICapture 共 19 组用例；输出 77 项 PASS）。
- 主线 `scripts/p3-harness/run.ps1`（P3 二审自带，真实 `CaptureTransaction`/`IngestFlowRules`/`FixtureLibrary`）：本机运行 **82 checks / 0 failures**（`HARNESS OK`；注意：Windows 沙箱下默认 `%TEMP%` 不可写，需把 `TEMP/TMP` 指到工作区内临时目录，否则 case27 因环境权限失败；非代码问题）。

## 4. 追加补测（AIScenarioTests，`0a66a11` / `2d83162`）

1. **临时 SQLite 拒写**：`testTemporarySQLiteFallbackStoreRejectsWrites`
   - `AppStore(temporaryRoot:openMedia:)` 中 `openMedia` 抛错（目录被文件占用）→ 回落临时目录 SQLite：`resolved()` 非 nil、`usingFallbackMemory == false`、`isPersistentStore == false`、SQLite 头 `SQLite format 3\0` 存在；
   - 临时库开写开关后：存灵感/存衣橱/读回收站均 `storage_failed`，媒体文件与已写设置不变、库为空、阻塞文件未被破坏；
   - 注入内存库（视为持久）→ 写入成功；解除注入 → 再 `storage_failed`。
   - 工程师的 `AISwitchPersistenceTests` 同名覆盖保留：`testMediaFailureWithWorkingTemporarySQLiteStillRejectsWrites`、`testRealFallbackSurvivesInjectionAndRejectsWrites`、`testFirstResolutionOpensPersistentStoreAndWrites`、`testImportPreservesLocalSwitches`（分支已含 `7cd9361`）。
2. **C 白底像素路径**：`testCWhiteBackgroundSyntheticSingle` 追加：
   - 合成白底 JPEG（1200×1600，白底 + 中部米色主体 x=400..800/y=260..1340）单件入库；
   - `查看图片(garment, size=preview)` 解码后取「左上(8,8) / 底部居中 / 右侧居中」像素，断言各通道 `>235`（白底未被去边误裁/涂黑/黑底合成）；
   - 主路径全为运行时合成图，不依赖私有 testdata、不提交私图；私有真图仍只在 `testCPrivateTestdataWhenAvailable` 按 env/本地/公开夹具可选 skip。
3. **契约测试**：
   - `checkGroup`（默认 `classify=.multi` 与显式 `split=true` 共用）追加 `saveWardrobeItem` 响应 `items/count/skipped` 字段及每件 `id/styleType/colorName/colorHex/layers/fit` 字段断言；
   - `testAppendixCResponseFieldsAndErrors` 覆盖 12 接口字段与错误码矩阵（见第 6 节）；
   - 默认 multi 由 `testCDefaultMulti`（`IntentFixtureVision(kind: .multi)`）实存 3 件；显式 split 由 `testCExplicitSplitStoresThree`/`testCAdd` 实存 3 件。
4. **P3 二审存储失败/回滚**（`2d83162`，详见 3.5）：`testCaptureStorageFaultRollsBackAndReportsStorageFailed`。

## 5. A–G 逐场景开关覆盖表（沿用并已随最新主线类型检查）

| 场景 | 读调用（查看关→`read_disabled`） | 写调用（改动关→`write_disabled` 且库/文件不变） | 读写互不影响 |
|---|---|---|---|
| A 依天气选一套 | `recommendOutfit`、`getLook`、`getImage`、`listWardrobe` | 无 | 读关：4 读全拒；写关：4 读全成功 |
| B 截屏存灵感 | `listLooks`、`getLook` | `saveInspiration` | 读关：写仍成功；写关：`write_disabled` 且 `total`/文件不变 |
| C 新衣存衣橱 | `listWardrobe`、`getImage` | `saveWardrobeItem`（`split=false/true/nil`） | 读关：单件写成功；写关：三种 split 均被拒、指纹不变 |
| D 清理衣橱 | `listWardrobe`、`findSimilar`、`getImage`、`listTrash`、`listLooks`、`getLook` | `deleteWardrobeItems` | 读关：删除成功；写关：被拒、指纹不变 |
| E 后悔找回 | `listTrash`、`listWardrobe`、`getLook` | `restoreTrashItem`（预置 B 在回收站） | 读关：找回成功；写关：被拒、B 仍在回收站 |
| F 出游打包 | `planTrip`、`listLooks`、`listWardrobe` | 无 | 读关：全拒；写关：全成功 |
| G 衣橱缺什么 | `listLooks(onlyComplete=false)`、`getLook` | 无 | 读关：全拒；写关：全成功 |

测试：`testReadDisabledBlocksScenarioReadsButAllowsWrites`（19 读调用 + 图片 + 固定文案）、`testWriteDisabledBlocksScenarioWritesButAllowsReads`（14 读 + 图片 + 全部写被拒 + `fingerprint` 全等）。

## 6. 附录 C 一致性核对与错误码表

### 6.1 实际错误码及依据

| 场景 / 断言 | 接口返回 code（实际） | 规格条款 / 依据 |
|---|---|---|
| 查看类 8 动作在「允许 AI 查看」关 | `read_disabled`（固定文案） | 3.4 / B4 / C.2；`AIAccess.requireRead` |
| 写类 4 动作在「允许 AI 改动」关 | `write_disabled`（固定文案） | 3.4 / B4 / C.2；`AIAccess.requireWrite`（先于落盘） |
| 非法 `season`/`layer`/参数、`limit` 0/201、`offset` 负、`nights` 0/15、`recommend.limit` 0/6、空/重复 `itemIds`、非法 `tendency`、`theme` 缺 `themeColor` | `invalid_parameter` | C.1 / C.3；`AIService` 参数校验（枚举经 `AppEnum`，非法字符串用 `AIService` 直调覆盖） |
| `themeColor` 不在衣橱 `colorGroups` | `invalid_parameter` + `data.availableColorGroups` | C.3；`AIService.theme` |
| `getLook`/`getImage` 不存在、`delete`/`findSimilar` 含不存在 id、`restore` 不存在/过期、`planTrip.lookIds` 含不存在或别季 id | `not_found` | C.1 / C.2 / C.3 / B3 |
| `restoreTrashItem` 原 id 已在衣橱 | `already_exists` | C 错误码 / B3；`AppFailure.exists` |
| `saveInspiration`/`saveWardrobeItem` 识图失败/空结果/全 skipped/单次或总超时 | `vision_failed`（超时 message=`识别超时`） | B1 / B2 / 3.4 |
| 同 id 已在回收站再删除（`AppFailure.conflict`） | **`invalid_parameter`**，message=`该单品已在最近删除里` | 附录 C 无 conflict 码；`already_exists` 保留给找回；`AIFailure.map` 维持 P2 语义并在测试锁定（工程师若要改码需同步） |
| 持久库回退 / 临时 SQLite / 回收站查询失败 / 衣橱查询失败 / 保存事务 stage·insert·finalize 失败（`AppFailure.storage` 或 `CaptureRollbackFailure`） | `storage_failed`（保存失败整批回滚、不落半批/不当作 skipped/成功） | 3.4 / B4 / C 错误码 / P3 二审 `CaptureTransaction` + `AICapture` 显式映射 + `testCaptureStorageFaultRollsBackAndReportsStorageFailed` |
| `OOTDGetImageIntent` 失败 | 抛出 `AIFailure`，`[错误码] 文案` | C.2 |

### 6.2 口径核对（逐项）

- **缺省值**：`limit` 缺省 50（实测 72 件库返回 50）、1–200；`offset` 缺省 0、负 invalid、≥total 空数组、`total` 筛选后总数。
- **season**：`listLooks` 缺省全部；`recommendOutfit/planTrip/saveInspiration` 缺省设置季度；非法值 `invalid_parameter`。
- **nights** 1–14；**tendency** 推荐仅 `minimal/theme`、出游 `minimal/versatile/theme`；**colorGroup/themeColor** 用 `ColorEngine.group` 原值（`custom:霓虹粉` 实测过滤/主题色一致）；**onlyComplete** `miss==0`（base 6 + 自定义色 1 = 7）；**daysLeft** 刚删 30、剩 1h=1、到期 0；**itemIds** 空/重复 invalid、缺失 not_found 且全有或全无。
- **返回字段**：12 接口逐项核对（`testAppendixCResponseFieldsAndErrors` + 场景 + `checkGroup` 默认/显式 multi 字段）。
- **跨季 lookId**：`listLooks` 按 season；`getLook` 无 season 直取跨季成功；`planTrip(season=X)` 候选池仅 X 季，别季 id `not_found`（不截断）；缺省 season 取设置季度。测试 `testCrossSeasonLookIds`。
- **重复快照冲突**：`LocalStore.deleteItems` 抛 `AppFailure.conflict` 且不覆盖快照/整批不删；Intent → `invalid_parameter` + message；`restore` 原 id 已存在 → `already_exists`。测试 `testSnapshotConflictRejectsWholeBatch`。

### 6.3 轻微口径偏差（未改 `AIService.swift`，供工程师决定）

1. `AIService.listTrash` 过滤 `autoPurgeAt > now`，已到期未清理项不出现在查看最近删除，`daysLeft=0` 无法经 Intent 观察（C.1 写到期当天=0；`TrashedItem.daysLeft` 自身返回 0，测试已覆盖纯值类型）；改过滤不会与现有测试冲突。
2. `saveWardrobeItem` 的 `items[]` 复用 `itemJSON`，比 C.2 多 `title`、`colorGroup`（超集）；`planTrip` 总是返回 `themeEmpty`（C.2 标可选）；均被 `IntentsTests` 契约测试按固定字段断言。

## 7. 验证结果

### 7.1 `swiftc -parse`（Windows Swift 6.4.3，清代理变量后）

通过（exit 0）：`ios/OOTD/Intents/{AIAccess,AICapture,AIContract,AIService,OOTDIntents}.swift`、
`ios/OOTD/Media/{CaptureService,CaptureTransaction,CutoutQueue}.swift`、`ios/OOTD/Storage/{AppStore,LocalStore}.swift`、
`ios/OOTD/Features/Settings/SettingsView.swift`、`ios/OOTDTests/{AIScenarioTests,CutoutQueueRaceTests,IntentsTests,AISwitchPersistenceTests}.swift`。

> Windows 代理注意：同时存在大小写不同的 `http_proxy`/`HTTP_PROXY` 等键时 Swift 启动报 `Duplicate values for key`，需逐键置空（`Run.ps1` 已处理）。

### 7.2 `pwsh -File ios/scripts/p2int-stub/Run.ps1`（`ALL P2INT WINDOWS CHECKS PASSED`）

1. **AICapture + 真实主线 `CaptureService.swift` + `CaptureTransaction.swift` stub 驱动**：19 组用例 / 77 项 PASS（case1–15 原用例 + case16–19：多件 insert/stage 存储故障、单件 insert、灵感 insert → 整批回滚 + `storage_failed`、无残留、无 cutout 入队）。
2. **真实 `CutoutQueue.swift` 竞态 stub 驱动**：11 组序列（含两轮子用例）全 PASS（见 3.4）。
3. **真实引擎 A–G 期望模拟**：`winter order=[winter-0,winter-1,winter-2]`、`D similar A=[B]`、`F auto=3/selected=2/skipped=[winter-3]`、`theme black lookCount=2/themeEmpty=false`、`酒红 themeEmpty=true`、`custom:霓虹粉`、`onlyComplete base=6`、`available incl custom=4`。
4. **类型检查（桩）**：`AIScenarioTests.swift`（含新存储故障用例）+ `CutoutQueueRaceTests.swift` + 真实 `CutoutQueue.swift`（去 `import Combine`、桩 `@Published/ObservableObject`）+ `typecheck/{Stubs,Extra}.swift` 全部通过；首轮曾实际拦下并修复 17 处 `await` 误入 `XCTAssert/XCTUnwrap` autoclosure；第二轮拦下 `CGRect(x: Int var)` 桩签名差异（已改 `CGFloat(x)`）。
5. `swiftc -parse` 全部通过；另运行主线 `scripts/p3-harness/run.ps1`（`TEMP/TMP` 指向工作区）：**82 checks / 0 failures / HARNESS OK**。

### 7.3 未验证项（待 CI / 授权 macOS 环境）

- **真实 XCTest / `xcodebuild test`（`OOTDTests`）未运行**：本机 Windows 无 Xcode；`AIScenarioTests`（1438 行，含新默认 multi/显式 split/超时回退/清理/开关/附录 C/临时 SQLite/白底像素）与 `CutoutQueueRaceTests`（12 方法）及 `AISwitchPersistenceTests` 均需 macOS 模拟器 CI 实跑；尤其 SwiftData、UIKit/CoreGraphics 像素断言、ImageIO/BorderTrimmer、Combine `@Published`、真实 `CutoutQueue` 调度。
- `CutoutQueue` 修复的 Windows 证据是真实 `CutoutQueue.swift` + 内存桩驱动（`Combine` 去掉、`@Published` 桩、LocalStore/MediaStore 纯文件桩），**不等于**整套 XCTest 已通过。
- UI 验收（30 条）/8 屏截图/真机未运行；未做真人/抢前台测试。
- **P7a 真模型回归继续暂停**：未运行 `real-vision-regression`、未调用模型/密钥、未触碰 `RealVisionFixtures` 素材（主线自带改动随 merge 进入，非本块添加）；未提交私图。
- `testCPrivateTestdataWhenAvailable` 在无私有/公开夹具时按 `XCTSkip("private testdata unavailable")`；本仓 `RealVisionFixtures` 存在时用其 `group/add_01.jpg` 与 `wardrobe/上装_夏_白_01.jpg` 真图跑 fake Vision。

## 8. 相对主线 head 的纯 diff

- **相对当前主线 head `feat/ootd-v2-3@96ba012`**（纯 P2 集成，24 个文件，`git diff --stat feat/ootd-v2-3..HEAD`）：
  - P2 新增：`Intents/{AIAccess,AICapture,AIContract,AIService,OOTDIntents}.swift`、`OOTDTests/{AIScenarioTests,AISwitchPersistenceTests,IntentsTests,CutoutQueueRaceTests}.swift`；
  - P2 修改：`SettingsView.swift`（AI 区块/Bundle 版本/导入提示）、`Info.plist`（2.3.0）、`AppStore.swift`（可注入/临时 SQLite）、`LocalStore.swift`（+39 行 P2 扩展）、`CutoutQueue.swift`（竞态修复）；
  - 工具：`ios/scripts/p2int-stub/`（10 文件）。
  - `Media/CaptureService.swift`、`Media/CaptureTransaction.swift`、`App/FixtureLibrary.swift`、`Features/IngestFlowRules.swift`、`OOTDApp.swift`、`Catalog.swift`、`AcceptanceFixture.swift`、`UploadSheet.swift` 等相对当前主线 **无 diff**（P3 二审/P7 已合入主线且本块未改）。
- **相对 `04bae61`**：= 上述 24 文件 + 主线 `04bae61..96ba012` 的 P3 二审/P4 第2轮/P7 界面验收/P7a 改动（`git diff --stat 04bae61..HEAD` 文件数更多；主线推进部分不属于本块改动）。
- 本块自身提交：`d414ba8`、`7f45e29`、`1df007b`、`9b01c03`、`0a66a11`、`5e18f81`、`2d83162` + 报告提交；合并提交：`e532b69`、`caaa3f3`、`0a96e66`、`1452764`。

## 9. 给协调者/工程师的备注

1. **`CutoutQueue.swift` 改动**（本块；非工程师四文件）：已修改 + 新增 `CutoutQueueRaceTests.swift`；`Catalog`/`AIAccess` 未改，增量合入若碰 `CutoutQueue` 请保留静态协调表/token/签名与幂等写回语义并重跑 `Run.ps1`。
1b. **`AICapture.swift`**（本块）：已适配 P3 二审 `CaptureService` 新语义并新增测试钩子 `AICaptureTestHooks.fault`（生产 `nil`）；`CaptureService.swift` 以主线 `96ba012` 为准未改；若工程师调整 `AIContract.map` / `AppFailure`，保持 `storage` 与 `CaptureRollbackFailure` → `storage_failed`、内容 `invalid` → `vision_failed` 的映射与 `AIScenarioTests` 断言一致。
2. **工程师四文件**：`AppStore/AIService/IntentsTests/AISwitchPersistenceTests` 保持 `7cd9361` 版本；`AIScenarioTests` 依赖 `withAI/switches/response/rows/mediaFiles/IntentFixtureVision`、`AIServiceProvider.{app,vision,callBudget,totalBudget,service(write:)}`、`AppStore(temporaryRoot:openMedia:)`；改签名请同步。
3. **`AIService.listTrash`** 到期项过滤（6.3-1）与 **`AppFailure.conflict`→`invalid_parameter`**（6.1）请工程师确认最终口径；本块未改 `AIService`。
4. `CaptureService.swift`/`CaptureTransaction.swift` 已与主线 `96ba012` 一致（相对主线 diff 0），无需再协调重复合入；`OOTDApp` 验收挂载 `SettingsView` 已由主线 P7 合入；P3 二审自带 `scripts/p3-harness` 在本机 82/0 通过（TEMP 指工作区）。
5. 未 push、未动 main；P7a 素材/带密钥运行保持暂停；工作区干净。
