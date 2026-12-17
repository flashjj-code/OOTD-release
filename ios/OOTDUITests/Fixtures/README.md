# OOTD 2.3.0 验收测试图（真实素材，替代蓝橙条纹占位图）

这 15 张 JPEG 中，14 张是 2026-12-17 团队生成的 AI 测试图（原始素材在 `Documents/OOTD-testdata/`，**不随仓库分发**）；`border_01.jpg` 是 V2.3 B8 去纯色边框的合成边框夹具（见下方单独说明）。
均为 AI 生成画面，不含真实品牌标志、真实 App 标志、真实博主或可识别真人；主人已批准放进公开仓库作为 2.2.1 验收测试资源。

## 统一处理参数

- 默认最长边 1600px（1200×1600 竖图 3:4），JPEG 质量 88；**`item_02.jpg` 故意导出为 1200×1500（4:5，最长边 1500）**，让批量场景第 1、2 张尺寸不同，用于验证「批量里每张放大打开的是自己的原图」（S2B 的 `draft-photo-0` 1200×1600 vs `draft-photo-1` 1200×1500）；
- 重新编码（新建位图 → 保存），**已剥离 EXIF/XMP/ICC/COM 等全部元数据**，文件内只有 JFIF APP0 + 量化/霍夫曼表 + 帧头（`check-fixtures.py` 校验：0 个 APP1/APP2/APP13/COM 段）；
- 无 EXIF 朝向标签，像素方向即正常阅读方向。
- `border_01.jpg` 参数：JPEG q88、**4:2:2 色度抽样（subsampling=1）**、optimize，**无 EXIF/XMP/ICC/COM 等任何元数据**（文件段只有 JFIF APP0 + DQT/DHT/SOF/SOS）。用 4:2:2 而不是 4:2:0 是为了避免 JPEG 块边界振铃把纯黑边框行/列打成非纯色，干扰 B8 去边判定。

## 选图清单

| 新文件名 | 原文件名（OOTD-testdata） | 内容 | 尺寸/大小 | 用途 |
| --- | --- | --- | --- | --- |
| `item_01.jpg` | `wardrobe/上装_夏_白_01.png` | 上装 · 夏 · 白：白色纯棉圆领短袖 T 恤，无印花 | 1200×1600 / 120 KB | 单品入库（item）、失败/慢识别场景（`failure`/`manual`/`slow`）、失败后手动灵感表单回读（U11）、手填稿回读/拆分往返（U11/U12 以 `item_*` 为选图来源）；与 FixtureVision 的「白色衬衫/内搭」固定识别结果相称 |
| `item_02.jpg` | `wardrobe/上装_夏_蓝_03.png` | 上装 · 夏 · 蓝：蓝白竖条纹短袖衬衫 | **1200×1500** / 257 KB | 批量第 2 件（故意与 item_01 不同尺寸，供 S2B 区分批量原图） |
| `item_03.jpg` | `wardrobe/下装_春秋_牛仔蓝_10.png` | 下装 · 春秋 · 牛仔蓝：蓝色牛仔及膝半身裙 | 1200×1600 / 231 KB | 同上（批量第 3 件） |
| `item_04.jpg` | `wardrobe/鞋包配饰_夏_白_01.png` | 鞋包配饰 · 夏 · 白：白色皮革小白鞋 | 1200×1600 / 115 KB | 单品循环备用 |
| `item_05.jpg` | `wardrobe/外套_春秋_卡其_04.png` | 外套 · 春秋 · 卡其：卡其色长款风衣，翻领系腰带 | 1200×1600 / 176 KB | 单品循环备用 |
| `item_06.jpg` | `wardrobe/上装_冬_酒红_10.png` | 上装 · 冬 · 酒红：酒红色圆领长袖羊毛毛衣 | 1200×1600 / 178 KB | 单品循环备用 |
| `insp_01.jpg` | `inspiration/灵感_夏_蓝_01.png` | 灵感整身 · 夏 · 蓝（上装_夏_蓝_03、下装_夏_蓝_01、鞋包配饰_夏_白_01） | 1200×1600 / 362 KB | 灵感入库（look / retry 场景） |
| `insp_02.jpg` | `inspiration/灵感_春秋_蓝_03.png` | 灵感整身 · 春秋 · 蓝（外套_春秋_蓝_03、上装_夏_白_01、下装_春秋_蓝_02、鞋包配饰_夏_白_01） | 1200×1600 / 316 KB | 灵感入库（批量第 2 件） |
| `insp_03.jpg` | `inspiration/灵感_春秋_蓝_07.png` | 灵感整身 · 春秋 · 蓝（上装_春秋_蓝_07、下装_春秋_蓝_07、鞋包配饰_春秋_黑_02） | 1200×1600 / 301 KB | 灵感入库备用 |
| `insp_04.jpg` | `inspiration/灵感_夏_蓝_05.png` | 灵感整身 · 夏 · 蓝（上装_夏_蓝_03、下装_夏_蓝_01、鞋包配饰_夏_蓝_04） | 1200×1600 / 363 KB | 灵感入库备用 |
| `insp_05.jpg` | `inspiration/灵感_冬_黑_19.png` | 灵感整身 · 冬 · 黑（外套_冬_黑_01、上装_冬_酒红_10、下装_冬_黑_09、鞋包配饰_冬_棕_03） | 1200×1600 / 335 KB | 灵感入库备用（非蓝色系） |
| `group_01.jpg` | `group/add_03.png` | 平铺多件 · 冬 · 3 件（上装_冬_酒红_10、下装_冬_驼_05、鞋包配饰_冬_红_07） | 1200×1600 / 233 KB | 拆多件（`split` / `split-retry` / `multi` 场景，6.5 锁图：`multi` 必须用本图）；S1C、U12（`split-retry`：首次识别失败、二次成功）、U3/U13（`multi`：3 件） |
| `group_02.jpg` | `group/delete_01.png` | 平铺多件 · 冬 · 3 件（similar/外套_冬_黑_01_相似A、上装_冬_酒红_10、下装_冬_驼_05） | 1200×1600 / 283 KB | 拍合照删多件（`multi-delete`→同色匹配 3 件，U6；`trash-seed`/`split-retry` 的拍合照验收也固定读它，识别件数取 FixtureVision 当前 scenario：`trash-seed`→默认 2 件→异色低置信 U14；`split-retry`→首次 nil 后 2 件→无候选/返回多选 U15） |
| `group_03.jpg` | `group/delete_03.png` | 平铺多件 · 冬 · 3 件（外套_冬_白_05、上装_冬_黑_06、下装_冬_黑_09） | 1200×1600 / 270 KB | 拆多件备用 |
| `border_01.jpg` | `insp_05.jpg`（仓库内真图，缩放拉伸到 1122×2412 后贴在黑框内；见下方「border_01.jpg 去边夹具」） | B8 去纯色边框夹具：上下各 60px 纯黑 + 左右各 24px 纯黑，中间为实景内容 | **1170×2532** / 494 KB | U2 去边验收（直接裁剪期望 **1122×2412**） |

合计 15 张、4,130,809 字节（约 3.94 MB）。

## `border_01.jpg` 去边夹具（V2.3 B8 / 规格 6.5）

- **尺寸/构造**：1170×2532；上下各 60px 纯黑、左右各 24px 纯黑；内容为仓库内 `insp_05.jpg`（1200×1600）缩放到 **1122×2412** 放在 `(24, 60)`；JPEG q88、无 EXIF/元数据。
- **直接 `BorderTrimmer.trim` 裁后期望**：`cropRect = (24, 60, 1122, 2412)` → **1122×2412**（四角是实景内容，不是纯黑）。
- **经 `ImagePipeline.prepare` 入库**：按 B8 第 1 条，解码时长边限制 2400（1170×2532 先缩到约 1109×2400），在解码像素上判定并 `cropping(to:)`，因此实际裁后约 1065×2288；三档仍按既有长边档位与质量生成（original 约 838×1800、preview 约 **559×1200**、thumb 约 149×320），三档共用同一裁剪边界，预览四角不是纯黑。U2 断言预览尺寸/比例时请按此口径（或按长边 1200 换算，宽约 558–559）。
- 该图同时被 `OOTDTests/BorderTrimmerTests.testBorderFixtureTrimsToExpectedSize` 直接验证（直接裁剪 = 1122×2412）。

## 识别结果是固定假数据（与图片内容无关）

验收模式的识图由 `AcceptanceFixture.swift` 里的 `FixtureVision` 按 scenario 返回**固定假数据**，不解析图片内容：

- `recognizeSingle` 固定返回「衬衫 / 常规 / 白色 / 内搭」（所有场景）；
- `look` / `retry`：`recognizeLook` 固定返回「外套=夹克(宽松/藏青色) + 内搭=衬衫(常规/白色)」的春秋两槽位；`retry` 首次返回 nil、之后成功；`failure` / `manual` 返回 nil；`slow` 睡 8 秒后返回 nil；
- `split` / `split-retry`：`recognizeMulti` 固定返回「夹克(bbox [0.12,0.10,0.70,0.35]) + 牛仔裤(bbox [0.12,0.55,0.70,0.35])」两件，`split-retry` 首次返回 nil、第二次成功（**保留 2 件，供 S1C/S5C/U12**；U12 用「首次失败→关拆多件→再开重新识别」验证失败过的快照作废）；
- `multi`（U3/U13 衣橱页拆多件，锁 `group_01.jpg` = `add_03`）：`classify` 返回 `multi`，`recognizeMulti` 固定返回 **3 件**「酒红针织衫 / 驼色休闲裤 / 酒红围巾」；U13 的第二件写入失败需 P3 r2（`af357ed`，未合入主线）的 `CaptureTransaction` + UI 失败注入钩子（环境变量 `OOTD_ACCEPTANCE_SAVE_FAIL_KIND=stage|insert`、`OOTD_ACCEPTANCE_SAVE_FAIL_AT=1`，仅首次保存生效；P3 当前只有单测入参 `CaptureService.FaultInjection`，未提供 UI 入口 → U13 `XCTSkip` 并登记缺口），夹具仍为 `group_01.jpg`；
- `multi-delete`（U6 拍合照删多件，对应 `group_02.jpg` = `delete_01`）：`classify` 返回 `multi`，`recognizeMulti` 固定返回 **3 件**「黑色立领双排扣 / 酒红针织衫 / 驼色休闲裤（bbox 固定）」；
- `border`（U2 去边）：`classify` 返回 `item`，其余同默认；
- `slow`（D06）：`classify` 与 `recognizeLook` 都睡 8 秒后失败/返回 nil；`retry`（S1B）：`recognizeLook` 首次 nil 后成功；`failure`/`manual`：`classify` 返回 `unknown`、`recognizeLook` 返回 nil（`failure` 用于 S1A 灵感页失败、U2 衣橱页失败、U11 灵感页放弃识别后手填回读）。
- 拍合照删多件（`PhotoDeleteFlow`）在验收模式自动开始并固定读 `group_02.jpg`，识别件数走当前 scenario 的 `FixtureVision.recognizeMulti`：`multi-delete` → 3 件（与 5 件种子同色匹配，U6）；`trash-seed` → 走默认 2 件「夹克+牛仔裤」（与种子黑大衣 A/B、驼色裤为异色低置信 → 默认全不勾，U14）；`split-retry` → 首次返回 nil（失败页：重新识别/返回多选，U15）、第二次走默认 2 件；`split-retry` 衣橱为空 → 2 行均 `衣橱里没找到这件`、无 chips、0 件禁用（U15）。

所以图片只提供真实素材（入库/缩略图/裁切/放大/详情渲染），识别文案与文案里的款式/颜色/层数以及拆件 bbox 都是固定值，和画面里实际是什么衣服无关。

## 测试如何取用

- `AcceptanceTests.launch(_:_:)` 把本目录绝对路径（由 `#filePath` 推导）通过 `launchEnvironment["OOTD_ACCEPTANCE_FIXTURES"]` 传给被测 App；
- `ios/OOTD/App/AcceptanceFixture.swift`（仅 `DEBUG && simulator` 生效）按 scenario 选前缀（规格 6.5）：`look` / `retry` / `slow` → `insp_*`；`split` / `split-retry` / `multi` / `multi-delete` → `group_*`（`multi` 锁 `group_01.jpg`、`multi-delete` 锁 `group_02.jpg`）；`border` → `border_01.jpg`；其余（`item` / `manual` / `failure` / `default` / `trash-seed` / `trip-seed`）→ `item_*`；按 `count` 顺序取文件（循环取用）；缺目录/缺锁图直接报红，不再静默回退条纹图；
- V2.3 验收种子（由 `AcceptanceFixture` 在 `catalog(_:)` 时写入内存库，无需额外图片文件）：`multi-delete` 预置衣橱 5 件（黑大衣 A/B、酒红上装、驼色下装、白衬衫）；`trash-seed` 在 5 件衣橱 + 2 套灵感（其中 1 套手动指定黑大衣 A）之外，再软删 2 件进回收站（毛衣剩 3 天、西裤剩 20 天）；`trip-seed` 预置固定出游衣橱 9 件（黑/白/藏青/牛仔蓝/驼/军绿）+ 春秋灵感 5 套（齐全 2、缺件 1、零匹配 1、手动指定 1）+ 冬季灵感 1 套；
- 读不到目录或数量不足时自动回退到原来的蓝橙条纹占位图，不影响非验收构建。
- 未纳入的素材：`similar/`（相似款与仿截图）与其余 wardrobe / inspiration / group 图，2.2.1 验收用例用不到，暂不进仓库以控制体积。
