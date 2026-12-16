import test from "node:test";
import assert from "node:assert/strict";
import { color, presetName, status, palette } from "../src/services/colors.js";
test("15 色全部 225 种组合双向一致", () => {
  const names = Object.keys(palette);
  assert.equal(names.length, 15);
  const hits = [
    "白色 米白色",
    "米色 卡其色",
    "驼色 深棕色",
    "浅灰色 银色",
    "浅蓝色 牛仔蓝",
  ];
  const alts = ["黑色 深灰色", "米白色 米色", "卡其色 驼色", "藏青色 牛仔蓝"];
  for (const a of names)
    for (const b of names) {
      const pair = (p: string) => p === a + " " + b || p === b + " " + a;
      assert.equal(
        status(color(a), color(b)),
        a === b || hits.some(pair) ? "hit" : alts.some(pair) ? "alt" : "miss",
        a + b,
      );
    }
});
test("自定义吸附、极端颜色隔离与近色", () => {
  const neon = color("荧光绿", "#00ff00");
  assert.equal(color("夜", "#262629").mapped_preset_color, "黑色");
  assert.equal(neon.mapped_preset_color, null);
  assert.equal(status(neon, color("草", "#00ff10")), "hit");
  assert.equal(status(neon, color("荧光绿", "#ff00ff")), "hit");
  assert.equal(status(neon, color("军绿色")), "miss");
  assert.equal(status(neon, color("品红", "#ff00ff")), "miss");
  assert.throws(() => color("自定义", "red"));
});
test("非预设色名按同义词或色值归一", () => {
  assert.equal(presetName("军绿色"), "军绿色");
  assert.equal(presetName("军绿"), "军绿色");
  assert.equal(presetName("橄榄绿"), "军绿色");
  assert.equal(presetName("灰绿色"), "军绿色");
  assert.equal(presetName("棕色"), "深棕色");
  assert.equal(presetName("藏青"), "藏青色");
  assert.equal(presetName("olive"), "军绿色");
  assert.equal(presetName("#6d7150"), "军绿色");
  assert.equal(presetName("紫色"), null);
  assert.equal(presetName("  "), null);
});
