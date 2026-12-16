import { Hono, type Context } from "hono";
import { serveStatic } from "@hono/node-server/serve-static";
import { bodyLimit } from "hono/body-limit";
import { z } from "zod";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { hostname, networkInterfaces } from "node:os";
import { open } from "./db/index.js";
import { backups } from "./db/backup.js";
import { color, palette } from "./services/colors.js";
import {
  compatible,
  match,
  scan,
  type Slot,
  type Item,
} from "./services/matcher.js";
import sharp from "sharp";
import { packing, type Cover } from "./services/packing.js";
import {
  declutter,
  eligibility,
  minLooksRequired,
} from "./services/declutter.js";
import { settings, layer, season, classify } from "./services/vision.js";
import { images } from "./services/image.js";
import { Imgly, type CutoutProvider } from "./services/cutout.js";

import {
  batches,
  garment,
  itemInput,
  lookInput,
  slotInput,
} from "./services/batches.js";
const uuid = z.string().uuid();
function fields(g: z.infer<typeof garment>) {
  const c = color(g.color_name, g.color_hex);
  return [
    g.style_type,
    c.color_name,
    c.color_hex,
    c.mapped_preset_color,
    g.fit,
  ];
}
export function create(root: string, provider: CutoutProvider = new Imgly()) {
  const db = open(root),
    config = settings(db),
    backup = backups(db, root);
  const app = new Hono<{
    Bindings: import("@hono/node-server").HttpBindings;
  }>();
  const run = (sql: string, ...args: unknown[]) => db.prepare(sql).run(...args);
  const media = images(
    root,
    provider,
    config,
    (id, path) =>
      !!run(
        "UPDATE wardrobe_items SET cutout_status=?,cutout_image_path=? WHERE id=?",
        path ? "done" : "fallback",
        path,
        id,
      ).changes,
  );
  const items = () =>
    (
      db
        .prepare(
          "SELECT w.*,group_concat(l.layer) AS layers FROM wardrobe_items w JOIN wardrobe_item_layers l ON w.id=l.wardrobe_item_id GROUP BY w.id ORDER BY w.created_at DESC,w.rowid DESC",
        )
        .all() as (Omit<Item, "layers"> & {
        layers: string;
        created_at: string;
      })[]
    ).map((i) => ({ ...i, layers: i.layers.split(",") }));
  function slots(where: string, ...args: string[]) {
    return (
      db
        .prepare(
          "SELECT s.*,o.slot_id,o.wardrobe_item_id FROM look_slots s JOIN looks l ON l.id=s.look_id LEFT JOIN look_slot_overrides o ON s.id=o.slot_id WHERE " +
            where +
            " ORDER BY s.sort_order",
        )
        .all(...args) as (Slot & {
        slot_id: string | null;
        wardrobe_item_id: string | null;
      })[]
    ).map((s) => ({
      ...s,
      override: s.slot_id ? s.wardrobe_item_id : undefined,
    }));
  }
  const find = (table: string, id: string) =>
    db.prepare("SELECT * FROM " + table + " WHERE id=?").get(id) as
      Record<string, string> | undefined;
  const setLayers = (id: string, layers: string[]) => {
    run("DELETE FROM wardrobe_item_layers WHERE wardrobe_item_id=?", id);
    for (const l of new Set(layers))
      run("INSERT INTO wardrobe_item_layers VALUES(?,?)", id, l);
  };
  function insertItem(
    draftId: string,
    i: z.infer<typeof itemInput>,
    f: Record<string, string | null>,
  ) {
    run(
      "INSERT INTO wardrobe_items(id,style_type,color_name,color_hex,mapped_preset_color,fit,original_image_path,preview_image_path,thumb_image_path,cutout_image_path,cutout_status) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
      draftId,
      ...fields(i),
      f.original_image_path,
      f.preview_image_path,
      f.thumb_image_path,
      f.cutout_image_path,
      f.cutout_status,
    );
    setLayers(draftId, i.layers);
  }
  function insertLook(
    draftId: string,
    data: z.infer<typeof lookInput>,
    f: Record<string, string | null>,
  ) {
    run(
      "INSERT INTO looks(id,season,cover_image_path,preview_image_path,thumb_image_path) VALUES(?,?,?,?,?)",
      draftId,
      data.season,
      f.cover_image_path,
      f.preview_image_path,
      f.thumb_image_path,
    );
    setSlots(draftId, data.slots);
  }
  const batch = batches(
    media,
    db.transaction((entries) => {
      for (const { id, item, files } of entries) insertItem(id, item, files);
    }),
    db.transaction((entries) => {
      for (const { id, item, files } of entries) insertLook(id, item, files);
    }),
  );

  function setSlots(id: string, list: z.infer<typeof slotInput>[]) {
    const old = slots("s.look_id=?", id);
    const keep = new Set<string>();
    for (const [index, s] of list.entries()) {
      const sid = s.id ?? crypto.randomUUID();
      if (keep.has(sid) || (s.id && !old.some((o) => o.id === sid)))
        throw Error();
      keep.add(sid);
      run(
        "INSERT INTO look_slots(id,look_id,layer,style_type,color_name,color_hex,mapped_preset_color,fit,sort_order) VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET layer=excluded.layer,style_type=excluded.style_type,color_name=excluded.color_name,color_hex=excluded.color_hex,mapped_preset_color=excluded.mapped_preset_color,fit=excluded.fit,sort_order=excluded.sort_order",
        sid,
        id,
        s.layer,
        ...fields(s),
        index,
      );
      const prev = old.find((o) => o.id === sid);
      if (prev && (prev.layer !== s.layer || prev.style_type !== s.style_type))
        run("DELETE FROM look_slot_overrides WHERE slot_id=?", sid);
    }
    for (const s of old)
      if (!keep.has(s.id)) run("DELETE FROM look_slots WHERE id=?", s.id);
  }
  app.onError((_, c) => c.json({ error: "请求失败" }, 400));
  const tsHost = process.env.OOTD_TS_HOST;
  const validTSHost =
    tsHost &&
    tsHost.length <= 253 &&
    /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+ts\.net$/.test(tsHost);
  app.use("*", async (c, next) => {
    const origin = c.req.header("origin");
    const authority = c.req.header("host");
    const host = authority?.replace(/:\d+$/, "").toLowerCase();
    const port = authority?.match(/:([0-9]{1,5})$/)?.[1];
    const serve =
      validTSHost &&
      (authority === tsHost ||
        (port !== undefined &&
          Number(port) >= 1 &&
          Number(port) <= 65535 &&
          authority === tsHost + ":" + port));
    if (
      !serve &&
      authority !== undefined &&
      (!host ||
        host.endsWith(".ts.net") ||
        ![
          "127.0.0.1",
          "localhost",
          hostname().toLowerCase(),
          hostname().toLowerCase() + ".local",
          ...Object.values(networkInterfaces())
            .flat()
            .map((a) => a?.address),
        ].includes(host))
    )
      return c.body(null, 403);
    if (
      (origin !== undefined &&
        (!authority ||
          origin !== (serve ? "https://" : "http://") + authority)) ||
      c.req.header("sec-fetch-site") === "cross-site"
    )
      return c.body(null, 403);
    await next();
    c.header("X-Content-Type-Options", "nosniff");
  });
  app.use(
    "/api/*",
    bodyLimit({
      maxSize: 25 * 1024 * 1024,
      onError: (c) => c.json({ error: "文件过大" }, 413),
    }),
  );
  app.route("/api/wardrobe/batches", batch.routes);
  app.route("/api/looks/batches", batch.lookRoutes);
  app.get("/api/health", (c) =>
    c.json({
      ok: true,
      apiVersion: 2,
      port:
        c.env?.incoming?.socket.localPort ?? Number(process.env.PORT || 3210),
    }),
  );
  app.get("/api/settings", (c) =>
    c.json({
      ...config.publicView(),
      hostname: hostname() + ".local",
      addresses: Object.values(networkInterfaces())
        .flat()
        .filter((a) => a?.family === "IPv4" && !a.internal)
        .map((a) => a!.address),
    }),
  );
  const isLocal = (
    c: Context<{ Bindings: import("@hono/node-server").HttpBindings }>,
  ) =>
    ["127.0.0.1", "::1", "::ffff:127.0.0.1"].includes(
      c.env?.incoming?.socket.remoteAddress ?? "",
    ) &&
    /^(localhost|127\.0\.0\.1)(:\d+)?$/.test(c.req.header("host") ?? "") &&
    !Array.from(c.req.raw.headers.keys()).some((name) =>
      /^(?:forwarded|via|proxy|tailscale|x-(?:forwarded|real-ip|proxy|original|client-ip|cluster-client-ip|envoy)|cf-connecting-ip|true-client-ip)(?:-|$)/i.test(
        name,
      ),
    );
  app.on(["PUT", "PATCH"], "/api/settings", async (c) => {
    const local = isLocal(c);
    const patch = await c.req.json();
    if (
      !local &&
      ["apiKey", "enabled", "baseUrl", "model"].some((key) =>
        Object.hasOwn(patch, key),
      )
    )
      return c.body(null, 403);
    return c.json(config.update(patch, local));
  });
  // 只回连通与否，不回显网关响应或密钥。
  app.post("/api/settings/test", async (c) => {
    if (!isLocal(c)) return c.body(null, 403);
    const { baseUrl, key } = config.current();
    try {
      const res = await fetch(baseUrl + "/models", {
        redirect: "error",
        signal: AbortSignal.timeout(8000),
        headers: key ? { Authorization: "Bearer " + key } : {},
      });
      await res.body?.cancel();
      return c.json({ ok: res.ok });
    } catch {
      return c.json({ ok: false });
    }
  });
  app.post("/api/admin/backup", async (c) =>
    c.json({ date: await backup.run() }),
  );
  app.get("/api/options", (c) =>
    c.json({
      palette,
      layers: layer.options,
      styles: [
        ...new Set([
          "衬衫",
          "开衫",
          "卫衣",
          "针织衫",
          "休闲裤",
          "半身裙",
          "运动鞋",
          "帽子",
          "腰带",
          ...db
            .prepare(
              "SELECT style_type FROM wardrobe_items UNION SELECT style_type FROM look_slots",
            )
            .pluck()
            .all(),
        ]),
      ],
    }),
  );
  app.get("/uploads/*", (c) => {
    const path = c.req.path.slice(1);
    if (
      !/^uploads\/(tmp|previews|thumbs|cutouts|originals)\/[a-f0-9-]{36}(_(preview|thumb|cutout|orig))?\.(png|webp|jpeg|gif|heic|avif)$/.test(
        path,
      )
    )
      return c.notFound();
    try {
      return c.body(new Uint8Array(readFileSync(join(root, path))), 200, {
        "Cache-Control": path.startsWith("uploads/tmp/")
          ? "no-store"
          : "private, max-age=31536000, immutable",
        "Content-Type": "image/" + path.split(".").at(-1),
      });
    } catch {
      return c.notFound();
    }
  });
  app.get("/api/drafts/:id", (c) => {
    const d = media.drafts.get(c.req.param("id"));
    return d ? c.json(d) : c.notFound();
  });
  app.delete("/api/drafts/:id", (c) => {
    const d = media.drafts.get(c.req.param("id"));
    if (d?.batch) return c.json({ error: "请使用批次接口" }, 409);
    if (d) media.discard(d);
    return c.body(null, 204);
  });
  function removeRows(table: string, rows: Record<string, string>[]) {
    const paths = rows.flatMap((row) =>
      Object.entries(row)
        .filter(
          ([key, path]) =>
            key.endsWith("_image_path") &&
            path &&
            /^uploads\/(originals|previews|thumbs|cutouts)\/[a-f0-9-]{36}\.(png|webp|jpeg|gif|heic|avif)$/.test(
              path,
            ) &&
            path.split("/")[2].split(".")[0] === row.id,
        )
        .map(([, path]) => path),
    );
    db.transaction(() => {
      for (const row of rows)
        run("DELETE FROM " + table + " WHERE id=?", row.id);
    })();
    backup.remove(paths);
  }
  const selection = z
    .object({
      ids: uuid
        .array()
        .min(1)
        .max(200)
        .refine((ids) => new Set(ids).size === ids.length),
    })
    .strict();
  app.delete("/api/wardrobe/batch", async (c) => {
    const { ids } = selection.parse(await c.req.json());
    const rows = ids
      .map((id) => find("wardrobe_items", id))
      .filter((row) => row !== undefined);
    if (rows.length !== ids.length) return c.notFound();
    removeRows("wardrobe_items", rows);
    return c.json({ ids });
  });
  for (const kind of ["wardrobe", "looks"]) {
    const route = "/api/" + kind,
      look = kind === "looks",
      table = look ? "looks" : "wardrobe_items";
    app.post(route + "/analyze", async (c) => {
      const file = (await c.req.parseBody()).file;
      if (!(file instanceof File)) return c.json({ error: "请选择图片" }, 400);
      try {
        return c.json(
          await media.analyze(Buffer.from(await file.arrayBuffer()), look),
          201,
        );
      } catch {
        return c.json({ error: "格式不支持" }, 422);
      }
    });
    app.post(route, async (c) => {
      const { draftId, ...body } = await c.req.json();
      const d = media.drafts.get(uuid.parse(draftId));
      if (!d || d.batch || d.look !== look) return c.notFound();
      media.commit(
        d,
        db.transaction((f) => {
          if (look) {
            const data = lookInput.parse(body);
            insertLook(draftId, data, f);
          } else {
            const i = itemInput.parse(body);
            insertItem(draftId, i, f);
          }
        }),
      );
      return c.json({ id: draftId }, 201);
    });
    app.delete(route + "/:id", (c) => {
      const id = c.req.param("id")!,
        row = find(table, id);
      if (!row) return c.notFound();
      removeRows(table, [row]);
      return c.body(null, 204);
    });
  }
  app.get("/api/wardrobe", (c) => c.json(items()));
  app.get("/api/wardrobe/:id", (c) => {
    const item = items().find((i) => i.id === c.req.param("id"));
    return item ? c.json(item) : c.notFound();
  });
  function updateItem(id: string, i: z.infer<typeof itemInput>) {
    run(
      "UPDATE wardrobe_items SET style_type=?,color_name=?,color_hex=?,mapped_preset_color=?,fit=?,updated_at=datetime('now') WHERE id=?",
      ...fields(i),
      id,
    );
    setLayers(id, i.layers);
    const updated = { ...i, ...color(i.color_name, i.color_hex), id };
    for (const s of slots("o.wardrobe_item_id=?", id))
      if (!compatible(s, updated))
        run("DELETE FROM look_slot_overrides WHERE slot_id=?", s.id);
  }
  const changes = itemInput
    .omit({ style_type: true })
    .partial()
    .refine(
      (x) =>
        !!(x.layers || x.fit || x.color_name) &&
        (!("color_hex" in x) || !!x.color_name),
    );
  app.patch("/api/wardrobe/batch", async (c) => {
    const { ids, changes: patch } = selection
      .extend({ changes })
      .parse(await c.req.json());
    const selected = items().filter((i) => ids.includes(i.id));
    if (selected.length !== ids.length) return c.notFound();
    db.transaction(() => {
      for (const i of selected)
        updateItem(i.id, {
          style_type: i.style_type,
          layers: i.layers as z.infer<typeof layer>[],
          fit: i.fit,
          color_name: i.color_name,
          color_hex: patch.color_name ? patch.color_hex : i.color_hex,
          ...patch,
        });
    })();
    return c.json({ ids });
  });
  app.post("/api/media/classify", async (c) => {
    const { file } = await c.req.parseBody({ all: true });
    if (!(file instanceof File)) return c.json({ error: "请选择图片" }, 400);
    try {
      const current = config.current();
      if (current.enabled) {
        const preview = await sharp(Buffer.from(await file.arrayBuffer()))
          .rotate()
          .resize(512, 512, { fit: "inside", withoutEnlargement: true })
          .webp()
          .toBuffer();
        return c.json({ kind: await classify(current, preview) });
      }
    } catch {
      /* Decoding and gateway failures both fall back to manual choice. */
    }
    return c.json({ kind: "unknown" });
  });
  app.post("/api/packing/plan", async (c) => {
    const input = z
      .object({ season, nights: z.number().int().min(1).max(14) })
      .strict()
      .parse(await c.req.json());
    const covers = db
      .prepare(
        "SELECT id,thumb_image_path,preview_image_path FROM looks WHERE season=?",
      )
      .all(input.season) as Cover[];
    return c.json(
      packing(input, covers, slots("l.season=?", input.season), items()),
    );
  });
  app.get("/api/declutter", (c) => {
    const count = db
      .prepare("SELECT count(*) FROM looks")
      .pluck()
      .get() as number;
    return c.json(
      count < minLooksRequired
        ? declutter(count, [], [])
        : declutter(count, slots("1"), items()),
    );
  });
  app.get("/api/wardrobe/:id/looks", (c) => {
    const item = items().find((i) => i.id === c.req.param("id"));
    if (!item) return c.notFound();
    const groups = Object.groupBy(slots("1"), (s) => s.look_id);
    const rows = db
      .prepare("SELECT * FROM looks ORDER BY created_at DESC,rowid DESC")
      .all() as Record<string, string>[];
    return c.json(
      rows.flatMap((row) => {
        const eligible = (groups[row.id] ?? []).map((slot) => ({
          slot,
          status: eligibility(slot, item),
        }));
        const found =
          eligible.find((m) => m.status === "manual") ??
          eligible.find((m) => m.status === "hit") ??
          eligible.find((m) => m.status === "alt");
        return found
          ? [
              {
                ...row,
                status: found.status,
                slotId: found.slot.id,
              },
            ]
          : [];
      }),
    );
  });
  app.put("/api/wardrobe/:id", async (c) => {
    const id = c.req.param("id"),
      i = itemInput.parse(await c.req.json());
    if (!find("wardrobe_items", id)) return c.notFound();
    db.transaction(() => updateItem(id, i))();
    return c.json({ id });
  });
  app.get("/api/looks", (c) => {
    const filter = season.parse(
        c.req.query("season") ?? config.current().season,
      ),
      all = items();
    const groups = Object.groupBy(
      slots("l.season=?", filter),
      (s) => s.look_id,
    );
    const rows = db
      .prepare("SELECT * FROM looks WHERE season=?")
      .all(filter) as Record<string, string>[];
    for (let i = rows.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [rows[i], rows[j]] = [rows[j], rows[i]];
    }
    return c.json(
      rows.map((row) => ({
        ...row,
        counts: match(groups[row.id] ?? [], all).reduce<Record<string, number>>(
          (a, m) => {
            a[m.status]++;
            return a;
          },
          { hit: 0, alt: 0, miss: 0 },
        ),
      })),
    );
  });
  app.get("/api/looks/:id", (c) => {
    const id = c.req.param("id"),
      row = find("looks", id);
    if (!row) return c.notFound();
    const all = items(),
      matches = match(slots("s.look_id=?", id), all);
    return c.json({
      ...row,
      matches: matches.map((m) => ({
        ...m,
        candidates: all
          .filter((i) => compatible(m.slot, i))
          .map((i) => ({
            id: i.id,
            occupied: matches.some((n) => n !== m && n.item?.id === i.id),
          })),
      })),
    });
  });
  app.on(["PUT", "PATCH"], "/api/looks/:id", async (c) => {
    const id = c.req.param("id")!,
      data = lookInput.partial().parse(await c.req.json());
    if (!find("looks", id)) return c.notFound();
    db.transaction(() => {
      run(
        "UPDATE looks SET season=coalesce(?,season),updated_at=datetime('now') WHERE id=?",
        data.season ?? null,
        id,
      );
      if (data.slots) setSlots(id, data.slots);
    })();
    return c.json({ id });
  });
  app.put("/api/slots/:id/override", async (c) => {
    const id = c.req.param("id"),
      { wardrobe_item_id: item } = z
        .object({ wardrobe_item_id: uuid.nullable() })
        .parse(await c.req.json());
    const [s] = slots("s.id=?", id);
    if (!s) return c.notFound();
    if (
      item &&
      (!items().some((i) => i.id === item && compatible(s, i)) ||
        slots("s.look_id=?", s.look_id).some(
          (o) => o.id !== id && o.override === item,
        ))
    )
      return c.json({ error: "单品不可用" }, 409);
    run(
      "INSERT OR REPLACE INTO look_slot_overrides(slot_id,wardrobe_item_id) VALUES(?,?)",
      id,
      item,
    );
    return c.body(null, 204);
  });
  app.delete("/api/slots/:id/override", (c) => {
    run("DELETE FROM look_slot_overrides WHERE slot_id=?", c.req.param("id"));
    return c.body(null, 204);
  });
  app.post("/api/shopping/scan", async (c) =>
    c.json(
      scan(
        slots("l.season=?", season.parse((await c.req.json()).season)),
        items(),
      ),
    ),
  );
  app.use("*", serveStatic({ root: "web/dist" }));
  return {
    app,
    db,
    media: {
      ...media,
      clean() {
        media.clean();
        batch.clean();
      },
    },
    backup,
  };
}
