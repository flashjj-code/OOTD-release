import { randomUUID } from "node:crypto";
import { join } from "node:path";
import {
  readFileSync,
  writeFileSync,
  rmSync,
  renameSync,
  readdirSync,
  statSync,
} from "node:fs";
import sharp from "sharp";
import convert from "heic-convert";
import { Queue, type CutoutProvider } from "./cutout.js";
import { palette } from "./colors.js";
import { foreground, recognize, settings } from "./vision.js";
async function decode(input: Buffer) {
  const image = sharp(input, {
    limitInputPixels: 60000000,
    pages: 1,
    failOn: "error",
  });
  const { format, compression } = await image.metadata();
  if (!["jpeg", "png", "webp", "heif", "avif", "gif"].includes(format))
    throw Error();
  return {
    format: compression === "av1" ? "avif" : format,
    preview: await image
      .rotate()
      .resize({
        width: 1200,
        height: 1800,
        fit: "inside",
        withoutEnlargement: true,
      })
      .webp()
      .toBuffer(),
  };
}
export type Draft = {
  draftId: string;
  look: boolean;
  created: number;
  original: string;
  preview_image_path: string;
  thumb_image_path: string;
  cutout_image_path: string | null;
  cutout_status: string;
  recognizing: boolean;
  suggestion: object | null;
  saved?: boolean;
  batch?: boolean;
  recognitionFailed?: boolean;
};
export function images(
  root: string,
  provider: CutoutProvider,
  config: ReturnType<typeof settings>,
  onCutout: (id: string, path: string | null) => boolean,
) {
  const drafts = new Map<string, Draft>(),
    queue = new Queue(provider);
  function discard(d: Draft) {
    drafts.delete(d.draftId);
    for (const path of [
      d.original,
      d.preview_image_path,
      d.thumb_image_path,
      d.cutout_image_path,
    ])
      if (path) rmSync(join(root, path), { force: true });
  }
  function clean() {
    const before = Date.now() - 86400000;
    for (const d of drafts.values()) if (d.created < before) discard(d);
    const dir = join(root, "uploads/tmp");
    for (const f of readdirSync(dir)) {
      const path = join(dir, f);
      if (statSync(path).mtimeMs < before) rmSync(path, { force: true });
    }
  }
  // 排队期间只保留路径。轮到抠图时，草稿可能已提交或删除。
  function loadPreview(d: Draft) {
    return readFileSync(
      join(
        root,
        d.saved
          ? "uploads/previews/" + d.draftId + ".webp"
          : d.preview_image_path,
      ),
    );
  }
  async function analyze(
    input: Buffer,
    look: boolean,
    mode?: "single" | "multi" | "crop" | "look",
    draftId: string = randomUUID(),
  ) {
    const { format, preview } = await decode(input).catch(async () => {
      if (input.toString("ascii", 4, 8) !== "ftyp") throw Error();
      const jpeg = await convert({
        buffer: input,
        format: "JPEG",
        quality: 0.94,
      });
      return { ...(await decode(Buffer.from(jpeg))), format: "heif" };
    });
    const thumb = await sharp(preview)
      .resize({ width: 320, withoutEnlargement: true })
      .webp()
      .toBuffer();
    const prefix = "uploads/tmp/" + draftId;
    const d: Draft = {
      draftId,
      batch: mode ? true : undefined,
      look,
      created: Date.now(),
      original: prefix + "_orig." + (format === "heif" ? "heic" : format),
      preview_image_path: prefix + "_preview.webp",
      thumb_image_path: prefix + "_thumb.webp",
      cutout_image_path: null,
      cutout_status: look || mode === "multi" ? "fallback" : "pending",
      recognizing: true,
      suggestion: null,
    };
    try {
      writeFileSync(join(root, d.original), input);
      writeFileSync(join(root, d.preview_image_path), preview);
      writeFileSync(join(root, d.thumb_image_path), thumb);
    } catch (e) {
      discard(d);
      throw e;
    }
    drafts.set(draftId, d);
    const ai =
      mode === "crop"
        ? Promise.resolve(null)
        : recognize(
            config.current(),
            preview,
            mode === "multi" ? "multi" : look,
          );
    const local =
      look || mode === "multi"
        ? Promise.resolve(null)
        : queue
            .add(
              () => loadPreview(d),
              () => drafts.has(draftId) || !!d.saved,
            )
            .then(async (png) => {
              if (!drafts.has(draftId) && !d.saved) return null;
              let path = null;
              if (png) {
                const target = d.saved
                  ? "uploads/cutouts/" + draftId + ".png"
                  : prefix + "_cutout.png";
                try {
                  writeFileSync(join(root, target), png);
                  path = target;
                } catch {
                  rmSync(join(root, target), { force: true });
                }
              }
              if (d.saved && !onCutout(draftId, path) && path)
                rmSync(join(root, path), { force: true });
              d.cutout_image_path = path;
              d.cutout_status = path ? "done" : "fallback";
              return path && png && mode !== "crop" ? foreground(png) : null;
            })
            .catch(() => null);
    const recognition = ai.then(async (result) => {
      if (mode && mode !== "crop") d.recognitionFailed = !result;
      if (!result) {
        const name = await local;
        d.suggestion = name ? { color_name: name } : null;
        d.recognizing = false;
        return;
      }
      d.suggestion = result;
      d.recognizing = false;
      // 模型给了 15 色表以外的颜色名：功能层/款式/版型照常保留，
      // 颜色等本地前景提色出来后回退成预设色名。
      if (
        "color_name" in result &&
        !Object.hasOwn(palette, result.color_name) &&
        drafts.has(d.draftId)
      ) {
        const name = await local;
        if (name && drafts.has(d.draftId) && d.suggestion === result)
          d.suggestion = { ...result, color_name: name };
      }
    });
    if (mode && mode !== "crop") await Promise.all([recognition, local]);
    return d;
  }
  async function crop(d: Draft, [x, y, w, h]: number[]) {
    const preview = sharp(loadPreview(d));
    const { width, height } = await preview.metadata();
    const left = Math.floor(x * width),
      top = Math.floor(y * height);
    const buffer = await preview
      .extract({
        left,
        top,
        width: Math.ceil((x + w) * width) - left,
        height: Math.ceil((y + h) * height) - top,
      })
      .png()
      .toBuffer();
    return analyze(buffer, false, "crop");
  }
  function commitMany(
    list: Draft[],
    save: (files: Record<string, string | null>[]) => void,
  ) {
    const moved: string[][] = [];
    function stage(d: Draft) {
      function move(path: string, dir: string) {
        const target =
          "uploads/" +
          dir +
          "/" +
          d.draftId +
          path.slice(path.lastIndexOf("."));
        renameSync(join(root, path), join(root, target));
        moved.push([path, target]);
        return target;
      }
      return {
        [d.look ? "cover_image_path" : "original_image_path"]: move(
          d.original,
          "originals",
        ),
        preview_image_path: move(d.preview_image_path, "previews"),
        thumb_image_path: move(d.thumb_image_path, "thumbs"),
        ...(d.look
          ? {}
          : {
              cutout_status: d.cutout_status,
              cutout_image_path: d.cutout_image_path
                ? move(d.cutout_image_path, "cutouts")
                : null,
            }),
      };
    }
    try {
      save(list.map(stage));
      for (const d of list) {
        d.saved = true;
        drafts.delete(d.draftId);
      }
    } catch (e) {
      for (const [from, to] of moved.reverse())
        renameSync(join(root, to), join(root, from));
      throw e;
    }
  }
  function commit(
    d: Draft,
    save: (files: Record<string, string | null>) => void,
  ) {
    commitMany([d], ([files]) => save(files));
  }
  return { drafts, commit, commitMany, crop, discard, clean, analyze };
}
