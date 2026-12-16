import { Hono } from "hono";
import { z } from "zod";
import { bbox, layer, season, text } from "./vision.js";
import type { Draft, images } from "./image.js";
import { color, palette } from "./colors.js";
export const garment = z.object({
  style_type: text,
  color_name: text,
  color_hex: z.string().optional(),
  fit: text.default("常规"),
});
export const itemInput = garment
  .extend({ layers: layer.array().min(1).max(7) })
  .strict();

export const slotInput = garment
  .extend({ layer, id: z.string().uuid().optional() })
  .strict();
export const lookInput = z
  .object({ season, slots: slotInput.array().min(1).max(50) })
  .strict();
const newLook = lookInput.extend({
  slots: slotInput
    .omit({ id: true })
    .extend({
      color_hex: z
        .string()
        .regex(/^#[a-f0-9]{6}$/i)
        .optional(),
    })
    .refine((s) => !!s.color_hex || Object.hasOwn(palette, s.color_name))
    .array()
    .min(1)
    .max(50),
});
type ItemInput = z.infer<typeof itemInput>;
type Entry<T> = {
  id: string;
  item: T;
  files: Record<string, string | null>;
};
type Job = {
  draftId: string;
  name: string;
  status: "queued" | "processing" | "ready" | "failed";
  error: string | null;
  savedIds: string[];
};
type Batch = {
  batchId: string;
  mode: "single" | "multi" | "look";
  items: Job[];
  created: number;
  busy: boolean;
};
const identifier = z.object({ draftId: z.string().uuid() }).strict();
const lookConfirmation = z
  .object({
    items: newLook.partial().extend(identifier.shape).array().min(1).max(20),
  })
  .strict();
function lookFields(d?: Draft) {
  const s = d?.suggestion;
  return s && "season" in s && "slots" in s
    ? { season: s.season, slots: s.slots }
    : { season: null, slots: [] };
}
const single = itemInput.extend(identifier.shape);
const multi = identifier.extend({
  pieces: itemInput
    .extend({ bbox })
    .array()
    .min(1)
    .max(12)
    .refine((p) => new Set(p.map((i) => i.bbox.join(","))).size === p.length),
});
const confirmation = z
  .object({ items: z.union([single, multi]).array().min(1).max(20) })
  .strict();

export function batches(
  media: ReturnType<typeof images>,
  save: (entries: Entry<ItemInput>[]) => void,
  saveLooks: (entries: Entry<z.infer<typeof lookInput>>[]) => void,
) {
  const routes = new Hono(),
    lookRoutes = new Hono();
  const records = new Map<string, Batch>();
  const pending: { file: File; job: Job; mode: Batch["mode"] }[] = [];
  let cropping = 0,
    running = 0,
    bytes = 0;
  function clean() {
    for (const [id, b] of records)
      if (!b.busy && b.created < Date.now() - 86400000) records.delete(id);
  }
  function view(b: Batch) {
    return {
      batchId: b.batchId,
      mode: b.mode,
      items: b.items.map((job) => {
        const d = media.drafts.get(job.draftId);
        const common = {
          ...job,
          preview_image_path: d?.preview_image_path ?? null,
          thumb_image_path: d?.thumb_image_path ?? null,
        };
        if (b.mode === "look") return { ...common, ...lookFields(d) };
        const suggestion = d?.suggestion ?? null;
        return {
          ...common,
          cutout_status: d?.cutout_status ?? null,
          cutout_image_path: d?.cutout_image_path ?? null,
          suggestion: b.mode === "single" ? suggestion : null,
          pieces: suggestion && "pieces" in suggestion ? suggestion.pieces : [],
        };
      }),
    };
  }
  async function work() {
    running++;
    while (pending.length) {
      const { file, job, mode } = pending.shift()!;
      job.status = "processing";
      try {
        const d = await media.analyze(
          Buffer.from(await file.arrayBuffer()),
          mode === "look",
          mode,
          job.draftId,
        );
        if (d.recognitionFailed) job.error = "识图未开启或识别失败，可手动填写";
        else if (mode === "look" && !newLook.safeParse(d.suggestion).success)
          job.error = "识别结果不完整，请检查单品颜色";
        else if (mode === "single" && d.cutout_status === "fallback")
          job.error = "抠图失败，已保留预览图";
      } catch {
        job.error = "图片读取或处理失败";
      } finally {
        bytes -= file.size;
        job.status = job.error ? "failed" : "ready";
      }
    }
    running--;
  }
  for (const router of [routes, lookRoutes]) {
    const look = router === lookRoutes;
    router.post("/", async (c) => {
      const form = await c.req.formData();
      const files = z
        .instanceof(File)
        .array()
        .min(1)
        .max(20)
        .parse(form.getAll("files"));
      const mode = look
        ? "look"
        : z.enum(["single", "multi"]).parse(form.get("mode") ?? "single");
      const size = files.reduce((n, f) => n + f.size, 0);
      if (
        pending.length + running + files.length > 40 ||
        bytes + size > 100 * 1024 * 1024
      )
        return c.json({ error: "队列已满" }, 429);
      clean();
      const b: Batch = {
        batchId: crypto.randomUUID(),
        mode,
        created: Date.now(),
        busy: false,
        items: files.map((file) => ({
          draftId: crypto.randomUUID(),
          name: file.name,
          status: "queued",
          error: null,
          savedIds: [],
        })),
      };
      records.set(b.batchId, b);
      bytes += size;
      files.forEach((file, i) => pending.push({ file, job: b.items[i], mode }));
      const result = view(b);
      while (running < 2 && pending.length) void work();
      return c.json(result, 202);
    });
    router.get("/:id", (c) => {
      const b = records.get(c.req.param("id"));
      return b && (b.mode === "look") === look ? c.json(view(b)) : c.notFound();
    });
  }
  function select<T extends { draftId: string }>(b: Batch, items: T[]) {
    const selected = [];
    for (const input of items) {
      const job = b.items.find((j) => j.draftId === input.draftId);
      const source = media.drafts.get(input.draftId);
      if (
        !job ||
        !source ||
        job.savedIds.length ||
        !["ready", "failed"].includes(job.status)
      )
        return null;
      selected.push({ job, source, input });
    }
    return selected;
  }
  lookRoutes.post("/:id/confirm", async (c) => {
    const { items } = lookConfirmation.parse(await c.req.json());
    const b = records.get(c.req.param("id"));
    if (!b || b.mode !== "look") return c.notFound();
    if (new Set(items.map((i) => i.draftId)).size !== items.length)
      return c.json({ error: "重复草稿" }, 400);
    if (b.busy) return c.json({ error: "正在保存" }, 409);
    const selected = select(b, items);
    if (!selected) return c.json({ error: "草稿不可用或已保存" }, 409);
    const valid = selected.map(
      ({ job, source, input: { draftId, ...changes } }) => ({
        job,
        source,
        item: newLook.parse({ ...lookFields(source), ...changes }),
      }),
    );
    b.busy = true;
    try {
      media.commitMany(
        valid.map((i) => i.source),
        (files) =>
          saveLooks(
            valid.map(({ job, item }, i) => ({
              id: job.draftId,
              item,
              files: files[i],
            })),
          ),
      );
      for (const { job } of valid) job.savedIds.push(job.draftId);
      return c.json({ ids: valid.map((i) => i.job.draftId) }, 201);
    } catch {
      return c.json({ error: "保存失败，请重试" }, 500);
    } finally {
      b.busy = false;
    }
  });
  routes.post("/:id/confirm", async (c) => {
    const { items } = confirmation.parse(await c.req.json());
    const b = records.get(c.req.param("id"));
    if (!b || b.mode === "look") return c.notFound();
    if (
      new Set(items.map((i) => i.draftId)).size !== items.length ||
      items.some((i) => "pieces" in i !== (b.mode === "multi"))
    )
      return c.json({ error: "重复草稿或模式不符" }, 400);
    if (b.busy) return c.json({ error: "正在保存" }, 409);
    const selected = select(b, items);
    if (!selected) return c.json({ error: "草稿不可用或已保存" }, 409);
    for (const { input } of selected)
      for (const i of "pieces" in input ? input.pieces : [input])
        color(i.color_name, i.color_hex);
    const staged: { d: Draft; item: ItemInput; job: Job }[] = [];
    if (b.mode === "multi") {
      if (cropping >= 2) return c.json({ error: "裁图繁忙，请稍后重试" }, 429);
      cropping++;
    }
    b.busy = true;
    try {
      for (const { job, source, input } of selected) {
        if ("pieces" in input) {
          for (const item of input.pieces)
            staged.push({ d: await media.crop(source, item.bbox), item, job });
        } else staged.push({ d: source, item: input, job });
      }
      media.commitMany(
        staged.map((s) => s.d),
        (files) =>
          save(
            staged.map(({ d, item }, i) => ({
              id: d.draftId,
              item,
              files: files[i],
            })),
          ),
      );
      for (const { job, d } of staged) job.savedIds.push(d.draftId);
      return c.json({ ids: staged.map((s) => s.d.draftId) }, 201);
    } catch {
      if (b.mode === "multi") for (const { d } of staged) media.discard(d);
      return c.json({ error: "保存失败，请重试" }, 500);
    } finally {
      if (b.mode === "multi") cropping--;
      b.busy = false;
    }
  });
  return { routes, lookRoutes, clean };
}
