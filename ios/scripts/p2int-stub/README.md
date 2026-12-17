# P2 集成 Windows 本地验证桩（AICapture / AIScenarioTests / 双 CutoutQueue 竞态）

本目录是 **V2.3 P2（App Intents / AICapture / AIScenarioTests）在无 Xcode 的 Windows 上** 的本地验证工具，
不参与 Xcode 工程（`ios/project.yml` 只收 `OOTD`、`OOTDTests`、`OOTDUITests`），也不会被 App 编译。

## 为什么需要

- `AICapture.swift`、`CaptureService.swift` 与场景测试依赖 UIKit / SwiftData / ImageIO / XCTest；
  Windows 上无法直接 `swiftc` 编译整个 App 或跑 XCTest。
- 但 AICapture 的**编排纯逻辑**（缺省/显式 `split`、classify 失败/超时回退单件、12/25s 预算、
  失败清理、`CaptureService` 落库衔接）可以在桩类型上真实运行；
  `AIScenarioTests.swift` 的 API 用法可做**类型检查**；A–G 的排序/套数期望可用**真实引擎文件**模拟。
- 真实 `xcodebuild test`（`OOTDTests`）仍需 macOS 模拟器 CI；本工具只做提交前快速兜底。

## 用法

```powershell
pwsh -File ios/scripts/p2int-stub/Run.ps1
# 可选跳过：-SkipStub / -SkipEngineSim / -SkipTypecheck
```

脚本会：

1. **AICapture stub 驱动**（`Driver.swift` + `Stubs.swift`）：
   把仓库里的 `ios/OOTD/Intents/AICapture.swift`、`ios/OOTD/Media/CaptureService.swift`
   （以主线 `96ba012` P3 二审新语义为准；构建副本仅去掉 `import UIKit`）与
   `ios/OOTD/Media/CaptureTransaction.swift` 编译到桩类型上并执行 19 组用例：
   缺省 multi 3 件、显式 split 3 件、单件 layer/fit 覆盖、classify unknown/超时回退单件、
   总预算耗尽、multi/single nil 与空数组、部分失败 skipped 原因、全失败、finalize 后落库失败回收媒体、
   写开关拒绝、非法 layer、无 vision、`saveInspiration` 成功/失败/超时；
   case16–19：P3 二审存储故障（多件 insert/stage、单件 insert、灵感 insert）→ 整批回滚 + `storage_failed`、无残留。
2. **双 CutoutQueue 竞态 stub 驱动**（`CutoutRaceDriver.swift` + `Stubs.swift`）：
   编译仓库真实 `ios/OOTD/Media/CutoutQueue.swift`（构建副本仅去 `import Combine`；`@Published`/`ObservableObject`
   由驱动桩提供），在内存 `LocalStore`/`MediaStore` 桩上跑 11 组可控序列：跨实例去重、先成功后失败、
   先失败后成功、新旧 done 覆盖、旧任务先完成失效、删除无孤儿、找回时去重/新任务/旧任务回写、
   同 id 重建两顺序、跨库隔离。XCTest 版本见 `ios/OOTDTests/CutoutQueueRaceTests.swift`。
3. **A–G 引擎期望模拟**（`EngineSim.swift` + `SimStubs.swift`）：
   用真实 `ColorEngine`/`MatcherEngine`/`PackingEngine`/`TripTendency`/`SimilarityEngine`
   复算固定测试衣橱/灵感：A 的 `winter-0/1/2` 顺序、D 的相似款 A→B、F 的自动/自选/零匹配跳过/主题色
   （`黑色` 非空、其它色系 `themeEmpty`）、`onlyComplete` 数量、自定义色 `custom:霓虹粉`。
4. **测试类型检查**（`typecheck/`）：
   把 `AIScenarioTests.swift`、`CutoutQueueRaceTests.swift` 去掉 `AppIntents/UIKit/XCTest/@testable import`，
   与真实 `CutoutQueue.swift`（去 `import Combine`）、界面/Intent/AppStore/XCTest/UIKit 桩一起 `swiftc -typecheck`；
   可提前发现参数标签/顺序、可选链、
   `await` 误入 `XCTAssert`/`XCTUnwrap` autoclosure、枚举/字段名等编译错误。
5. **`swiftc -parse`**：P2 涉及的 Intent / 测试 / 存储 / 设置 / CutoutQueue 文件。

> Windows 代理环境注意：若同时存在 `http_proxy` 与 `HTTP_PROXY` 等大小写重复变量，
> Swift 运行时会报 `Duplicate values for key`；`Run.ps1` 已在子进程清空这些变量。

## 边界与未覆盖

- `typecheck/` 是**桩**，不是真实 `OOTD` 模块；它能校验语法/类型/签名，但真实 UIKit、SwiftData、
  ImageIO、XCTest 行为仍以 macOS CI 为准。
- stub 的 `CaptureService` 语义与 P3 一致（直接编译真实文件），但 `ImagePipeline`/`MediaStore`/
  `LocalStore` 为纯文件与内存桩；真实三档压缩、去边、裁切、SwiftData 写入未在 Windows 验证。
- `CutoutQueue` 竞态驱动用内存桩替代 SwiftData / Combine `@Published` / 真实 Vision；真实调度与
  `CutoutQueueRaceTests` 的 XCTest 执行仍以 macOS 模拟器 CI 为准。
- 私有 testdata（`group/add_01.png` 等）不入库；`AIScenarioTests` 主路径用合成 JPEG，
  真图用环境变量/仓库公开夹具，缺失按 `XCTSkip("private testdata unavailable")`。
- 不运行 `real-vision-regression`，不调用任何模型/密钥。
