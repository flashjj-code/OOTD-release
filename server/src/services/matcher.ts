import { group, status, color } from "./colors.js";
type Garment = ReturnType<typeof color> & {
  id: string;
  style_type: string;
  fit: string;
};
export type Item = Garment & { layers: string[] };
export type Slot = Garment & {
  layer: string;
  look_id: string;
  override?: string | null;
};
// 款式是自由文本，按关键词归部位，靠前者优先（皮带手表算手表）。
const parts: [string, RegExp][] = [
  ["watch", /手表|腕表/],
  ["waist", /腰带|皮带/],
  ["eyewear", /眼镜|墨镜|太阳镜/],
  ["head", /帽/],
  ["hand", /手套/],
  ["neck", /围巾|丝巾|披肩/],
  ["earring", /耳环|耳钉/],
  ["necklace", /项链|吊坠/],
  ["bracelet", /手链|手镯/],
  ["ring", /戒指/],
  ["brooch", /胸针/],
];
export function accessoryGroup(s: string) {
  return parts.find(([, words]) => words.test(s))?.[0] ?? "custom:" + s;
}
export function compatible(s: Slot, i: Item) {
  return (
    i.layers.includes(s.layer) &&
    (s.layer !== "accessory" ||
      accessoryGroup(s.style_type) === accessoryGroup(i.style_type))
  );
}
export function match(slots: Slot[], items: Item[]) {
  const used = new Set<string>(),
    chosen = new Map<string, Item>();
  function take(s: Slot, i?: Item) {
    if (i && !used.has(i.id)) {
      used.add(i.id);
      chosen.set(s.id, i);
    }
  }
  for (const s of slots)
    if (s.override)
      take(
        s,
        items.find((i) => i.id === s.override && compatible(s, i)),
      );
  const pools = slots
    .filter((s) => s.override !== null && !chosen.has(s.id))
    .map((s) => {
      const candidates = items.filter(
        (i) => !used.has(i.id) && compatible(s, i) && status(s, i) !== "miss",
      );
      const score = (i: Item) =>
        (status(s, i) === "alt" ? 1000 : 0) +
        (i.style_type === s.style_type ? 0 : 200) +
        (i.fit === s.fit ? 0 : 30);
      return { s, candidates: candidates.sort((a, b) => score(a) - score(b)) };
    });
  for (const { s, candidates } of pools.sort(
    (a, b) => a.candidates.length - b.candidates.length,
  ))
    take(
      s,
      candidates.find((i) => !used.has(i.id)),
    );
  return slots.map((slot) => {
    const item = chosen.get(slot.id);
    return {
      slot,
      item: item ?? null,
      status: item ? (slot.override ? "hit" : status(slot, item)) : "miss",
      isEquivalent: !!item && slot.style_type !== item.style_type,
      fitDifference:
        item && slot.fit !== item.fit ? slot.fit + " → " + item.fit : null,
    };
  });
}
export function scan(slots: Slot[], items: Item[]) {
  const buckets = new Map<
    string,
    {
      layer: string;
      accessoryGroup: string;
      colorGroup: string;
      style_type: string;
      color_name: string;
      color_hex: string;
      lookIds: Set<string>;
    }
  >();
  for (const list of Object.values(Object.groupBy(slots, (s) => s.look_id))) {
    for (const { slot: s, status } of match(list!, items)) {
      if (status !== "miss") continue;
      const layer = s.layer,
        part = layer === "accessory" ? accessoryGroup(s.style_type) : "",
        g = group(s),
        key = JSON.stringify([layer, part, g]);
      if (!buckets.has(key))
        buckets.set(key, {
          layer,
          accessoryGroup: part,
          colorGroup: g,
          style_type: s.style_type,
          color_name: s.color_name,
          color_hex: s.color_hex,
          lookIds: new Set(),
        });
      buckets.get(key)!.lookIds.add(s.look_id);
    }
  }
  return [...buckets.values()]
    .map((b) => ({ ...b, lookIds: [...b.lookIds], lookCount: b.lookIds.size }))
    .sort((a, b) => b.lookCount - a.lookCount);
}
