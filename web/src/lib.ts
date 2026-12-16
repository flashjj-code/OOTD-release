import { art } from "./art.js";

export const LAYERS = {
  outer: "外层",
  mid: "中层",
  inner: "内搭",
  bottom: "下装",
  shoes: "鞋履",
  bag: "包袋",
  accessory: "配饰",
} as const;
export type Layer = keyof typeof LAYERS;
export const LAYER_KEYS = Object.keys(LAYERS) as Layer[];
export const SEASONS = {
  summer: "夏天",
  winter: "冬天",
  spring_autumn: "春秋",
} as const;
export type Season = keyof typeof SEASONS;
export const FITS = ["宽松", "常规", "修身", "阔腿", "直筒"];
export const STATUS = { hit: "命中", alt: "平替", miss: "缺失" } as const;
export type Status = keyof typeof STATUS;

export type Garment = {
  style_type: string;
  color_name: string;
  color_hex: string;
  fit: string;
};
export type Photo = {
  preview_image_path: string;
  thumb_image_path: string;
  cutout_image_path?: string | null;
  cutout_status?: string;
};
export type Item = Photo & Garment & { id: string; layers: Layer[] };
export type Slot = Garment & {
  id: string;
  layer: Layer;
  override?: string | null;
};
export type Look = Photo & {
  id: string;
  season: Season;
  counts: Record<Status, number>;
};
export type Match = {
  slot: Slot;
  item: Item | null;
  status: Status;
  isEquivalent: boolean;
  fitDifference: string | null;
  candidates: { id: string; occupied: boolean }[];
};
export type Detail = Omit<Look, "counts"> & { matches: Match[] };
export type Need = {
  layer: Layer;
  colorGroup: string;
  style_type: string;
  color_name: string;
  color_hex: string;
  lookIds: string[];
  lookCount: number;
};
export type Options = { palette: Record<string, string>; styles: string[] };
export type Draft = Photo & {
  draftId: string;
  recognizing: boolean;
  suggestion: any;
};

export async function api<T = any>(
  path: string,
  method = "GET",
  body?: object,
): Promise<T> {
  const form = body instanceof FormData;
  const res = await fetch("/api/" + path, {
    method,
    body: form ? body : body && JSON.stringify(body),
    headers: form || !body ? {} : { "Content-Type": "application/json" },
  }).catch(() => {
    throw Error("网络错误");
  });
  if (!res.ok)
    throw Error((await res.json().catch(() => null))?.error ?? "请求失败");
  return res.status === 204 ? (null as T) : res.json();
}

export const src = (path: string) => "/" + path;
export const picture = (p: Photo) =>
  src(p.cutout_image_path || p.preview_image_path);
export const name = (g: Pick<Garment, "color_name" | "style_type">) =>
  g.color_name + g.style_type;

export type Tile = {
  key: string;
  layer: Layer;
  status: Status;
  image: string;
  label: string;
};
export const tiles = (matches: Match[]): Tile[] =>
  matches.map(({ slot, item, status }) => ({
    key: slot.id,
    layer: slot.layer,
    status,
    image: item
      ? picture(item)
      : art(slot.style_type, slot.color_hex, slot.layer),
    label: item ? name(item) : "缺 " + name(slot),
  }));

/** 平铺版式（百分比）：上排外层/中层/内搭，下排下装 + 包/配饰/鞋。 */
export function cells(list: Tile[]) {
  const has = (l: Layer) => list.some((t) => t.layer === l);
  const tops = (["outer", "mid", "inner"] as Layer[]).filter(has);
  const columns = [
    [[25, 0, 50, 46]],
    [
      [0, 0, 50, 46],
      [52, 0, 48, 46],
    ],
    [
      [0, 0, 37, 46],
      [38.5, 0, 31, 46],
      [71, 0, 29, 46],
    ],
  ][tops.length - 1];
  const position: Partial<Record<Layer, number[]>> = {
    bottom: [0, 50, 44, 50],
    bag: [46, 50, has("accessory") ? 29 : 54, 24],
    accessory: has("bag") ? [76, 50, 24, 24] : [46, 50, 54, 24],
    shoes: [46, 76, 54, 24],
  };
  tops.forEach((l, i) => (position[l] = columns![i]));
  return LAYER_KEYS.filter(has).map((layer) => ({
    layer,
    box: position[layer]!,
    tiles: list.filter((t) => t.layer === layer),
  }));
}

export async function exportPng(list: Tile[]) {
  const W = 1200,
    H = 1500,
    pad = 40;
  const canvas = document.createElement("canvas");
  canvas.width = W + pad * 2;
  canvas.height = H + pad * 2;
  const g = canvas.getContext("2d")!;
  g.fillStyle = "#fff";
  g.fillRect(0, 0, canvas.width, canvas.height);
  const color = { hit: "#3c7454", alt: "#a86d14", miss: "#98948c" };
  for (const cell of cells(list)) {
    const [x, y, w, h] = cell.box;
    const width = (w / 100) * W,
      height = (h / 100) * H;
    const each = width / cell.tiles.length;
    for (const [i, tile] of cell.tiles.entries()) {
      const left = pad + (x / 100) * W + i * each + 6,
        top = pad + (y / 100) * H + 6,
        tw = each - 12,
        th = height - 12;
      const img = new Image();
      img.src = tile.image;
      await img.decode();
      const scale = Math.min((tw - 16) / img.width, (th - 56) / img.height);
      g.globalAlpha = tile.status === "miss" ? 0.25 : 1;
      g.drawImage(
        img,
        left + (tw - img.width * scale) / 2,
        top + 8 + (th - 56 - img.height * scale) / 2,
        img.width * scale,
        img.height * scale,
      );
      g.globalAlpha = 1;
      g.strokeStyle = color[tile.status];
      g.lineWidth = 3;
      g.setLineDash(tile.status === "hit" ? [] : [12, 8]);
      g.strokeRect(left, top, tw, th);
      g.fillStyle = color[tile.status];
      g.font = "24px 'PingFang SC','Microsoft YaHei',sans-serif";
      g.textAlign = "center";
      g.fillText(tile.label, left + tw / 2, top + th - 16, tw - 12);
    }
  }
  const blob = await new Promise<Blob | null>((r) => canvas.toBlob(r));
  if (!blob) throw Error("导出失败");
  const link = document.createElement("a");
  link.href = URL.createObjectURL(blob);
  link.download = "OOTD.png";
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 1000);
}
