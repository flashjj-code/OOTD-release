import type Database from "better-sqlite3";
import sharp from "sharp";
import { z } from "zod";
import { nearest, palette, presetName } from "./colors.js";
export const layer = z.enum([
  "outer",
  "mid",
  "inner",
  "bottom",
  "shoes",
  "bag",
  "accessory",
]);
export const season = z.enum(["summer", "winter", "spring_autumn"]);
export const text = z.string().trim().min(1).max(80);
const endpoint = z
  .string()
  .url()
  .refine((s) => {
    const u = new URL(s);
    return (
      !u.username &&
      !u.password &&
      !u.search &&
      !u.hash &&
      (u.protocol === "https:" ||
        (u.protocol === "http:" && u.hostname === "127.0.0.1"))
    );
  })
  .transform((s) => new URL(s).href.replace(/\/+$/, ""));
const configuration = z
  .object({
    season: season.optional(),
    baseUrl: endpoint.optional(),
    model: text.optional(),
    apiKey: z.string().trim().max(4096).optional(),
    enabled: z.boolean().optional(),
  })
  .strict();
export function settings(db: Database.Database) {
  const read = (k: string, def = "") =>
    (db.prepare("select value from app_settings where key=?").pluck().get(k) as
      string | undefined) ?? def;
  function current() {
    const defaultUrl = endpoint.parse(
      process.env.VISION_BASE_URL || "http://127.0.0.1:3425/v1",
    );
    const baseUrl = read("baseUrl", defaultUrl);
    const key = read(
      "apiKey",
      baseUrl === defaultUrl ? process.env.VISION_API_KEY || "" : "",
    );
    return {
      baseUrl,
      key,
      model: read(
        "model",
        process.env.VISION_MODEL || "auto/gemini-4-hydrogen",
      ),
      enabled:
        read(
          "enabled",
          process.env.VISION_ENABLED === "true" ? "true" : "false",
        ) === "true",
      season: read("season", "spring_autumn"),
    };
  }
  function publicView() {
    const { key, ...config } = current();
    if (key && (config.baseUrl.includes(key) || config.model.includes(key)))
      throw Error();
    return {
      ...config,
      hasApiKey: !!key,
      keyLast4: key.length > 4 ? key.slice(-4) : "",
    };
  }
  function update(input: unknown, local: boolean) {
    const patch = configuration.parse(input);
    if (!local && Object.keys(patch).some((k) => k !== "season")) throw Error();
    const prev = current();
    if (patch.baseUrl && patch.baseUrl !== prev.baseUrl) {
      if (prev.key && (!patch.apiKey || patch.apiKey === prev.key))
        throw Error();
      patch.apiKey ??= "";
      patch.enabled ??= false;
    }
    if (patch.apiKey !== undefined) patch.baseUrl ??= prev.baseUrl;
    for (const secret of [prev.key, patch.apiKey])
      if (
        secret &&
        [patch.baseUrl ?? prev.baseUrl, patch.model ?? prev.model].some((v) =>
          v.includes(secret),
        )
      )
        throw Error();
    db.transaction(() => {
      for (const [k, v] of Object.entries(patch))
        db.prepare(
          "insert or replace into app_settings(key,value) values(?,?)",
        ).run(k, String(v));
    })();
    return publicView();
  }
  return { current, publicView, update };
}
export async function foreground(png: Buffer) {
  const { data, info } = await sharp(png)
    .ensureAlpha()
    .raw()
    .toBuffer({ resolveWithObject: true });
  if (info.channels !== 4) return null;
  const counts = new Map<number, number>();
  let transparent = false;
  for (let i = 0; i < data.length; i += 4) {
    if (!data[i + 3]) {
      transparent = true;
      continue;
    }
    const rgb =
      (data[i] >> 4) * 256 + (data[i + 1] >> 4) * 16 + (data[i + 2] >> 4);
    counts.set(rgb, (counts.get(rgb) ?? 0) + data[i + 3]);
  }
  if (!transparent || !counts.size) return null;
  const top = [...counts].sort((a, b) => b[1] - a[1])[0][0];
  return nearest("#" + top.toString(16).padStart(3, "0")).name;
}
/** 非预设色名不再整单丢弃：能归一就归一，归不了一律保留原词。 */
const colorName = z
  .string()
  .trim()
  .max(40)
  .catch("")
  .transform((n) => presetName(n) ?? n);
const piece = z.object({
  style_type: text,
  fit: text,
  color_name: colorName,
});
const origin = z.number().min(0).lt(1);
const size = z.number().positive().max(1);
export const bbox = z
  .tuple([origin, origin, size, size])
  .refine(([x, y, w, h]) => x + w <= 1 && y + h <= 1);
const clothing = piece.extend({ layers: layer.array().min(1).max(7) });
export async function recognize(
  config: ReturnType<ReturnType<typeof settings>["current"]>,
  preview: Buffer,
  look: boolean | "multi",
) {
  const { enabled } = config;
  if (!enabled) return null;
  try {
    const schema =
      look === "multi"
        ? "{pieces:[{layers:[],style_type,fit,color_name,bbox:[x,y,w,h]}]}。逐件识别，最多12件。bbox 为整图归一化左上角横纵坐标和宽高，范围0到1，不得越界"
        : look
          ? "{season:summer|winter|spring_autumn,slots:[{layer,style_type,fit,color_name}]}"
          : "{layers:[],style_type,fit,color_name}";
    const prompt =
      "只输出服饰 JSON " +
      schema +
      "。功能层只能用 " +
      layer.options.join(",") +
      "。颜色只能用 " +
      Object.keys(palette).join(",") +
      "（不确定就选最接近的一个，不要自造颜色名）。款式和版型用中文。";
    const obj = await completion(config, preview, prompt, 25000);
    if (!obj) return null;
    if (look === "multi")
      return z
        .object({ pieces: clothing.extend({ bbox }).array().min(1).max(12) })
        .parse(obj);
    return look
      ? z
          .object({
            season,
            slots: piece.extend({ layer }).array().min(1).max(50),
          })
          .parse(obj)
      : clothing.parse(obj);
  } catch {
    return null;
  }
}
type VisionConfig = ReturnType<ReturnType<typeof settings>["current"]>;
async function completion(
  { key, baseUrl, model }: VisionConfig,
  preview: Buffer,
  prompt: string,
  timeout: number,
): Promise<unknown> {
  const res = await fetch(baseUrl + "/chat/completions", {
    method: "POST",
    redirect: "error",
    signal: AbortSignal.timeout(timeout),
    headers: {
      "Content-Type": "application/json",
      ...(key ? { Authorization: "Bearer " + key } : {}),
    },
    body: JSON.stringify({
      model,
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: prompt },
            {
              type: "image_url",
              image_url: {
                url: "data:image/webp;base64," + preview.toString("base64"),
              },
            },
          ],
        },
      ],
    }),
  });
  if (!res.ok) return null;
  const raw = (await res.json()).choices[0].message.content;
  const obj = JSON.parse(raw.replace(/^`{3}(json)?|`{3}$/g, ""));
  if (key && JSON.stringify(obj).includes(key)) return null;
  return obj;
}
export async function classify(config: VisionConfig, preview: Buffer) {
  if (!config.enabled) return "unknown";
  try {
    const obj = await completion(
      config,
      preview,
      '仅返回 JSON {"kind":"look"|"item"|"unknown"}。全身或半身成套穿搭为 look，单件衣物平铺、挂拍或实拍为 item，混合图或不确定为 unknown。',
      10000,
    );
    return z
      .object({ kind: z.enum(["look", "item", "unknown"]) })
      .strict()
      .parse(obj).kind;
  } catch {
    return "unknown";
  }
}
