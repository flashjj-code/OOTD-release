# OOTD 2.2.1 模拟器验收

在 GitHub Actions 手动运行 **OOTD iOS IPA**，分支选 `fix/ootd-v2-2-1`。工作流无需填写 inputs。下载 `ootd-v221-acceptance`，按路径目录和三位步骤序号查看 PNG。产物同时包含原始 `.xcresult` 和 `xcodebuild` 日志。断言失败或 App 退出会使工作流失败，失败前的附件仍会上传。原有 `ootd-v2-sim-shots` 和 `ootd-v2-unsigned` 分别保留。

## 剧本对应关系

| 剧本 | PNG 目录 | 界面与状态断言 |
| --- | --- | --- |
| S1 · P9-02、P9-03 | `S1A`、`S1B-S5A`、`S1C` | 分类失败后取消重试弹框保留去向选择，重试后成功保存或再次失败后放弃。多件识别失败时保留可操作的默认框，再次识别产出两件。 |
| S2 · P9-04 | `S2A`、`S2B`、`S5C-S2C` | 灵感、单件、批量两张及多件画布打开各自原图。断言原图像素尺寸、捏合改变缩放值、关闭返回及表单值保留。 |
| S3 · Part 2.1、P9-10、P3-07、P5-06 | `S3`、`S3-save`、`S1B-S5A`、`S5C-S2C`、`D08`、`D09` | 在真实款式菜单对照七层预期集合，校验无重复或串类，并核对无层默认项及内搭与中层合并去重。保存四类代表款并回开核对。在其余四个编辑入口检查款式菜单。 |
| S4 · P9-11、P9-12 | `S4-S7`、`S4-batch-look`、`S4-S5B`、`S5C-S2C` | 单张、批量灵感及单件、批量、拆多件入库后自动关闭。核对列表计数，以及批量取消一张入库后的计数。 |
| S5 · P9-01、P9-06～P9-08 | `S1B-S5A`、`S4-S5B`、`S5B-manual`、`S5C-S2C` | 覆盖分类、自动和手动去向、识别预填。点击多件开关的确认和取消、拖框和四角、切换和增删裁切框、裁切后保存及反切回单件。合成 JPEG 带 EXIF 旋转。 |
| S6 · D-01～D-10 | `D01`～`D10` | 单张和批量灵感，单张和批量衣橱，多件拆分，加载期间及失败后的退出，去向取消，灵感编辑、单品编辑及批量修改/删除取消。核对表单、入库计数、原有数据和临时文件。 |
| 第七项 · P1-03、P2-03 | `S4-S7` | 核对列表和详情屏幕截图中实际渲染的条纹细节，详情图的预览档与全屏原图尺寸，并返回列表核对卡片仍在。 |

测试启动参数只在 Debug iOS 模拟器有效。每个用例用独立内存数据库、独立临时媒体目录、合成 JPEG 和确定性 `VisionService`。测试的添加菜单将合成图交给正常入库管线。真机、系统相册及相机权限、真实视觉模型、实拍清晰度、添置线稿和更广的真人回归以原剧本单独验收。

本地有 Xcode 的情况下，可在 `ios/` 目录执行以下命令。

```bash
xcodegen generate
xcodebuild test -project OOTD.xcodeproj -scheme OOTD -configuration Debug \
  -only-testing:OOTDUITests -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,id=<iPhone UDID>'
```
