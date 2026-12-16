#!/usr/bin/env node
/**
 * OOTD V2.2 黄金向量生成脚本（模块 E，契约第 7 节）。
 *
 * 只读引用仓库里的 `dist/src/services/*.js` 与 `node_modules/culori`，
 * 把真实 JS 服务的输出固化成 Swift `OOTDTests` 可解码的 fixture。
 *
 * 用法：
 *   node server/scripts/golden-vectors.mjs [--repo <仓库根>] [--out <输出文件>]
 *   --repo 缺省 = 脚本所在目录的上两级；--out 缺省 = <repo>/ios/OOTDTests/Fixtures/golden.json
 *
 * 约定：
 * - 不使用 Date.now()/随机数；输出 `JSON.stringify(obj, null, 2) + "\n"`，同输入两次运行字节级一致。
 * - slot 的 override 三态：键缺省 = auto、null = missing、字符串 = manual。
 * - declutter 的 createdAtMs 必须是整秒（% 1000 == 0）；喂 JS 前转 "YYYY-MM-DD HH:MM:SS"（UTC），
 *   输出 expected 时再换回 createdAtMs。
 * - 所有 expected 都由真实 JS 服务现算，脚本里不手写任何结果值。
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const SCRIPT_PATH = fileURLToPath(import.meta.url);
const SCRIPT_DIR = path.dirname(SCRIPT_PATH);

const SCHEMA_VERSION = 1;
const GENERATED_BY = "server/scripts/golden-vectors.mjs";

/** 功能层固定顺序，与 EngineLayers / Models.swift 一致。 */
const LAYER_ORDER = ["outer", "mid", "inner", "bottom", "shoes", "bag", "accessory"];

/** 非断舍离用例的单品统一用这个入库时间（2025-01-01T00:00:00Z，整秒）。 */
const DEFAULT_CREATED_AT_MS = 1735689600000;

/** 断舍离用例基准时间（契约示例同款，整秒）：2025-12-15T12:00:00Z。 */
const DECLUTTER_NOW_MS = 1765800000000;
const DAY_MS = 86400000;

/** 运行时服务句柄，由 main() 注入。 */
let svc = null;

// ---------------------------------------------------------------------------
// 入口参数与依赖加载
// ---------------------------------------------------------------------------

function fail(message) {
  console.error("[golden-vectors] " + message);
  process.exit(1);
}

function parseArgs(argv) {
  const options = {};
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    const readValue = (name) => {
      if (token === "--" + name) {
        const value = argv[index + 1];
        if (value === undefined || value.startsWith("--")) fail("缺少 --" + name + " 的参数值");
        index += 1;
        return value;
      }
      if (token.startsWith("--" + name + "=")) return token.slice(("--" + name + "=").length);
      return null;
    };
    let value = readValue("repo");
    if (value !== null) {
      options.repo = value;
      continue;
    }
    value = readValue("out");
    if (value !== null) {
      options.out = value;
      continue;
    }
    fail("未知参数：" + token);
  }
  return options;
}

async function loadServices(repo) {
  const servicesDir = path.join(repo, "dist", "src", "services");
  const names = ["colors", "matcher", "packing", "declutter"];
  for (const name of names) {
    const file = path.join(servicesDir, name + ".js");
    if (!fs.existsSync(file)) {
      fail(
        "dist 不可用，缺少 " + file +
          "。请先在仓库里完成构建（本脚本不会执行构建、不会修改 dist）。",
      );
    }
  }
  const modules = {};
  for (const name of names) {
    modules[name] = await import(pathToFileURL(path.join(servicesDir, name + ".js")).href);
  }
  const colors = modules.colors;
  const matcher = modules.matcher;
  const packing = modules.packing;
  const declutter = modules.declutter;
  const missing = [];
  for (const key of ["palette", "nearest", "presetName", "color", "group", "status"]) {
    if (typeof colors[key] !== "function" && typeof colors[key] !== "object") missing.push("colors." + key);
  }
  for (const key of ["accessoryGroup", "compatible", "match", "scan"]) {
    if (typeof matcher[key] !== "function") missing.push("matcher." + key);
  }
  if (typeof packing.packing !== "function") missing.push("packing.packing");
  if (typeof declutter.declutter !== "function") missing.push("declutter.declutter");
  if (missing.length) fail("dist 服务导出不完整：" + missing.join("、"));
  return { colors, matcher, packing, declutter };
}

async function loadCulori(repo) {
  const packagePath = path.join(repo, "node_modules", "culori", "package.json");
  if (!fs.existsSync(packagePath)) {
    fail("未找到 " + packagePath + "，无法导入 culori 的 differenceCiede2000。");
  }
  let pkg;
  try {
    pkg = JSON.parse(fs.readFileSync(packagePath, "utf8"));
  } catch (error) {
    fail("culori package.json 读取失败：" + (error && error.message));
  }
  const root = pkg.exports && pkg.exports["."];
  const entry =
    typeof root === "string"
      ? root
      : (root && (root.import || root.default || root.require)) || pkg.module || pkg.main;
  if (!entry) fail("culori package.json 里找不到可用入口。");
  const culori = await import(
    pathToFileURL(path.join(repo, "node_modules", "culori", entry)).href
  );
  for (const key of ["differenceCiede2000", "parse", "formatHex"]) {
    if (typeof culori[key] !== "function") fail("culori 缺少导出 " + key + "。");
  }
  return culori;
}

// ---------------------------------------------------------------------------
// 形状转换：camelCase（Swift）↔ snake_case（JS 服务）
// ---------------------------------------------------------------------------

/**
 * 用真实的 `color()` 现算 `mappedPresetColor`。
 * 契约要求：`color()` 抛错时用预设色兜底，绝不留空。
 */
function colorValue(name, hex) {
  let resolved;
  try {
    resolved = svc.colors.color(name, hex === undefined ? undefined : hex);
  } catch {
    const preset = svc.colors.presetName(name) || "黑色";
    resolved = svc.colors.color(preset);
  }
  return {
    colorName: resolved.color_name,
    colorHex: resolved.color_hex,
    mappedPresetColor: resolved.mapped_preset_color,
  };
}

/** ColorValue（camel）→ colors.ts 期望的 Color（snake）。 */
function toJsColor(value) {
  return {
    color_name: value.colorName,
    color_hex: value.colorHex,
    mapped_preset_color: value.mappedPresetColor,
  };
}

function toJsItem(item) {
  return {
    id: item.id,
    style_type: item.styleType,
    fit: item.fit,
    color_name: item.colorName,
    color_hex: item.colorHex,
    mapped_preset_color: item.mappedPresetColor,
    layers: item.layers.slice(),
  };
}

function toJsSlot(engineSlot) {
  const out = {
    id: engineSlot.id,
    look_id: engineSlot.lookId,
    layer: engineSlot.layer,
    style_type: engineSlot.styleType,
    fit: engineSlot.fit,
    color_name: engineSlot.colorName,
    color_hex: engineSlot.colorHex,
    mapped_preset_color: engineSlot.mappedPresetColor,
  };
  // auto 不给键（undefined），missing 给 null，manual 给字符串。
  if (Object.hasOwn(engineSlot, "override")) out.override = engineSlot.override;
  return out;
}

/** JS 单品 → EEngineItem；createdAtMs 从 fixture 原对象取回。 */
function itemOut(jsItem, sourceById) {
  const source = sourceById ? sourceById.get(jsItem.id) : undefined;
  return {
    id: jsItem.id,
    styleType: jsItem.style_type,
    fit: jsItem.fit,
    layers: jsItem.layers.slice(),
    colorName: jsItem.color_name,
    colorHex: jsItem.color_hex,
    mappedPresetColor: jsItem.mapped_preset_color,
    createdAtMs: source ? source.createdAtMs : DEFAULT_CREATED_AT_MS,
  };
}

/** JS 槽位 → EEngineSlot；override 三态严格按约定输出。 */
function slotOut(jsSlot) {
  const out = {
    id: jsSlot.id,
    lookId: jsSlot.look_id,
    layer: jsSlot.layer,
    styleType: jsSlot.style_type,
    fit: jsSlot.fit,
    colorName: jsSlot.color_name,
    colorHex: jsSlot.color_hex,
    mappedPresetColor: jsSlot.mapped_preset_color,
  };
  if (Object.hasOwn(jsSlot, "override")) out.override = jsSlot.override;
  return out;
}

function sourceMap(items) {
  return new Map(items.map((item) => [item.id, item]));
}

/** 毫秒戳 → JS declutter 期望的 "YYYY-MM-DD HH:MM:SS"（UTC，整秒）。 */
function sqlSeconds(createdAtMs) {
  return new Date(createdAtMs).toISOString().replace("T", " ").slice(0, 19);
}

// ---------------------------------------------------------------------------
// fixture 构造助手
// ---------------------------------------------------------------------------

function layersOf(...values) {
  const wanted = new Set(values);
  for (const value of values) {
    if (!LAYER_ORDER.includes(value)) throw new Error("非法功能层：" + value);
  }
  return LAYER_ORDER.filter((layer) => wanted.has(layer));
}

/** 颜色简写：数组 [色名] 或 [色名, 十六进制]。 */
const C = {
  black: ["黑色"],
  darkGrey: ["深灰色"],
  lightGrey: ["浅灰色"],
  silver: ["银色"],
  white: ["白色"],
  offWhite: ["米白色"],
  beige: ["米色"],
  khaki: ["卡其色"],
  camel: ["驼色"],
  brown: ["深棕色"],
  navy: ["藏青色"],
  denim: ["牛仔蓝"],
  lightBlue: ["浅蓝色"],
  army: ["军绿色"],
  wine: ["酒红色"],
  // 自定义色：靠近预设但差一点（≤22 映射 / >22 不映射），以及完全自定义。
  customMapped: ["海蓝", "#114477"],
  customNull: ["冷红", "#e01020"],
  customNullNear: ["暖红", "#e21424"],
  customNullFar: ["玫紫", "#ff00ff"],
};

function item(id, styleType, layers, color, fit = "常规", createdAtMs = DEFAULT_CREATED_AT_MS) {
  const value = colorValue(color[0], color[1]);
  return {
    id,
    styleType,
    fit,
    layers: layersOf(...layers),
    colorName: value.colorName,
    colorHex: value.colorHex,
    mappedPresetColor: value.mappedPresetColor,
    createdAtMs,
  };
}

function slot(id, lookId, layer, styleType, color, options = {}) {
  const value = colorValue(color[0], color[1]);
  const result = {
    id,
    lookId,
    layer,
    styleType,
    fit: options.fit === undefined ? "常规" : options.fit,
    colorName: value.colorName,
    colorHex: value.colorHex,
    mappedPresetColor: value.mappedPresetColor,
  };
  if (Object.hasOwn(options, "override")) result.override = options.override;
  return result;
}

function cover(id) {
  return {
    id,
    thumbImagePath: "Media/thumbs/" + id + ".jpg",
    previewImagePath: "Media/previews/" + id + ".jpg",
  };
}

// ---------------------------------------------------------------------------
// 颜色段：palette / colorDeltaE / presetNameCases / colorCases / statusCases
// ---------------------------------------------------------------------------

function buildPalette() {
  return Object.entries(svc.colors.palette).map(([name, hex]) => ({ name, hex }));
}

/**
 * 30 组 ΔE 代表对：
 * - 15 组覆盖全部预设色（相邻/跨色组）；
 * - 近黑近白（含纯黑/纯白 100.0 基准）；
 * - 高饱和（红绿蓝品红橙）；
 * - Lab 色相跨 0°/360° 的品红↔红；
 * - d≈12（presetName 阈值）与 d≈22（mappedPresetColor 阈值）临界。
 */
const DELTA_PAIRS = [
  ["#26262a", "#fbfaf7"],
  ["#26262a", "#5b5c61"],
  ["#bdbcb8", "#fbfaf7"],
  ["#c4c6cc", "#bdbcb8"],
  ["#fbfaf7", "#ebe3d3"],
  ["#ebe3d3", "#d2bd9b"],
  ["#d2bd9b", "#ab9569"],
  ["#ab9569", "#b08256"],
  ["#b08256", "#5c4031"],
  ["#5c4031", "#26262a"],
  ["#2a3854", "#5f82aa"],
  ["#5f82aa", "#b4cbe2"],
  ["#b4cbe2", "#fbfaf7"],
  ["#6d7150", "#5c4031"],
  ["#762f39", "#26262a"],
  ["#000000", "#fbfaf7"],
  ["#000000", "#ffffff"],
  ["#fbfaf7", "#ffffff"],
  ["#26262a", "#111111"],
  ["#ff0000", "#00ff00"],
  ["#00ff00", "#00ffff"],
  ["#0000ff", "#ff00ff"],
  ["#ff8000", "#0000ff"],
  ["#ff0000", "#ff00ff"],
  ["#e01020", "#ff8fb1"],
  ["#8b00ff", "#ff00ff"],
  ["#701148", "#762f39"],
  ["#362069", "#2a3854"],
  ["#8e599a", "#5b5c61"],
  ["#976894", "#5b5c61"],
];

function buildColorDeltaE(delta) {
  return DELTA_PAIRS.map(([a, b]) => ({ a, b, expected: delta(a, b) }));
}

function buildPresetNameCases() {
  const inputs = [
    "军绿", // 中文同义词
    "军绿色", // 预设色名直取
    "灰色", // 同义词
    " 米 白 ", // 首尾与内部空白都要压缩
    "offWhite", // 英文别名（大小写不敏感）
    "米白色色", // 去尾部「色」后命中
    "橄榄绿", // 同义词
    "米白", // 同义词
    "#6d7150", // Hex：与预设色完全一致
    "#ebe3d3", // Hex：阈值内（d = 0）
    "#114477", // Hex：阈值内（映射到藏青色）
    "#701148", // Hex：d = 11.80，阈值内（<= 12）
    "#362069", // Hex：d = 12.20，阈值外（> 12）
    "zzz", // 无效串
    "", // 空串
  ];
  return inputs.map((input) => ({ input, expected: svc.colors.presetName(input) }));
}

function buildColorCases() {
  const entries = [
    ["米白色", null], // 预设色强制取标准 Hex
    ["黑色", "#abcdef"], // 预设色忽略传入 Hex
    ["海蓝", "#114477"], // 自定义色 6 位，落在 d<=22 内
    ["自定义边界内", "#8e599a"], // d = 21.80，阈值内（<= 22）
    ["自定义边界外", "#976894"], // d = 22.20，阈值外（> 22）
    ["海蓝", null], // 自定义色缺 Hex → 抛错
    ["自定义", "#12345"], // 位数不足 → 抛错
    ["自定义", "#gggggg"], // 非法十六进制 → 抛错
  ];
  return entries.map(([name, hex]) => {
    const entry = { name, hex };
    try {
      const value = svc.colors.color(name, hex === null ? undefined : hex);
      entry.expected = {
        colorName: value.color_name,
        colorHex: value.color_hex,
        mappedPresetColor: value.mapped_preset_color,
      };
    } catch {
      entry.expectedError = true;
    }
    return entry;
  });
}

function buildStatusCases() {
  const pairs = [
    [colorValue("米白色"), colorValue("白色")], // 同色组 → hit
    [colorValue("米色"), colorValue("卡其色")], // 同色组 → hit
    [colorValue("黑色"), colorValue("深灰色")], // 平替 → alt
    [colorValue("藏青色"), colorValue("牛仔蓝")], // 平替 → alt
    [colorValue("黑色"), colorValue("白色")], // 不同色组且非平替 → miss
    [colorValue("海蓝", "#e01020"), colorValue("海蓝", "#e01020")], // 无 mapped，同名 → hit
    [colorValue("冷红", "#e01020"), colorValue("暖红", "#e21424")], // 无 mapped，d<=12 → hit
    [colorValue("海蓝", "#e01020"), colorValue("黑色")], // 无 mapped 对预设 → miss
    [colorValue("冷红", "#e01020"), colorValue("玫紫", "#ff00ff")], // 无 mapped，d>12 → miss
  ];
  return pairs.map(([a, b]) => ({
    a,
    b,
    expected: svc.colors.status(toJsColor(a), toJsColor(b)),
  }));
}

// ---------------------------------------------------------------------------
// 匹配段：match（含 app.ts 同款 candidates 公式）
// ---------------------------------------------------------------------------

function matchCase(name, slots, items) {
  const jsSlots = slots.map(toJsSlot);
  const jsItems = items.map(toJsItem);
  const rows = svc.matcher.match(jsSlots, jsItems);
  const byId = sourceMap(items);
  const expected = rows.map((row) => ({
    slot: slotOut(row.slot),
    item: row.item ? itemOut(row.item, byId) : null,
    status: row.status,
    isEquivalent: row.isEquivalent,
    fitDifference: row.fitDifference,
    // 与 app.ts `/api/looks/:id` 完全一致：compatible 全量 + 是否被别的行占用。
    candidates: jsItems
      .filter((candidate) => svc.matcher.compatible(row.slot, candidate))
      .map((candidate) => ({
        id: candidate.id,
        occupied: rows.some((other) => other !== row && other.item && other.item.id === candidate.id),
      })),
  }));
  return { name, slots, items, expected };
}

function buildMatchCases() {
  const cases = [];

  // 1. 常规命中：三个槽位各拿一件。
  cases.push(
    matchCase(
      "常规命中",
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "bottom", "牛仔裤", C.denim),
        slot("s3", "looka", "shoes", "运动鞋", C.white),
      ],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i2", "牛仔裤", ["bottom"], C.denim),
        item("i3", "运动鞋", ["shoes"], C.white),
      ],
    ),
  );

  // 2. 平替分数落后于同色命中；唯一候选时状态仍是 alt。
  cases.push(
    matchCase(
      "平替与命中得分",
      [
        slot("s1", "looka", "inner", "T恤", C.black),
        slot("s2", "looka", "bottom", "长裤", C.black),
      ],
      [
        item("i1", "T恤", ["inner"], C.darkGrey),
        item("i2", "衬衫", ["inner"], C.black, "宽松"),
        item("i3", "长裤", ["bottom"], C.darkGrey),
      ],
    ),
  );

  // 3. 颜色全不匹配：候选池仍按 compatible 列出（app.ts 同款，不看 status）。
  cases.push(
    matchCase(
      "颜色不匹配无归属",
      [slot("s1", "looka", "inner", "T恤", C.wine)],
      [item("i1", "T恤", ["inner"], C.white), item("i2", "长裤", ["bottom"], C.wine)],
    ),
  );

  // 4. 手动指定命中：状态恒为 hit，等效/版型差按实际单品算。
  cases.push(
    matchCase(
      "手动指定命中",
      [slot("s1", "looka", "inner", "衬衫", C.white, { override: "i2" })],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i2", "衬衫", ["inner"], C.white, "宽松"),
      ],
    ),
  );

  // 5. 手动目标不兼容：回落到自动池，但因 override 非空仍报 hit。
  cases.push(
    matchCase(
      "手动目标不兼容回落",
      [slot("s1", "looka", "inner", "T恤", C.white, { override: "i3" })],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i3", "长裤", ["bottom"], C.white),
      ],
    ),
  );

  // 6. 缺失标记：不参与分配，候选池照列并标占用。
  cases.push(
    matchCase(
      "缺失标记不参与分配",
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "inner", "T恤", C.white, { override: null }),
      ],
      [item("i1", "T恤", ["inner"], C.white)],
    ),
  );

  // 7. 候选同分：稳定排序取单品数组靠前者。
  cases.push(
    matchCase(
      "候选同分取先入列",
      [slot("s1", "looka", "inner", "T恤", C.white)],
      [item("i1", "T恤", ["inner"], C.white), item("i2", "T恤", ["inner"], C.white)],
    ),
  );

  // 8. 池长并列：按槽位顺序依次占用，第二槽拿剩下的那件。
  cases.push(
    matchCase(
      "池长并列按槽位序",
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "inner", "T恤", C.white),
      ],
      [item("i1", "T恤", ["inner"], C.white), item("i2", "T恤", ["inner"], C.white)],
    ),
  );

  // 9. 一衣多穿：一件单品只能被一个槽位占用，其余落 miss。
  cases.push(
    matchCase(
      "一衣多穿只占一次",
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "inner", "T恤", C.white),
        slot("s3", "looka", "inner", "T恤", C.white),
      ],
      [item("i1", "T恤", ["inner"], C.white)],
    ),
  );

  // 10. 配饰部位：「皮带手表」算手表，皮带与手表互不兼容。
  cases.push(
    matchCase(
      "配饰部位优先手表",
      [
        slot("s1", "looka", "accessory", "皮带手表", C.black),
        slot("s2", "looka", "accessory", "皮带", C.black),
      ],
      [
        item("i1", "皮带", ["accessory"], C.black),
        item("i2", "手表", ["accessory"], C.black),
        item("i3", "皮带手表", ["accessory"], C.black),
      ],
    ),
  );

  // 11. 版型（30 分）优先于款式（200 分）。
  cases.push(
    matchCase(
      "版型优先于款式",
      [slot("s1", "looka", "inner", "衬衫", C.white, { fit: "宽松" })],
      [
        item("i1", "衬衫", ["inner"], C.white),
        item("i2", "T恤", ["inner"], C.white, "宽松"),
      ],
    ),
  );

  return cases;
}

// ---------------------------------------------------------------------------
// 添置段：scan 分桶
// ---------------------------------------------------------------------------

function needsCase(name, slots, items) {
  const jsSlots = slots.map(toJsSlot);
  const jsItems = items.map(toJsItem);
  const rows = svc.matcher.scan(jsSlots, jsItems);
  const expected = rows.map((row) => ({
    layer: row.layer,
    accessoryGroup: row.accessoryGroup,
    colorGroup: row.colorGroup,
    styleType: row.style_type,
    colorName: row.color_name,
    colorHex: row.color_hex,
    lookIds: row.lookIds.slice(),
    lookCount: row.lookCount,
  }));
  return { name, slots, items, expected };
}

function buildNeedsCases() {
  const cases = [];

  // 1. 基础分桶：同款缺品跨 look 累计，按 lookCount 降序。
  cases.push(
    needsCase(
      "基础缺失分组与计数",
      [
        slot("s1", "looka", "outer", "外套", C.wine),
        slot("s2", "lookb", "outer", "外套", C.wine),
        slot("s3", "lookc", "bottom", "长裤", C.army),
      ],
      [item("i1", "T恤", ["inner"], C.white)],
    ),
  );

  // 2. 配饰按部位分桶：同一色但部位不同不合并；lookIds 去重且保插入序。
  cases.push(
    needsCase(
      "配饰按部位分桶",
      [
        slot("s1", "looka", "accessory", "皮带", C.black),
        slot("s2", "lookb", "accessory", "皮带手表", C.black),
        slot("s3", "lookc", "accessory", "手表", C.black),
      ],
      [item("i1", "T恤", ["inner"], C.white)],
    ),
  );

  // 3. 自定义色组：无 mappedPresetColor 时用 custom:<色名>。
  cases.push(
    needsCase(
      "自定义色组",
      [
        slot("s1", "looka", "inner", "连衣裙", C.customNull),
        slot("s2", "lookb", "inner", "连衣裙", C.customNull),
      ],
      [item("i1", "长裤", ["bottom"], C.black)],
    ),
  );

  // 4. 缺失标记同样计入添置；同 look 里已有单品被别的槽位占用也落 miss。
  cases.push(
    needsCase(
      "缺失标记计入添置",
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "inner", "T恤", C.white, { override: null }),
      ],
      [item("i1", "T恤", ["inner"], C.white)],
    ),
  );

  return cases;
}

// ---------------------------------------------------------------------------
// 打包段：packing
// ---------------------------------------------------------------------------

function packingCase(name, season, nights, covers, slots, items) {
  const jsCovers = covers.map((entry) => ({
    id: entry.id,
    thumb_image_path: entry.thumbImagePath,
    preview_image_path: entry.previewImagePath,
  }));
  const jsSlots = slots.map(toJsSlot);
  const jsItems = items.map(toJsItem);
  const result = svc.packing.packing({ season, nights }, jsCovers, jsSlots, jsItems);
  const byId = sourceMap(items);
  return {
    name,
    season,
    nights,
    covers,
    slots,
    items,
    expected: {
      season: result.season,
      nights: result.nights,
      summary: {
        itemCount: result.summary.itemCount,
        lookCount: result.summary.lookCount,
      },
      items: result.items.map((row) => ({
        item: itemOut(row.item, byId),
        group: row.group,
        lookCount: row.lookCount,
        lookIds: row.lookIds.slice(),
      })),
      looks: result.looks.map((row) => ({
        id: row.id,
        thumbImagePath: row.thumb_image_path,
        previewImagePath: row.preview_image_path,
        counts: {
          hit: row.counts.hit,
          alt: row.counts.alt,
          miss: row.counts.miss,
        },
        itemIds: row.itemIds.slice(),
      })),
    },
  };
}

function buildPackingCases() {
  const cases = [];

  // 1. 完整三套：同款共用单品，lookCount/排序都有非平凡结果。
  cases.push(
    packingCase(
      "完整三套共用一件",
      "summer",
      2,
      [cover("looka"), cover("lookb"), cover("lookc")],
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "bottom", "长裤", C.denim),
        slot("s3", "lookb", "inner", "T恤", C.white),
        slot("s4", "lookb", "bottom", "长裤", C.black),
        slot("s5", "lookc", "inner", "T恤", C.white),
        slot("s6", "lookc", "bottom", "长裤", C.navy),
      ],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i2", "长裤", ["bottom"], C.denim),
        item("i3", "长裤", ["bottom"], C.black),
        item("i4", "长裤", ["bottom"], C.navy),
      ],
    ),
  );

  // 2. 残缺补足：整套不够时按 miss 少、覆盖率高的顺序补。
  cases.push(
    packingCase(
      "残缺补足按缺失排序",
      "summer",
      1,
      [cover("looka"), cover("lookb"), cover("lookc")],
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "bottom", "长裤", C.denim),
        slot("s3", "lookb", "inner", "T恤", C.white),
        slot("s4", "lookb", "bottom", "长裤", C.black),
        slot("s5", "lookc", "inner", "T恤", C.white),
        slot("s6", "lookc", "bottom", "长裤", C.denim),
        slot("s7", "lookc", "shoes", "运动鞋", C.white),
      ],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i2", "长裤", ["bottom"], C.denim),
      ],
    ),
  );

  // 3. 空季：没有封面也没有槽位。
  cases.push(packingCase("空季无封面", "winter", 3, [], [], []));

  // 4. 封面无单品被剔除：全 miss 与无槽位的封面都不进候选。
  cases.push(
    packingCase(
      "封面无单品剔除",
      "autumn",
      0,
      [cover("looka"), cover("lookb"), cover("lookc")],
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "lookb", "inner", "T恤", C.white),
      ],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i2", "长裤", ["bottom"], C.navy),
      ],
    ),
  );

  // 5. 共享单品优先：首套按共享数挑，之后按复用数，最后按 id 兜底。
  //    i5 是「外套+中间层」的多层单品，应归 outer 分组。
  cases.push(
    packingCase(
      "共享单品优先",
      "summer",
      2,
      [cover("looka"), cover("lookb"), cover("lookc")],
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "looka", "bottom", "长裤", C.denim),
        slot("s3", "lookb", "inner", "T恤", C.white),
        slot("s4", "lookb", "bottom", "长裤", C.black),
        slot("s5", "lookc", "inner", "T恤", C.white),
        slot("s6", "lookc", "bottom", "长裤", C.denim),
        slot("s7", "lookc", "shoes", "运动鞋", C.white),
        slot("s8", "lookc", "outer", "外套", C.black),
      ],
      [
        item("i1", "T恤", ["inner"], C.white),
        item("i2", "长裤", ["bottom"], C.denim),
        item("i3", "长裤", ["bottom"], C.black),
        item("i4", "运动鞋", ["shoes"], C.white),
        item("i5", "外套", ["outer", "mid"], C.black),
      ],
    ),
  );

  // 6. 夜数归零：target 至少 1，按 id 兜底取一套。
  cases.push(
    packingCase(
      "夜数归零只带一套",
      "summer",
      0,
      [cover("looka"), cover("lookb")],
      [
        slot("s1", "looka", "inner", "T恤", C.white),
        slot("s2", "lookb", "inner", "T恤", C.black),
      ],
      [item("i1", "T恤", ["inner"], C.white), item("i2", "T恤", ["inner"], C.black)],
    ),
  );

  return cases;
}

// ---------------------------------------------------------------------------
// 断舍离段：declutter
// ---------------------------------------------------------------------------

function declutterCase(name, totalLooks, nowMs, slots, items) {
  const jsSlots = slots.map(toJsSlot);
  const jsItems = items.map((entry) => ({
    ...toJsItem(entry),
    created_at: sqlSeconds(entry.createdAtMs),
  }));
  const outcome = svc.declutter.declutter(totalLooks, jsSlots, jsItems, nowMs);
  const byId = sourceMap(items);
  return {
    name,
    totalLooks,
    nowMs,
    slots,
    items,
    expected: {
      coldStart: outcome.coldStart,
      totalLooks: outcome.totalLooks,
      minLooksRequired: outcome.minLooksRequired,
      items: outcome.items.map((row) => itemOut(row, byId)),
    },
  };
}

function buildDeclutterCases() {
  const cases = [];

  const now = DECLUTTER_NOW_MS;
  const exact14d = now - 14 * DAY_MS; // 整 14 天：要入选
  const oneSecondInside = exact14d + 1000; // 14 天差 1 秒：受保护
  const oneDayOld = exact14d - DAY_MS; // 更旧
  const tenDaysOld = now - 10 * DAY_MS; // 不足 14 天
  const oldBase = now - 17 * DAY_MS; // 断舍离用例统一旧时间

  // 1. 冷启动：总搭配 < 5 时一律不判闲置。
  cases.push(
    declutterCase("冷启动不判闲置", 4, now, [], [
      item("i1", "T恤", ["inner"], C.white, "常规", oldBase),
      item("i2", "长裤", ["bottom"], C.black, "常规", oldBase),
    ]),
  );

  // 2. 14 天边界：整 14 天入选，差 1 秒受保护，新于 14 天一律不动。
  cases.push(
    declutterCase("十四天边界", 8, now, [], [
      item("i1", "T恤", ["inner"], C.white, "常规", oneDayOld),
      item("i2", "衬衫", ["inner"], C.offWhite, "常规", exact14d),
      item("i3", "长裤", ["bottom"], C.black, "常规", oneSecondInside),
      item("i4", "运动鞋", ["shoes"], C.white, "常规", tenDaysOld),
    ]),
  );

  // 3. manual/missing 语义：manual 只保住指定 id，missing 一件都保不住。
  cases.push(
    declutterCase(
      "手动与缺失覆盖语义",
      8,
      now,
      [
        slot("s1", "looka", "inner", "T恤", C.white, { override: "i1" }),
        slot("s2", "looka", "inner", "T恤", C.white, { override: null }),
        slot("s3", "looka", "bottom", "长裤", C.black),
      ],
      [
        item("i1", "T恤", ["inner"], C.white, "常规", oldBase),
        item("i2", "T恤", ["inner"], C.white, "常规", oldBase),
        item("i3", "衬衫", ["inner"], C.black, "常规", oldBase),
      ],
    ),
  );

  // 4. 两件同款白 T：auto 槽位不消耗单品，两件都被保护。
  cases.push(
    declutterCase(
      "同款白T双件受保护",
      8,
      now,
      [slot("s1", "looka", "inner", "T恤", C.white)],
      [
        item("i1", "T恤", ["inner"], C.white, "常规", oldBase),
        item("i2", "T恤", ["inner"], C.white, "常规", oldBase),
        item("i3", "T恤", ["inner"], C.black, "常规", oldBase),
      ],
    ),
  );

  // 5. 平替与不兼容：alt 算在用，层不兼容或颜色 miss 才算闲置。
  cases.push(
    declutterCase(
      "平替算在用",
      8,
      now,
      [slot("s1", "looka", "inner", "T恤", C.black)],
      [
        item("i1", "T恤", ["inner"], C.darkGrey, "常规", oldBase),
        item("i2", "T恤", ["inner"], C.white, "常规", oldBase - 1000),
        item("i3", "长裤", ["bottom"], C.white, "常规", oldBase),
      ],
    ),
  );

  // 6. 排序：createdAtMs 升序，同刻按 fixture 内输入顺序。
  cases.push(
    declutterCase("闲置排序与同刻并列", 8, now, [], [
      item("i1", "T恤", ["inner"], C.white, "常规", oldBase),
      item("i2", "衬衫", ["inner"], C.white, "常规", oldBase),
      item("i3", "长裤", ["bottom"], C.black, "常规", oldBase - 1000),
      item("i4", "运动鞋", ["shoes"], C.white, "常规", oldBase + 1000),
    ]),
  );

  // 7. manual 不看层：手动指向的单品即使层不匹配也受保护。
  cases.push(
    declutterCase(
      "手动保护不看层",
      8,
      now,
      [slot("s1", "looka", "bottom", "长裤", C.white, { override: "i1" })],
      [
        item("i1", "T恤", ["inner"], C.white, "常规", oldBase),
        item("i2", "长裤", ["bottom"], C.white, "常规", oldBase),
      ],
    ),
  );

  return cases;
}

// ---------------------------------------------------------------------------
// 校验与输出
// ---------------------------------------------------------------------------

const MINIMUMS = {
  colorDeltaE: 30,
  presetNameCases: 10,
  colorCases: 6,
  statusCases: 6,
  matchCases: 6,
  needsCases: 3,
  packingCases: 4,
  declutterCases: 4,
};

function checkId(id) {
  if (typeof id !== "string" || !/^[a-z0-9]+$/.test(id) || /^[0-9]+$/.test(id)) {
    throw new Error("非法 id（只能小写字母数字且不能纯数字）：" + id);
  }
}

function validateGolden(golden) {
  if (golden.schemaVersion !== SCHEMA_VERSION) throw new Error("schemaVersion 必须为 1");
  if (golden.generatedBy !== GENERATED_BY) throw new Error("generatedBy 与契约不符");
  if (golden.palette.length !== 15) throw new Error("palette 必须为 15 个预设色");
  for (const [key, minimum] of Object.entries(MINIMUMS)) {
    if (!Array.isArray(golden[key]) || golden[key].length < minimum) {
      throw new Error(key + " 数量不足（底线 " + minimum + "）");
    }
  }
  for (const pair of golden.colorDeltaE) {
    if (!/^#[0-9a-f]{6}$/.test(pair.a) || !/^#[0-9a-f]{6}$/.test(pair.b)) {
      throw new Error("colorDeltaE 只能使用 6 位小写 Hex：" + JSON.stringify(pair));
    }
    if (typeof pair.expected !== "number" || !Number.isFinite(pair.expected)) {
      throw new Error("colorDeltaE.expected 必须是有限数值：" + JSON.stringify(pair));
    }
  }
  for (const entry of golden.presetNameCases) {
    if (typeof entry.input !== "string") throw new Error("presetNameCases.input 必须是字符串");
    if (!Object.hasOwn(entry, "expected")) throw new Error("presetNameCases 缺少 expected");
  }
  for (const entry of golden.colorCases) {
    if (entry.expectedError) {
      if (Object.hasOwn(entry, "expected")) throw new Error("expectedError 的 colorCases 不应带 expected");
    } else if (!entry.expected || typeof entry.expected.colorHex !== "string") {
      throw new Error("colorCases 缺少 expected：" + JSON.stringify(entry));
    }
  }
  for (const entry of golden.statusCases) {
    if (!entry.a || !entry.b || !Object.hasOwn(entry, "expected")) {
      throw new Error("statusCases 结构不完整：" + JSON.stringify(entry));
    }
  }
  const caseGroups = ["matchCases", "needsCases", "packingCases", "declutterCases"];
  for (const group of caseGroups) {
    for (const testCase of golden[group]) {
      if (typeof testCase.name !== "string" || !testCase.name) throw new Error(group + " 用例缺少 name");
      for (const entry of testCase.slots) checkId(entry.id);
      for (const entry of testCase.items) checkId(entry.id);
    }
  }
  for (const testCase of golden.packingCases) {
    for (const entry of testCase.covers) checkId(entry.id);
    if (typeof testCase.season !== "string" || !Number.isInteger(testCase.nights)) {
      throw new Error("packingCases 缺 season/nights");
    }
  }
  for (const testCase of golden.matchCases) {
    for (const row of testCase.expected) {
      if (!row.slot || typeof row.status !== "string") throw new Error("matchCases.expected 结构不完整");
      if (!Array.isArray(row.candidates)) throw new Error("matchCases.expected 缺 candidates");
      for (const candidate of row.candidates) checkId(candidate.id);
    }
  }
  for (const testCase of golden.declutterCases) {
    if (!Number.isInteger(testCase.totalLooks) || !Number.isInteger(testCase.nowMs)) {
      throw new Error("declutterCases 缺 totalLooks/nowMs");
    }
    for (const entry of testCase.items) {
      if (entry.createdAtMs % 1000 !== 0) {
        throw new Error("declutterCases.createdAtMs 必须整秒：" + entry.id);
      }
    }
  }
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  const repo = path.resolve(options.repo === undefined ? path.join(SCRIPT_DIR, "..", "..") : options.repo);
  const outPath = path.resolve(
    options.out === undefined ? path.join(repo, "ios", "OOTDTests", "Fixtures", "golden.json") : options.out,
  );

  svc = await loadServices(repo);
  const culori = await loadCulori(repo);
  const delta = culori.differenceCiede2000();

  const golden = {
    schemaVersion: SCHEMA_VERSION,
    generatedBy: GENERATED_BY,
    palette: buildPalette(),
    colorDeltaE: buildColorDeltaE(delta),
    presetNameCases: buildPresetNameCases(),
    colorCases: buildColorCases(),
    statusCases: buildStatusCases(),
    matchCases: buildMatchCases(),
    needsCases: buildNeedsCases(),
    packingCases: buildPackingCases(),
    declutterCases: buildDeclutterCases(),
  };

  validateGolden(golden);

  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  const text = JSON.stringify(golden, null, 2) + "\n";
  fs.writeFileSync(outPath, text, "utf8");

  console.log("palette: " + golden.palette.length);
  console.log("colorDeltaE: " + golden.colorDeltaE.length);
  console.log("presetNameCases: " + golden.presetNameCases.length);
  console.log("colorCases: " + golden.colorCases.length);
  console.log("statusCases: " + golden.statusCases.length);
  console.log("matchCases: " + golden.matchCases.length);
  console.log("needsCases: " + golden.needsCases.length);
  console.log("packingCases: " + golden.packingCases.length);
  console.log("declutterCases: " + golden.declutterCases.length);
  console.log("out: " + outPath);
}

main().catch((error) => {
  fail((error && error.stack) || String(error));
});