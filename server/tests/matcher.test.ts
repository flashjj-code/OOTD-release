import test from "node:test";
import assert from "node:assert/strict";
import { match, scan, accessoryGroup } from "../src/services/matcher.js";
import { color } from "../src/services/colors.js";
const slot = (
  layer = "bottom",
  style_type = "半身裙",
  name = "米色",
  id = "a",
  look_id = "l",
) => ({ layer, style_type, ...color(name), fit: "阔腿", id, look_id });
const item = (
  layers = ["bottom"],
  style_type = "休闲裤",
  name = "米色",
  id = "x",
) => ({ layers, style_type, ...color(name), fit: "修身", id });
test("裙裤等价及版型标签", () => {
  const [m] = match([slot()], [item()]);
  assert.equal(m.status, "hit");
  assert.ok(m.isEquivalent && m.fitDifference);
});
test("中层跨款与内搭隔离", () => {
  const s = slot("mid", "针织衫", "酒红色");
  assert.equal(match([s], [item(["mid"], "卫衣", "酒红色")])[0].status, "hit");
  assert.equal(
    match([s], [item(["inner"], "卫衣", "酒红色")])[0].status,
    "miss",
  );
});
test("配饰含自定义款式防串位", () => {
  for (const name of ["黑色", "深灰色"])
    assert.equal(
      match(
        [slot("accessory", "腰带", "黑色")],
        [item(["accessory"], "棒球帽", name)],
      )[0].status,
      "miss",
    );
  assert.equal(accessoryGroup("皮带"), "waist");
  assert.notEqual(accessoryGroup("发夹"), accessoryGroup("头花"));
});
test("多层不复用、手选优先、主动标缺", () => {
  const a = slot("inner", "衬衫", "白色"),
    b = { ...a, id: "b", layer: "mid" };
  const i = item(["mid", "inner"], "衬衫", "白色");
  assert.equal(match([a, b], [i]).filter((m) => m.item).length, 1);
  assert.deepEqual(
    match([a, { ...b, override: i.id }], [i]).map((m) => m.status),
    ["miss", "hit"],
  );
  assert.equal(match([{ ...a, override: null }], [i])[0].status, "miss");
  assert.equal(
    match([a, b], [i, { ...i, id: "y", layers: ["inner"] }])[0].item?.id,
    "y",
  );
});
test("扫描按套去重降序", () => {
  const a = slot();
  assert.deepEqual(
    scan([slot("mid"), a, { ...a, id: "b" }, { ...a, look_id: "l2" }], []).map(
      (b) => b.lookCount,
    ),
    [2, 1],
  );
});
test("200 件、100 套耗时", () => {
  const items = Array.from({ length: 200 }, (_, i) =>
    item(["bottom"], "裤", "米色", String(i)),
  );
  const slots = Array.from({ length: 1000 }, (_, i) =>
    slot("bottom", "裙", "米色", String(i), String(i % 100)),
  );
  const start = performance.now();
  match(slots.slice(0, 10), items);
  const mid = performance.now();
  scan(slots, items);
  const end = performance.now();
  console.log("详情与扫描耗时 ms", mid - start, end - mid);
  assert.ok(mid - start < 1000 && end - mid < 2000);
});
test("候选分值依次考虑颜色、款式和版型", () => {
  const s = slot("mid", "针织衫", "黑色");
  const alt = { ...item(["mid"], "针织衫", "深灰色", "alt"), fit: s.fit };
  const other = { ...item(["mid"], "开衫", "黑色", "other"), fit: s.fit };
  const same = item(["mid"], "针织衫", "黑色", "same");
  assert.equal(match([s], [alt, other, same])[0].item?.id, "same");
  assert.equal(
    match([s], [same, { ...same, id: "fit", fit: s.fit }])[0].item?.id,
    "fit",
  );
});
test("配饰同部位同义词互通，不同部位隔离", () => {
  const status = (want: string, have: string) =>
    match(
      [slot("accessory", want, "黑色")],
      [item(["accessory"], have, "黑色")],
    )[0].status;
  for (const [a, b] of [
    ["皮带", "细腰带"],
    ["太阳镜", "墨镜"],
    ["眼镜", "墨镜"],
    ["贝雷帽", "棒球帽"],
    ["皮手套", "手套"],
    ["披肩", "围巾"],
    ["项链", "吊坠"],
    ["耳钉", "耳环"],
    ["手镯", "手链"],
    ["素圈戒指", "戒指"],
  ])
    assert.equal(status(a, b), "hit", a + "↔" + b);
  for (const [a, b] of [
    ["项链", "耳环"],
    ["耳钉", "手链"],
    ["手链", "戒指"],
    ["皮带", "皮带手表"],
    ["手套", "手链"],
    ["帽子", "围巾"],
  ])
    assert.equal(status(a, b), "miss", a + "↔" + b);
});
