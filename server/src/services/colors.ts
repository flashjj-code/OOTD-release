import { differenceCiede2000, formatHex, parse } from "culori";
export const palette: Record<string, string> = {
  黑色: "#26262a",
  深灰色: "#5b5c61",
  浅灰色: "#bdbcb8",
  银色: "#c4c6cc",
  白色: "#fbfaf7",
  米白色: "#ebe3d3",
  米色: "#d2bd9b",
  卡其色: "#ab9569",
  驼色: "#b08256",
  深棕色: "#5c4031",
  藏青色: "#2a3854",
  牛仔蓝: "#5f82aa",
  浅蓝色: "#b4cbe2",
  军绿色: "#6d7150",
  酒红色: "#762f39",
};
const groups: Record<string, string> = {
  白色: "白色系",
  米白色: "白色系",
  米色: "米卡其系",
  卡其色: "米卡其系",
  驼色: "棕驼系",
  深棕色: "棕驼系",
  银色: "浅灰色",
  浅蓝色: "蓝色系",
  牛仔蓝: "蓝色系",
};
const alternatives = [
  ["黑色", "深灰色"],
  ["米白色", "米色"],
  ["卡其色", "驼色"],
  ["藏青色", "牛仔蓝"],
];
const delta = differenceCiede2000();
export function nearest(hex: string) {
  return Object.keys(palette)
    .map((name) => ({ name, d: delta(hex, palette[name]) }))
    .sort((a, b) => a.d - b.d)[0];
}
/** 模型/用户可能给出的非预设色名，归一到 15 色表里最接近的一个。 */
const aliases: Record<string, string> = {
  黑: "黑色",
  纯黑: "黑色",
  炭黑: "黑色",
  灰: "深灰色",
  灰色: "深灰色",
  中灰: "深灰色",
  炭灰: "深灰色",
  深灰: "深灰色",
  浅灰: "浅灰色",
  淡灰: "浅灰色",
  银灰: "浅灰色",
  银: "银色",
  金属色: "银色",
  白: "白色",
  纯白: "白色",
  米白: "米白色",
  奶白: "米白色",
  象牙白: "米白色",
  珍珠白: "米白色",
  米: "米色",
  杏色: "米色",
  裸色: "米色",
  卡其: "卡其色",
  沙色: "卡其色",
  驼: "驼色",
  焦糖色: "驼色",
  浅棕: "驼色",
  棕: "深棕色",
  棕色: "深棕色",
  褐色: "深棕色",
  咖啡色: "深棕色",
  咖色: "深棕色",
  巧克力色: "深棕色",
  藏蓝: "藏青色",
  藏青: "藏青色",
  海军蓝: "藏青色",
  深蓝: "藏青色",
  宝蓝: "藏青色",
  牛仔: "牛仔蓝",
  水洗蓝: "牛仔蓝",
  蓝: "牛仔蓝",
  蓝色: "牛仔蓝",
  浅蓝: "浅蓝色",
  天蓝: "浅蓝色",
  淡蓝: "浅蓝色",
  冰蓝: "浅蓝色",
  军绿: "军绿色",
  橄榄绿: "军绿色",
  橄榄色: "军绿色",
  灰绿: "军绿色",
  灰绿色: "军绿色",
  墨绿: "军绿色",
  墨绿色: "军绿色",
  草绿: "军绿色",
  深绿: "军绿色",
  森林绿: "军绿色",
  绿: "军绿色",
  绿色: "军绿色",
  酒红: "酒红色",
  暗红: "酒红色",
  枣红: "酒红色",
  深红: "酒红色",
  勃艮第红: "酒红色",
  红: "酒红色",
  红色: "酒红色",
  black: "黑色",
  grey: "深灰色",
  gray: "深灰色",
  silver: "银色",
  white: "白色",
  ivory: "米白色",
  offwhite: "米白色",
  beige: "米色",
  khaki: "卡其色",
  camel: "驼色",
  brown: "深棕色",
  navy: "藏青色",
  denim: "牛仔蓝",
  blue: "牛仔蓝",
  lightblue: "浅蓝色",
  olive: "军绿色",
  armygreen: "军绿色",
  wine: "酒红色",
  burgundy: "酒红色",
  red: "酒红色",
};
const byAlias = new Map(
  Object.entries(aliases).map(([alias, name]) => [
    alias.trim().replace(/\s+/g, "").toLowerCase(),
    name,
  ]),
);
/** 预设色名直接返回；否则先查同义词，再试 CSS 色值；都不行返回 null。 */
export function presetName(input: string) {
  const raw = input.trim().replace(/\s+/g, "");
  if (!raw) return null;
  for (const key of [raw, raw + "色", raw.replace(/色$/, "")]) {
    const hit = Object.hasOwn(palette, key)
      ? key
      : byAlias.get(key.toLowerCase());
    if (hit) return hit;
  }
  const parsed = parse(raw);
  if (!parsed) return null;
  const near = nearest(formatHex(parsed));
  return near.d <= 12 ? near.name : null;
}
export function color(name: string, hex?: string) {
  const preset = Object.hasOwn(palette, name);
  const color_hex = preset ? palette[name] : hex;
  if (!color_hex || !/^#[a-f0-9]{6}$/i.test(color_hex)) throw Error("颜色无效");
  const n = nearest(color_hex);
  return {
    color_name: name,
    color_hex,
    mapped_preset_color: n.d <= 22 ? n.name : null,
  };
}
type Color = ReturnType<typeof color>;
export function group(c: Color) {
  const p = c.mapped_preset_color;
  return p ? (groups[p] ?? p) : "custom:" + c.color_name;
}
export function status(a: Color, b: Color) {
  const x = a.mapped_preset_color,
    y = b.mapped_preset_color;
  if (!x || !y)
    return x === y &&
      (a.color_name === b.color_name || delta(a.color_hex, b.color_hex) <= 12)
      ? "hit"
      : "miss";
  if (group(a) === group(b)) return "hit";
  return alternatives.some((pair) => pair.includes(x) && pair.includes(y))
    ? "alt"
    : "miss";
}
