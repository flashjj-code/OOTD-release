import { declutter } from "../src/services/declutter.js";
import { color } from "../src/services/colors.js";
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import {
  mkdtempSync,
  rmSync,
  readdirSync,
  existsSync,
  writeFileSync,
  utimesSync,
  cpSync,
  readFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import sharp from "sharp";
import { create } from "../src/app.js";
import { Imgly, Queue, type CutoutProvider } from "../src/services/cutout.js";
import { foreground, settings, recognize } from "../src/services/vision.js";
import { setTimeout as delay } from "node:timers/promises";
import { createServer } from "node:http";
const garment = {
  style_type: "丝绒开衫",
  color_name: "夜色",
  color_hex: "#26262a",
  layers: ["outer", "mid"],
};
const sample = () =>
  sharp({ create: { width: 64, height: 80, channels: 3, background: "white" } })
    .png()
    .toBuffer();
function setup(
  t: TestContext,
  provider: CutoutProvider = { run: async () => null },
) {
  const root = mkdtempSync(join(tmpdir(), "ootd-"));
  const ctx = create(root, provider);
  settings(ctx.db).update({ enabled: false }, true);
  t.after(() => {
    ctx.db.close();
    rmSync(root, { recursive: true, force: true, maxRetries: 3 });
  });
  const req = (url: string, method = "GET", data?: object) =>
    ctx.app.request("/api/" + url, {
      method,
      body: data instanceof FormData ? data : JSON.stringify(data),
      headers:
        data instanceof FormData ? {} : { "Content-Type": "application/json" },
    });
  async function upload(kind = "wardrobe") {
    const form = new FormData();
    form.set("file", new File([new Uint8Array(await sample())], "sample.png"));
    const res = await req(kind + "/analyze", "POST", form);
    assert.equal(res.status, 201);
    return res.json();
  }
  async function save(look = false) {
    const kind = look ? "looks" : "wardrobe",
      { draftId } = await upload(kind);
    const { layers, ...piece } = garment;
    const data = look
      ? {
          season: "winter",
          slots: ["mid", "outer"].map((layer) => ({ ...piece, layer })),
        }
      : garment;
    assert.equal((await req(kind, "POST", { draftId, ...data })).status, 201);
    return draftId;
  }
  return { ...ctx, root, req, upload, save };
}
test("WAL 外键、编辑、删衣恢复和主动标缺", async (t) => {
  const { db, req, save } = setup(t);
  assert.equal(db.pragma("foreign_keys", { simple: true }), 1);
  assert.equal(db.pragma("journal_mode", { simple: true }), "wal");
  const a = await save(),
    b = await save(),
    id = await save(true);
  const detail = async () => (await (await req("looks/" + id)).json()).matches;
  const [m, n] = await detail();
  const path = (id: string) => "slots/" + id + "/override";
  assert.equal(
    (await req(path(m.slot.id), "PUT", { wardrobe_item_id: a })).status,
    204,
  );
  assert.equal(
    (await req(path(n.slot.id), "PUT", { wardrobe_item_id: a })).status,
    409,
  );
  await req(path(n.slot.id), "PUT", { wardrobe_item_id: null });
  assert.equal((await detail())[0].item.id, a);
  await req("wardrobe/" + a, "DELETE");
  const [one, two] = await detail();
  assert.equal(one.item.id, b);
  assert.equal(two.item, null);
  assert.equal(two.slot.override, null);
  assert.deepEqual(
    await (await req("shopping/scan", "POST", { season: "summer" })).json(),
    [],
  );
  assert.equal(
    (await (await req("shopping/scan", "POST", { season: "winter" })).json())[0]
      .lookCount,
    1,
  );
  assert.equal(
    (await req("wardrobe/" + b, "PUT", { ...garment, layers: [] })).status,
    400,
  );
  assert.equal(
    (await req("looks/" + id, "PATCH", { season: "summer" })).status,
    200,
  );
  assert.deepEqual(db.pragma("foreign_key_check"), []);
});
test("放弃草稿、超期清理与无效确认回滚", async (t) => {
  const { req, root, upload, media } = setup(t);
  const dir = join(root, "uploads/tmp"),
    { draftId } = await upload();
  assert.equal((await req("wardrobe", "POST", { draftId })).status, 400);
  const old = join(dir, "old");
  writeFileSync(old, "x");
  utimesSync(old, 0, 0);
  media.clean();
  assert.equal(readdirSync(dir).length, 3);
  await req("drafts/" + draftId, "DELETE");
  assert.deepEqual(readdirSync(dir), []);
});
test("进程超时后沿用预览，不猜色仍可确认", async (t) => {
  const { upload, req } = setup(t, new Imgly(1));
  const { draftId } = await upload();
  for (let i = 0; i < 50; i++) {
    const d = await (await req("drafts/" + draftId)).json();
    if (!d.recognizing) {
      assert.equal(d.suggestion, null);
      assert.equal(d.cutout_status, "fallback");
      assert.equal(
        (await req("wardrobe", "POST", { draftId, ...garment })).status,
        201,
      );
      return;
    }
    await delay(20);
  }
  assert.fail("timeout");
});
test("队列串行，失败后继续", async () => {
  let active = 0,
    peak = 0;
  const q = new Queue({
    async run() {
      peak = Math.max(++active, peak);
      await delay(5);
      active--;
      throw Error();
    },
  });
  await Promise.all(
    Array.from({ length: 6 }, () => q.add(Buffer.alloc(0), () => true)),
  );
  assert.equal(peak, 1);
});
test("只取透明前景，原图与全透明均无色", async () => {
  const png = (rgba: number[]) =>
    sharp(Buffer.from(rgba), { raw: { width: 2, height: 1, channels: 4 } })
      .png()
      .toBuffer();
  assert.equal(await foreground(await sample()), null);
  assert.equal(await foreground(await png([0, 0, 0, 0, 0, 0, 0, 0])), null);
  assert.equal(
    await foreground(await png([255, 255, 255, 0, 118, 47, 57, 255])),
    "酒红色",
  );
});
test("快照恢复全部七张图与多层，自定义字段保留", async (t) => {
  const { save, backup, root, req } = setup(t, { run: sample });
  const a = await save(),
    l = await save(true);
  const date = await backup.run(),
    source = join(root, "backups", date),
    dest = join(root, "restored");
  await req("wardrobe/" + a, "DELETE");
  await req("looks/" + l, "DELETE");
  cpSync(source, dest, { recursive: true });
  const restored = create(dest);
  try {
    const [i] = await (await restored.app.request("/api/wardrobe")).json();
    const look = await (await restored.app.request("/api/looks/" + l)).json();
    assert.deepEqual(i.layers.sort(), ["mid", "outer"]);
    assert.equal(i.color_name, garment.color_name);
    const paths = [
      i.original_image_path,
      i.preview_image_path,
      i.cutout_image_path,
      i.thumb_image_path,
      look.cover_image_path,
      look.preview_image_path,
      look.thumb_image_path,
    ];
    for (const p of paths) {
      assert.ok(!existsSync(join(root, p)));
      const r = await restored.app.request("/" + p);
      assert.equal(r.status, 200);
      assert.deepEqual(
        Buffer.from(await r.arrayBuffer()),
        readFileSync(join(source, p)),
      );
    }
  } finally {
    restored.db.close();
  }
});
test("密钥脱敏、拒绝换址复用与非本机改配置", async (t) => {
  const { db, req } = setup(t),
    cfg = settings(db);
  const key = crypto.randomUUID() + "1234";
  cfg.update({ apiKey: key }, true);
  const result = await (await req("settings")).json();
  assert.equal(result.keyLast4, "1234");
  assert.ok(!JSON.stringify(result).includes(key));
  assert.throws(() => cfg.update({ baseUrl: "https://example.org" }, true));
  assert.throws(() => cfg.update({ enabled: true }, false));
  assert.equal((await req("settings", "PUT", { apiKey: key })).status, 403);
  cfg.update({ apiKey: "1234" }, true);
  assert.equal(cfg.publicView().keyLast4, "");
});
test("兼容 Vision 模拟，重定向禁止、非预设色名不丢弃整单", async (t) => {
  let count = 0;
  const server = createServer((req, res) => {
    count++;
    if (count === 1) {
      res.writeHead(302, { Location: "/redirect" }).end();
      return;
    }
    res.end(
      JSON.stringify({
        choices: [
          {
            message: {
              content: JSON.stringify({
                ...garment,
                fit: "常规",
                color_name: count === 2 ? "紫色" : "黑色",
              }),
            },
          },
        ],
      }),
    );
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => {
    server.close();
  });
  const addr = server.address();
  assert.ok(addr && typeof addr === "object");
  const config = {
    enabled: true,
    key: "fake-secret",
    model: "fake",
    baseUrl: "http://127.0.0.1:" + addr.port + "/v1",
    season: "summer",
  };
  const results: unknown[] = [];
  for (const expected of [false, true, true])
    results.push(await recognize(config, await sample(), false));
  assert.deepEqual(
    results.map((r) => !!r),
    [false, true, true],
  );
  // 非预设色名（紫色）不再整份丢弃，原词保留给前端自定义色。
  assert.equal((results[1] as { color_name?: string }).color_name, "紫色");
  assert.equal(count, 3);
});
test("真实 HEIC 预览、离线 imgly 和前景色", async (t) => {
  const { req, root } = setup(t, new Imgly());
  const form = new FormData();
  const source = readFileSync("server/tests/fixtures/shirt.heic");
  form.set("file", new File([source], "shirt.heic"));
  const start = performance.now();
  const res = await req("wardrobe/analyze", "POST", form);
  assert.equal(res.status, 201);
  let d = await res.json();
  const ms = performance.now() - start;
  assert.equal(d.cutout_status, "pending");
  assert.deepEqual(readFileSync(join(root, d.original)), source);
  assert.equal(
    (await sharp(readFileSync(join(root, d.preview_image_path))).metadata())
      .format,
    "webp",
  );
  while (d.recognizing && performance.now() - start < 20000) {
    await delay(150);
    d = await (await req("drafts/" + d.draftId)).json();
  }
  console.log("HEIC 预览、抠图总耗时 ms", ms, performance.now() - start);
  assert.equal(d.cutout_status, "done");
  assert.equal(d.suggestion.color_name, "酒红色");
  assert.equal(
    (await sharp(readFileSync(join(root, d.cutout_image_path))).metadata())
      .hasAlpha,
    true,
  );
});
test("同日备份失败保留旧快照，清理过期目录", async (t) => {
  const { root, save, backup, db } = setup(t);
  await save();
  const date = await backup.run();
  const dir = join(root, "backups", date);
  const expired = join(root, "backups", "2000-01-01");
  cpSync(dir, expired, { recursive: true });
  await backup.run();
  assert.ok(!existsSync(expired));
  const p = db
    .prepare("SELECT original_image_path FROM wardrobe_items")
    .pluck()
    .get() as string;
  rmSync(join(root, p));
  await assert.rejects(backup.run());
  assert.ok(existsSync(join(dir, p)));
});
test("拒绝跨源写入和伪装图片", async (t) => {
  const { app, req } = setup(t);
  assert.equal(
    (
      await app.request("/api/admin/backup", {
        method: "POST",
        headers: { Origin: "https://example.org" },
      })
    ).status,
    403,
  );
  const form = new FormData();
  form.set("file", new File(["abc"], "fake.heic"));
  assert.equal((await req("wardrobe/analyze", "POST", form)).status, 422);
});
test("连通测试仅限本机且不回显响应", async (t) => {
  const { app, db } = setup(t);
  const gateway = createServer((req, res) => {
    res.statusCode =
      req.headers.authorization === "Bearer sk-test-1234" ? 200 : 401;
    res.end("secret-body");
  });
  await new Promise<void>((r) => gateway.listen(0, "127.0.0.1", r));
  t.after(() => void gateway.close());
  const { port } = gateway.address() as { port: number };
  settings(db).update(
    { baseUrl: "http://127.0.0.1:" + port + "/v1", apiKey: "sk-test-1234" },
    true,
  );
  const call = (remoteAddress: string) =>
    app.request(
      "/api/settings/test",
      { method: "POST", headers: { host: "127.0.0.1" } },
      { incoming: { socket: { remoteAddress } } } as never,
    );
  assert.equal((await call("192.168.1.9")).status, 403);
  assert.equal(await (await call("127.0.0.1")).text(), '{"ok":true}');
});

const batchesPath = "wardrobe/batches";
type RequestApi = ReturnType<typeof setup>["req"];
async function batchUpload(
  req: RequestApi,
  count = 1,
  mode: "single" | "multi" | "look" = "single",
  bad = false,
) {
  const form = new FormData();
  if (mode !== "look") form.set("mode", mode);
  const bytes = new Uint8Array(await sample());
  for (let n = 0; n < count; n++)
    form.append("files", new File([bytes], n + ".png"));
  if (bad) form.append("files", new File(["invalid"], "bad.png"));
  return req(mode === "look" ? "looks/batches" : batchesPath, "POST", form);
}
async function waitBatch(req: RequestApi, path: string) {
  for (let i = 0; i < 200; i++) {
    const { items } = await (await req(path)).json();
    if (
      items.every((item: { status: string }) =>
        ["failed", "ready"].includes(item.status),
      )
    )
      return items;
    await delay(10);
  }
  assert.fail("未完成批次");
}
test("批量队列限流、坏图隔离、保图手填、保存失败回滚与重试去重", async (t) => {
  const gate = Promise.withResolvers<null>();
  const { req, db, root } = setup(t, { run: () => gate.promise });
  assert.equal((await batchUpload(req, 21)).status, 400);
  assert.equal((await batchUpload(req, 0)).status, 400);
  const res = await batchUpload(req, 3, "single", true);
  assert.equal(res.status, 202);
  const { batchId, items } = await res.json();
  const path = batchesPath + "/" + batchId;
  assert.deepEqual(
    items.map((i: { status: string }) => i.status),
    Array(4).fill("queued"),
  );
  const poll = async () => (await req(path)).json();
  const send = (...indices: number[]) =>
    req(path + "/confirm", "POST", {
      items: indices.map((i) => ({ ...garment, draftId: items[i].draftId })),
    });
  assert.deepEqual(
    (await poll()).items.map((i: { status: string }) => i.status),
    ["processing", "processing", "queued", "queued"],
  );
  assert.equal((await send(0)).status, 409);
  gate.resolve(null);
  const results = await waitBatch(req, path);
  assert.equal(results[3].preview_image_path, null);
  assert.equal(results[0].status, "failed");
  assert.ok(existsSync(join(root, results[0].preview_image_path)));
  assert.equal((await send(0, 0)).status, 400);
  assert.equal((await send(0, 3)).status, 409);
  assert.equal(
    (await req("wardrobe", "POST", { draftId: items[0].draftId, ...garment }))
      .status,
    404,
  );
  db.exec(
    "CREATE TRIGGER failSecond BEFORE INSERT ON wardrobe_items WHEN (SELECT count(*) FROM wardrobe_items)>0 BEGIN SELECT RAISE(ABORT,'test'); END",
  );
  assert.equal((await send(0, 1)).status, 500);
  assert.deepEqual(await (await req("wardrobe")).json(), []);
  assert.ok(existsSync(join(root, results[0].preview_image_path)));
  db.exec("DROP TRIGGER failSecond");
  const saved = await send(0, 1);
  assert.equal(saved.status, 201);
  assert.deepEqual((await saved.json()).ids, [
    items[0].draftId,
    items[1].draftId,
  ]);
  assert.deepEqual((await poll()).items[0].savedIds, [items[0].draftId]);
  assert.equal((await send(1, 2)).status, 409);
  assert.equal((await send(2)).status, 201);
  assert.equal((await (await req("wardrobe")).json()).length, 3);
});
test("一图多衣识别、微调裁切、重复并发确认及边界", async (t) => {
  const { req, db, root } = setup(t, { run: sample });
  const piece = { ...garment, fit: "常规", color_name: "黑色" };
  const pieces = [
    { ...piece, bbox: [0, 0, 1, 0.5] },
    {
      ...piece,
      style_type: "裤子",
      layers: ["bottom"],
      bbox: [0, 0.5, 1, 0.5],
    },
  ];
  let calls = 0;
  const server = createServer((request, res) => {
    calls++;
    request.resume();
    res.end(
      JSON.stringify({
        choices: [{ message: { content: JSON.stringify({ pieces }) } }],
      }),
    );
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => void server.close());
  const { port } = server.address() as { port: number };
  settings(db).update(
    { enabled: true, baseUrl: "http://127.0.0.1:" + port, apiKey: "" },
    true,
  );
  const { batchId } = await (await batchUpload(req, 1, "multi")).json();
  const path = batchesPath + "/" + batchId;
  const [d] = await waitBatch(req, path);
  assert.equal(d.status, "ready");
  assert.deepEqual(
    d.pieces.map((p: { bbox: number[] }) => p.bbox),
    pieces.map((p) => p.bbox),
  );
  const send = (bbox: number[]) =>
    req(path + "/confirm", "POST", {
      items: [{ draftId: d.draftId, pieces: [{ ...piece, bbox }, pieces[1]] }],
    });
  for (const box of [
    [0, 0, 0, 1],
    [-0.1, 0, 1, 1],
    [0, 0, 1],
    [0, 0, 1, 1.1],
    [0.5, 0, 0.6, 1],
    [0, 0.8, 1, 0.3],
    pieces[1].bbox,
  ])
    assert.equal((await send(box)).status, 400);
  const box = [0.25, 0, 0.5, 0.25];
  const responses = await Promise.all([send(box), send(box)]);
  assert.deepEqual(responses.map((r) => r.status).sort(), [201, 409]);
  const { ids } = await responses.find((r) => r.ok)!.json();
  assert.equal(new Set(ids).size, 2);
  for (const [i, id] of ids.entries()) {
    const row = await (await req("wardrobe/" + id)).json();
    const meta = await sharp(join(root, row.original_image_path)).metadata();
    assert.deepEqual([meta.width, meta.height], i === 0 ? [32, 20] : [64, 40]);
    assert.equal(row.cutout_status, "done");
    assert.ok(existsSync(join(root, row.cutout_image_path)));
  }
  assert.equal(calls, 1);
  assert.equal((await send(box)).status, 409);
});
test("跨季节反查 hit、alt、手选及标缺，批改清不兼容覆盖，批删级联和文件", async (t) => {
  const { req, save, db, root } = setup(t);
  const a = await save(),
    one = await save(true),
    two = await save(true),
    three = await save(true);
  const path = "wardrobe/" + a + "/looks";
  const list = async () => (await req(path)).json();
  const look = (id: string, season: string, color_name: string) =>
    req("looks/" + id, "PUT", {
      season,
      slots: [{ layer: "outer", style_type: "开衫", color_name }],
    });
  await look(two, "summer", "深灰色");
  await look(three, "spring_autumn", "白色");
  const slot = (await (await req("looks/" + three)).json()).matches[0].slot.id;
  const override = (wardrobe_item_id: string | null) =>
    req("slots/" + slot + "/override", "PUT", { wardrobe_item_id });
  assert.equal((await override(null)).status, 204);
  assert.equal((await list()).length, 2);
  await override(a);
  const rows = await list();
  assert.deepEqual(
    rows.map((r: { status: string }) => r.status),
    ["manual", "alt", "hit"],
  );
  assert.equal(rows[2].id, one);
  assert.equal(rows[0].slotId, slot);
  assert.ok(rows[0].cover_image_path);
  const b = await save(),
    ids = [a, b],
    batch = "wardrobe/batch";
  const patch = (changes: object) => req(batch, "PATCH", { ids, changes });
  for (const changes of [
    {},
    { layers: [] },
    { style_type: "不支持" },
    { color_name: "自定义" },
    { color_hex: "#fff" },
  ])
    assert.equal((await patch(changes)).status, 400);
  assert.equal(
    (await patch({ color_name: "白色", fit: "修身", layers: ["inner"] }))
      .status,
    200,
  );
  assert.deepEqual(await list(), []);
  const items = await (await req("wardrobe")).json();
  for (const i of items) {
    assert.equal(i.fit, "修身");
    assert.equal(i.color_hex, "#fbfaf7");
    assert.deepEqual(i.layers, ["inner"]);
    assert.equal(i.style_type, garment.style_type);
  }
  const overrides = () =>
    db.prepare("SELECT count(*) FROM look_slot_overrides").pluck().get();
  assert.equal(overrides(), 0);
  await patch({ layers: ["outer"] });
  await override(a);
  assert.equal(overrides(), 1);
  assert.equal(
    (await req(batch, "DELETE", { ids: [a, crypto.randomUUID()] })).status,
    404,
  );
  assert.equal((await req(batch, "DELETE", { ids: [a, a] })).status, 400);
  assert.equal((await req(batch, "DELETE", { ids })).status, 200);
  assert.equal(overrides(), 0);
  assert.equal((await req(path)).status, 404);
  for (const i of items)
    for (const p of [
      i.original_image_path,
      i.preview_image_path,
      i.thumb_image_path,
    ])
      assert.ok(!existsSync(join(root, p)));
  assert.ok(existsSync(join(root, rows[0].cover_image_path)));
});

test("队列满时拒绝新批次，释放后继续处理", async (t) => {
  const gate = Promise.withResolvers<null>();
  const { req } = setup(t, { run: () => gate.promise });
  const paths = [];
  for (let i = 0; i < 2; i++) {
    const { batchId } = await (await batchUpload(req, 20)).json();
    paths.push(batchesPath + "/" + batchId);
  }
  assert.equal((await batchUpload(req)).status, 429);
  gate.resolve(null);
  await Promise.all(paths.map((p) => waitBatch(req, p)));
});
test("抠图排队时删除已入库裁图，不重建文件，不阻塞下一件", async (t) => {
  const gate = Promise.withResolvers<Buffer>();
  let runs = 0;
  const { req, root } = setup(t, {
    run: () => {
      runs++;
      return gate.promise;
    },
  });
  const { batchId } = await (await batchUpload(req, 1, "multi")).json();
  const path = batchesPath + "/" + batchId;
  const [source] = await waitBatch(req, path);
  assert.equal(source.status, "failed");
  const pieces = [0, 0.25, 0.5].map((x) => ({
    ...garment,
    bbox: [x, 0, 0.25, 1],
  }));
  const { ids } = await (
    await req(path + "/confirm", "POST", {
      items: [{ draftId: source.draftId, pieces }],
    })
  ).json();
  assert.equal(
    (await req("wardrobe/batch", "DELETE", { ids: ids.slice(0, 2) })).status,
    200,
  );
  gate.resolve(await sample());
  for (let n = 0; n < 100; n++) {
    const item = await (await req("wardrobe/" + ids[2])).json();
    if (item.cutout_status === "done") break;
    await delay(10);
  }
  assert.equal(runs, 2);
  assert.deepEqual(readdirSync(join(root, "uploads/cutouts")), [
    ids[2] + ".png",
  ]);
});

const lookSlot = {
  layer: "mid",
  style_type: "衬衫",
  color_name: "黑色",
  fit: "常规",
};
const lookData = { season: "spring_autumn", slots: [lookSlot] };
test("灵感批量张数与整包大小限制，跨批次及衣橱共享两路队列", async (t) => {
  const gate = Promise.withResolvers<void>();
  const { req, db } = setup(t);
  assert.equal((await batchUpload(req, 0, "look")).status, 400);
  assert.equal((await batchUpload(req, 21, "look")).status, 400);
  const form = new FormData();
  for (const n of [12, 13])
    form.append("files", new File([new Uint8Array(n * 1024 * 1024)], "x.png"));
  assert.equal((await req("looks/batches", "POST", form)).status, 413);
  let calls = 0;
  const server = createServer(async (request, res) => {
    request.resume();
    calls++;
    await gate.promise;
    res.end(
      JSON.stringify({
        choices: [{ message: { content: JSON.stringify(lookData) } }],
      }),
    );
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => {
    gate.resolve();
    server.close();
  });
  const { port } = server.address() as { port: number };
  settings(db).update(
    { enabled: true, baseUrl: "http://127.0.0.1:" + port, apiKey: "" },
    true,
  );
  const start = async (count: number) => {
    const r = await batchUpload(req, count, "look");
    assert.equal(r.status, 202);
    const { batchId, items } = await r.json();
    assert.ok(items.every((i: { status: string }) => i.status === "queued"));
    return "looks/batches/" + batchId;
  };
  const a = await start(1),
    b = await start(20),
    c = await start(19);
  const poll = async (path: string) => (await (await req(path)).json()).items;
  assert.equal((await batchUpload(req)).status, 429);
  assert.equal((await batchUpload(req, 1, "look")).status, 429);
  const rows = [...(await poll(a)), ...(await poll(b)), ...(await poll(c))];
  assert.deepEqual(
    rows.map((i) => i.status),
    ["processing", "processing", ...Array(38).fill("queued")],
  );
  assert.equal(
    (
      await req(a + "/confirm", "POST", {
        items: [{ draftId: rows[0].draftId }],
      })
    ).status,
    409,
  );
  assert.equal((await req(a.replace("looks", "wardrobe"))).status, 404);
  gate.resolve();
  const result = (
    await Promise.all([a, b, c].map((path) => waitBatch(req, path)))
  ).flat();
  assert.equal(calls, 40);
  assert.ok(
    result.every((i) => i.status === "ready" && i.season === lookData.season),
  );
  const item = { draftId: rows[0].draftId };
  assert.equal(
    (await req(b + "/confirm", "POST", { items: [item] })).status,
    409,
  );
  assert.equal(
    (await req(a + "/confirm", "POST", { items: [item] })).status,
    201,
  );
  assert.equal(
    (await (await req("looks/" + item.draftId)).json()).matches[0].slot
      .style_type,
    lookSlot.style_type,
  );
});

test("灵感混合失败隔离、手填及微调、事务回滚、并发去重", async (t) => {
  const { req, db, root, app } = setup(t);
  let calls = 0;
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({
      choices: [
        {
          message: {
            content: ++calls === 1 ? "bad" : JSON.stringify(lookData),
          },
        },
      ],
    }),
  );
  settings(db).update({ enabled: true, apiKey: "" }, true);
  const { batchId } = await (await batchUpload(req, 2, "look", true)).json();
  const path = "looks/batches/" + batchId;
  const rows = await waitBatch(req, path);
  const good = rows.find((i: { status: string }) => i.status === "ready");
  const manual = rows.find(
    (i: { status: string; preview_image_path: string }) =>
      i.status === "failed" && i.preview_image_path,
  );
  const bad = rows[2];
  assert.equal(bad.status, "failed");
  assert.ok(bad.error);
  assert.equal(bad.preview_image_path, null);
  assert.ok(manual.error);
  assert.equal(manual.season, null);
  assert.deepEqual(manual.slots, []);
  assert.deepEqual(good.slots, [lookSlot]);
  for (const row of [good, manual])
    for (const img of [row.preview_image_path, row.thumb_image_path])
      assert.equal((await app.request("/" + img)).status, 200);
  const a = { draftId: good.draftId, season: "summer" };
  const b = {
    draftId: manual.draftId,
    season: "winter",
    slots: [{ ...lookSlot, style_type: "毛衣" }],
  };
  const send = (...items: object[]) =>
    req(path + "/confirm", "POST", { items });
  assert.equal((await req("looks", "POST", b)).status, 404);
  assert.equal((await send(a, a)).status, 400);
  assert.equal((await send({ draftId: b.draftId })).status, 400);
  assert.equal((await send(a, { ...b, draftId: bad.draftId })).status, 409);
  for (const changes of [
    { season: "fall" },
    { slots: [] },
    { slots: Array(51).fill(lookSlot) },
    ...[
      { layer: "top" },
      { style_type: " " },
      { id: crypto.randomUUID() },
      { color_name: "未知" },
      { color_hex: "bad" },
    ].map((change) => ({ slots: [{ ...lookSlot, ...change }] })),
  ])
    assert.equal((await send(a, { ...b, ...changes })).status, 400);
  const tmp = join(root, "uploads/tmp");
  const files = readdirSync(tmp).sort();
  assert.equal(files.length, 6);
  db.exec(
    "CREATE TRIGGER failSlot BEFORE INSERT ON look_slots WHEN (SELECT count(*) FROM look_slots)>0 BEGIN SELECT RAISE(ABORT,'test'); END",
  );
  assert.equal((await send(a, b)).status, 500);
  for (const table of ["looks", "look_slots"])
    assert.equal(
      db
        .prepare("SELECT count(*) FROM " + table)
        .pluck()
        .get(),
      0,
    );
  assert.deepEqual(readdirSync(tmp).sort(), files);
  for (const dir of ["previews", "thumbs", "originals"])
    assert.deepEqual(readdirSync(join(root, "uploads", dir)), []);
  db.exec("DROP TRIGGER failSlot");
  const responses = await Promise.all([send(a, b), send(a, b)]);
  assert.deepEqual(responses.map((r) => r.status).sort(), [201, 409]);
  assert.deepEqual(
    (await responses.find((r) => r.status === 201)!.json()).ids,
    [a.draftId, b.draftId],
  );
  assert.equal((await send(a)).status, 409);
  assert.deepEqual(readdirSync(tmp), []);
  const saved = await waitBatch(req, path);
  for (const item of [a, b]) {
    const detail = await (await req("looks/" + item.draftId)).json();
    assert.equal(detail.season, item.season);
    assert.equal(
      detail.matches[0].slot.style_type,
      item === a ? "衬衫" : "毛衣",
    );
    assert.deepEqual(
      saved.find((i: { draftId: string }) => i.draftId === item.draftId)
        .savedIds,
      [item.draftId],
    );
    for (const img of [
      detail.cover_image_path,
      detail.preview_image_path,
      detail.thumb_image_path,
    ])
      assert.ok(existsSync(join(root, img)));
  }
});

function setHost(t: TestContext, value?: string) {
  const previous = process.env.OOTD_TS_HOST;
  if (value === undefined) delete process.env.OOTD_TS_HOST;
  else process.env.OOTD_TS_HOST = value;
  t.after(() => {
    if (previous === undefined) delete process.env.OOTD_TS_HOST;
    else process.env.OOTD_TS_HOST = previous;
  });
}

const tsHost = "example.ts.net";
const loopback = (remoteAddress = "127.0.0.1") =>
  ({ incoming: { socket: { remoteAddress, localPort: 13210 } } }) as never;

test("Serve 仅接受精确主机、HTTPS 同源或无 Origin，health 返回实际监听端口", async (t) => {
  setHost(t, tsHost);
  const { app } = setup(t);
  const get = (host: string, origin?: string, extra = {}) =>
    app.request(
      "/api/health",
      {
        headers: {
          host,
          ...(origin === undefined ? {} : { origin }),
          ...extra,
        },
      },
      loopback(),
    );
  assert.deepEqual(await (await get(tsHost)).json(), {
    ok: true,
    apiVersion: 2,
    port: 13210,
  });
  assert.equal((await get(tsHost, "https://" + tsHost)).status, 200);
  for (const port of [1, 443, 8443, 65535]) {
    const host = tsHost + ":" + port;
    assert.equal((await get(host)).status, 200);
    assert.equal((await get(host, "https://" + host)).status, 200);
  }
  const withPort = tsHost + ":8443";
  for (const origin of [
    "http://" + withPort,
    "https://" + tsHost,
    "https://" + tsHost + ":8444",
    "https://other.demo.ts.net:8443",
    "https://" + withPort + "/",
  ])
    assert.equal((await get(withPort, origin)).status, 403, origin);
  assert.equal((await get(tsHost, "https://" + withPort)).status, 403);
  for (const host of [
    "other.demo.ts.net",
    "other.demo.ts.net:8443",
    "evil." + withPort,
    tsHost + ".evil:8443",
    ...["", "0", "65536", "123456", "-1", "+1", "1.5", "abc", "80:8443"].map(
      (port) => tsHost + ":" + port,
    ),
    tsHost + ".evil",
    "evil." + tsHost,
  ])
    assert.equal((await get(host)).status, 403);
  for (const origin of [
    "http://" + tsHost,
    "https://other.demo.ts.net",
    "null",
    "",
  ])
    assert.equal((await get(tsHost, origin)).status, 403);
  assert.equal(
    (await get(tsHost, undefined, { "sec-fetch-site": "cross-site" })).status,
    403,
  );
  assert.equal(
    (await get("localhost:3210", "http://localhost:3210")).status,
    200,
  );
  assert.equal(
    (await get("localhost:3210", "https://localhost:3210")).status,
    403,
  );
});

test("缺失或非法 Serve 配置不放行", async (t) => {
  for (const invalid of [
    undefined,
    "*.ts.net",
    "home..ts.net",
    "-x.ts.net",
    "a.ts.net:443",
    "a.ts.net/path",
    "https://a.ts.net",
    "a.example.com",
    "A.ts.net",
  ]) {
    await t.test(String(invalid), async (sub) => {
      setHost(sub, invalid);
      const { app } = setup(sub);
      for (const host of [tsHost, tsHost + ":8443", invalid ?? "a.ts.net"])
        assert.equal(
          (await app.request("/api/health", { headers: { host } })).status,
          403,
        );
    });
  }
});

test("Serve 与本机代理仅能改季节，直连可改视觉配置", async (t) => {
  setHost(t, tsHost);
  const { app, db } = setup(t);
  const local = { host: "127.0.0.1:13210" };
  const call = (
    headers: Record<string, string>,
    patch?: object,
    ip?: string,
    method = "PATCH",
  ) =>
    app.request(
      patch ? "/api/settings" : "/api/settings/test",
      { method: patch ? method : "POST", headers, body: JSON.stringify(patch) },
      loopback(ip),
    );
  const proxy = {
    "X-Forwarded-For": "100.64.0.1",
    "Tailscale-User-Login": "demo",
  };
  const before = settings(db).current().key;
  for (const headers of [
    { host: tsHost },
    { host: tsHost, ...proxy },
    { host: tsHost + ":8443" },
    { host: tsHost + ":8443", origin: "https://" + tsHost + ":8443", ...proxy },
    { ...local, ...proxy },
    ...[
      "Forwarded",
      "Via",
      "X-Forwarded-For",
      "X-Forwarded-Host",
      "X-Forwarded-Proto",
      "X-Forwarded-Port",
      "Tailscale-User-Login",
      "Tailscale-User-Name",
      "X-Real-IP",
    ].map((name) => ({ ...local, [name]: "" })),
  ]) {
    for (const patch of [
      { apiKey: "test-leak" },
      { enabled: true },
      { model: "test" },
      { baseUrl: "https://example.org" },
    ])
      assert.equal((await call(headers, patch)).status, 403);
    assert.equal(
      (await call(headers, { apiKey: "test-leak" }, undefined, "PUT")).status,
      403,
    );
    assert.equal((await call(headers)).status, 403);
    assert.equal((await call(headers, { season: "winter" })).status, 200);
  }
  assert.equal(settings(db).current().season, "winter");
  assert.equal(settings(db).current().key, before);
  assert.equal(
    (await call(local, { enabled: false }, "192.168.1.2")).status,
    403,
  );
  for (const ip of ["127.0.0.1", "::1", "::ffff:127.0.0.1"])
    assert.equal((await call(local, { enabled: false }, ip)).status, 200);
});

test("灵感列表缩略图与永久图片私有缓存，草稿不缓存", async (t) => {
  const { app, root, req, upload, save } = setup(t);
  const draft = await upload("looks");
  assert.equal(
    (await app.request("/" + draft.thumb_image_path)).headers.get(
      "cache-control",
    ),
    "no-store",
  );
  const id = await save(true);
  const [look] = await (await req("looks?season=winter")).json();
  assert.equal(look.id, id);
  assert.deepEqual(look.counts, { hit: 0, alt: 0, miss: 2 });
  assert.equal(look.thumb_image_path, "uploads/thumbs/" + id + ".webp");
  const cutout = "uploads/cutouts/" + id + ".png";
  writeFileSync(join(root, cutout), await sample());
  for (const path of [
    look.cover_image_path,
    look.preview_image_path,
    look.thumb_image_path,
    cutout,
  ]) {
    const res = await app.request("/" + path);
    assert.equal(res.status, 200);
    assert.equal(
      res.headers.get("cache-control"),
      "private, max-age=31536000, immutable",
    );
    assert.ok((await sharp(await res.arrayBuffer()).metadata()).width);
  }
});

test("出游严格参数、空季、共享优先、唯一归组与部分缺失", async (t) => {
  const { req, save } = setup(t);
  const plan = (data: object) =>
    req("packing/plan", "POST", { season: "summer", nights: 1, ...data });
  for (const data of [
    { nights: 0 },
    { nights: 15 },
    { nights: 1.5 },
    { season: "fall" },
    { extra: true },
  ])
    assert.equal((await plan(data)).status, 400);
  const empty = await plan({});
  assert.equal(empty.status, 200);
  assert.deepEqual(await empty.json(), {
    season: "summer",
    nights: 1,
    summary: { itemCount: 0, lookCount: 0 },
    items: [],
    looks: [],
  });
  const coat = await save(),
    pants = await save(),
    shoes = await save();
  for (const [id, layer] of [
    [pants, "bottom"],
    [shoes, "shoes"],
  ])
    assert.equal(
      (await req("wardrobe/" + id, "PUT", { ...garment, layers: [layer] }))
        .status,
      200,
    );
  const { layers, ...piece } = garment;
  async function look(...names: string[]) {
    const id = await save(true);
    assert.equal(
      (
        await req("looks/" + id, "PATCH", {
          season: "summer",
          slots: names.map((layer) => ({ ...piece, layer })),
        })
      ).status,
      200,
    );
    return id;
  }
  const isolated = await look("shoes"),
    shared = await look("outer", "bottom"),
    other = await look("mid");
  const partial = await look("bottom", "bag");
  await look("bag");
  const result = await (await plan({})).json();
  assert.deepEqual(result.summary, { lookCount: 2, itemCount: 2 });
  assert.deepEqual(
    result.looks.map((l: IdentifierRow) => l.id),
    [shared, other],
  );
  assert.deepEqual(
    result.items.map((x: { group: string }) => x.group),
    ["outer", "bottom"],
  );
  assert.deepEqual(result.items[0].lookIds, [shared, other]);
  assert.equal(result.items[0].lookCount, 2);
  assert.equal(result.items[0].item.id, coat);
  const full = await (await plan({ nights: 14 })).json();
  assert.deepEqual(full.summary, { lookCount: 4, itemCount: 3 });
  assert.ok(full.looks.some((l: IdentifierRow) => l.id === isolated));
  const row = full.looks.find((l: IdentifierRow) => l.id === partial);
  assert.deepEqual(row.itemIds, [pants]);
  assert.deepEqual(row.counts, { hit: 1, alt: 0, miss: 1 });
  assert.ok(row.thumb_image_path && row.preview_image_path);
  const higher = await look("bottom", "outer", "bag");
  await look("shoes", "bottom", "bag", "accessory");
  const limited = await (await plan({ nights: 3 })).json();
  assert.deepEqual(
    limited.looks.map((l: IdentifierRow) => l.id).sort(),
    [shared, other, isolated, higher].sort(),
  );
  assert.deepEqual(await (await plan({ nights: 3 })).json(), limited);
});
type IdentifierRow = { id: string };

test("断舍离与反查共用全季槽位，两件同款白 T、手动指定、标缺、新衣", async (t) => {
  const { req, db, save } = setup(t);
  const a = await save(),
    b = await save(),
    manual = await save(),
    stale = await save();
  const white = { style_type: "T恤", color_name: "白色" };
  for (const id of [a, b, manual])
    await req("wardrobe/" + id, "PUT", {
      ...white,
      layers: ["inner"],
      color_name: id === manual ? "黑色" : "白色",
    });
  db.prepare(
    "UPDATE wardrobe_items SET created_at=datetime('now','-14 days')",
  ).run();
  await save();
  const result = async () => (await req("declutter")).json();
  const links = async (id: string) =>
    (await req("wardrobe/" + id + "/looks")).json();
  const ids = [];
  for (let i = 0; i < 5; i++) {
    if (i === 4)
      assert.deepEqual(await result(), {
        coldStart: true,
        totalLooks: 4,
        minLooksRequired: 5,
        items: [],
      });
    const id = await save(true);
    await req("looks/" + id, "PATCH", {
      season: i ? "winter" : "summer",
      slots: [
        {
          ...white,
          layer: i === 0 || i === 1 ? "inner" : "bag",
          color_name: i === 1 ? "酒红色" : "白色",
        },
      ],
    });
    ids.push(id);
  }
  const slot = async (id: string) =>
    (await (await req("looks/" + id)).json()).matches[0].slot.id;
  await req("slots/" + (await slot(ids[1])) + "/override", "PUT", {
    wardrobe_item_id: manual,
  });
  assert.equal((await links(manual))[0].status, "manual");
  const trip = await (
    await req("packing/plan", "POST", { season: "winter", nights: 1 })
  ).json();
  assert.deepEqual(trip.looks[0].itemIds, [manual]);
  assert.equal(trip.looks[0].counts.hit, 1);
  const rows = await result();
  assert.equal(rows.coldStart, false);
  assert.deepEqual(
    rows.items.map((x: IdentifierRow) => x.id),
    [stale],
  );
  for (const id of [a, b])
    assert.deepEqual(
      (await links(id)).map((l: IdentifierRow) => l.id),
      [ids[0]],
    );
  await req("slots/" + (await slot(ids[0])) + "/override", "PUT", {
    wardrobe_item_id: null,
  });
  const marked = await (
    await req("packing/plan", "POST", { season: "summer", nights: 1 })
  ).json();
  assert.deepEqual(marked.items, []);
  assert.deepEqual(await links(a), []);
  assert.equal((await result()).items.length, 3);
});

test("断舍离 14 天临界与旧衣排序", () => {
  const item = {
    ...color("白色"),
    style_type: "T恤",
    fit: "常规",
    layers: ["inner"],
    created_at: "2026-01-01 00:00:00",
    id: "a",
  };
  const now = Date.parse("2026-01-15T00:00:00Z");
  assert.deepEqual(declutter(5, [], [item], now - 1).items, []);
  const older = { ...item, id: "b", created_at: "2025-12-31 23:59:59" };
  assert.deepEqual(declutter(5, [], [item, older], now).items, [older, item]);
});

test("分类仅单图，停用零外发，启用缩图且仅透传有效类别", async (t) => {
  const { req, db } = setup(t);
  const form = new FormData();
  const classify = () => req("media/classify", "POST", form);
  assert.equal((await classify()).status, 400);
  const file = new File(
    [
      new Uint8Array(
        await sharp(await sample())
          .resize(900)
          .png()
          .toBuffer(),
      ),
    ],
    "img.png",
  );
  form.set("file", file);
  let requests = 0,
    content = '{"kind":"look"}',
    image = "";
  t.mock.method(globalThis, "fetch", async (_: string, init: RequestInit) => {
    requests++;
    image = JSON.parse(String(init.body)).messages[0].content[1].image_url.url;
    return Response.json({ choices: [{ message: { content } }] });
  });
  const off = await classify();
  assert.equal(off.status, 200);
  assert.deepEqual(await off.json(), { kind: "unknown" });
  assert.equal(requests, 0);
  settings(db).update({ enabled: true, apiKey: "fake-secret" }, true);
  assert.deepEqual(await (await classify()).json(), { kind: "look" });
  const meta = await sharp(
    Buffer.from(image.split(",")[1], "base64"),
  ).metadata();
  assert.equal(meta.format, "webp");
  assert.equal(Math.max(meta.width!, meta.height!), 512);
  for (content of [
    '{"kind":"item"}',
    "fake-secret",
    '{"kind":"mixed"}',
    '{"kind":"look","key":"fake-secret"}',
  ]) {
    assert.deepEqual(await (await classify()).json(), {
      kind: content.includes("item") ? "item" : "unknown",
    });
  }
  form.append("file", file);
  assert.equal((await classify()).status, 400);
});
