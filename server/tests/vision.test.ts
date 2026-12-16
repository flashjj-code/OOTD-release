import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import sharp from "sharp";
import { recognize } from "../src/services/vision.js";
type Result = Awaited<ReturnType<typeof recognize>>;
const sample = () =>
  sharp({ create: { width: 32, height: 32, channels: 3, background: "white" } })
    .png()
    .toBuffer();
/** 起一个只回一种识别结果的假 Vision 网关。 */
async function mock(t: TestContext, content: object) {
  const server = createServer((req, res) => {
    res.setHeader("Content-Type", "application/json");
    res.end(
      JSON.stringify({
        choices: [{ message: { content: JSON.stringify(content) } }],
      }),
    );
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => void server.close());
  const { port } = server.address() as { port: number };
  return {
    enabled: true,
    key: "",
    model: "fake",
    baseUrl: "http://127.0.0.1:" + port + "/v1",
    season: "summer",
  };
}
function piece(result: Result) {
  if (!result || !("layers" in result)) assert.fail("识别结果被整单丢弃");
  return result;
}
function look(result: Result) {
  if (!result || !("slots" in result)) assert.fail("套装识别结果被整单丢弃");
  return result;
}
test("AI 返回非预设色名时仍保留功能层与款式", async (t) => {
  const config = await mock(t, {
    layers: ["bottom"],
    style_type: "工装裤",
    fit: "宽松",
    color_name: "橄榄绿",
  });
  const result = piece(await recognize(config, await sample(), false));
  assert.deepEqual(result.layers, ["bottom"]);
  assert.equal(result.style_type, "工装裤");
  assert.equal(result.fit, "宽松");
  assert.equal(result.color_name, "军绿色");
});
test("灰绿等非预设色名也归一到预设色", async (t) => {
  const config = await mock(t, {
    layers: ["outer", "mid"],
    style_type: "工装外套",
    fit: "直筒",
    color_name: "灰绿色",
  });
  const result = piece(await recognize(config, await sample(), false));
  assert.equal(result.color_name, "军绿色");
  assert.deepEqual(result.layers, ["outer", "mid"]);
  assert.equal(result.fit, "直筒");
});
test("完全无法归一的自定义色名也不丢弃整单", async (t) => {
  const config = await mock(t, {
    layers: ["inner"],
    style_type: "T 恤",
    fit: "修身",
    color_name: "紫罗兰",
  });
  const result = piece(await recognize(config, await sample(), false));
  assert.equal(result.color_name, "紫罗兰");
  assert.equal(result.style_type, "T 恤");
  assert.equal(result.fit, "修身");
  assert.deepEqual(result.layers, ["inner"]);
});
test("套装识别里的非预设色名同样保留", async (t) => {
  const config = await mock(t, {
    season: "summer",
    slots: [
      {
        layer: "inner",
        style_type: "Polo 衫",
        fit: "常规",
        color_name: "橄榄绿",
      },
      { layer: "bottom", style_type: "休闲裤", fit: "宽松", color_name: "卡其" },
    ],
  });
  const result = look(await recognize(config, await sample(), true));
  assert.deepEqual(
    result.slots.map((s) => s.color_name),
    ["军绿色", "卡其色"],
  );
  assert.equal(result.season, "summer");
});

test("一图多衣拒绝模型越界框", async (t) => {
  const config = await mock(t, {
    pieces: [
      {
        style_type: "衬衫",
        fit: "宽松",
        color_name: "黑色",
        layers: ["mid"],
        bbox: [0.5, 0, 0.6, 1],
      },
    ],
  });
  assert.equal(await recognize(config, await sample(), "multi"), null);
});
