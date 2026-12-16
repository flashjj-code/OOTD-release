import { match, type Item, type Slot } from "./matcher.js";

export type Cover = {
  id: string;
  thumb_image_path: string;
  preview_image_path: string;
};
const groups = ["outer", "top", "bottom", "accessories"] as const;
function category({ layers }: Item) {
  if (layers.includes("outer")) return groups[0];
  if (layers.includes("mid") || layers.includes("inner")) return groups[1];
  return layers.includes("bottom") ? groups[2] : groups[3];
}
const byId = (a: Cover, b: Cover) => a.id.localeCompare(b.id);

export function packing(
  input: { season: string; nights: number },
  covers: Cover[],
  slots: Slot[],
  items: Item[],
) {
  const grouped = Object.groupBy(slots, (s) => s.look_id);
  const available = covers
    .map((cover) => {
      const rows = match(grouped[cover.id] ?? [], items);
      const counts = { hit: 0, alt: 0, miss: 0 };
      const ids = new Set<string>();
      for (const row of rows) {
        counts[row.status as keyof typeof counts]++;
        if (row.item) ids.add(row.item.id);
      }
      return { ...cover, counts, itemIds: [...ids] };
    })
    .filter((l) => l.itemIds.length);
  type Candidate = (typeof available)[number];
  const target = Math.min(available.length, input.nights + 1);
  const pool = available.filter((l) => !l.counts.miss);
  const coverage = ({ counts: c }: Candidate) =>
    (c.hit + c.alt) / (c.hit + c.alt + c.miss);
  if (pool.length < target)
    pool.push(
      ...available
        .filter((l) => l.counts.miss)
        .sort(
          (a, b) =>
            a.counts.miss - b.counts.miss ||
            coverage(b) - coverage(a) ||
            byId(a, b),
        )
        .slice(0, target - pool.length),
    );

  // Each other occurrence contributes once to the first look's shared count.
  const frequency = new Map<string, number>();
  for (const l of pool)
    for (const id of l.itemIds) frequency.set(id, (frequency.get(id) ?? 0) + 1);
  const packed = new Map<string, string[]>();
  const looks: Candidate[] = [];
  while (looks.length < target) {
    const first = looks.length === 0;
    const scores = pool.map((l) => {
      const reuse = l.itemIds.filter((id) => packed.has(id)).length;
      const shared = first
        ? l.itemIds.reduce((n, id) => n + frequency.get(id)! - 1, 0)
        : 0;
      return {
        l,
        cost: first ? -shared : l.itemIds.length - reuse,
        tie: first ? l.counts.hit : reuse,
      };
    });
    const { l } = scores.sort(
      (a, b) =>
        a.cost - b.cost ||
        a.l.counts.miss - b.l.counts.miss ||
        b.tie - a.tie ||
        byId(a.l, b.l),
    )[0];
    pool.splice(pool.indexOf(l), 1);
    looks.push(l);
    for (const id of l.itemIds) {
      if (!packed.has(id)) packed.set(id, []);
      packed.get(id)!.push(l.id);
    }
  }
  const list = items
    .filter((item) => packed.has(item.id))
    .map((item) => {
      const lookIds = packed.get(item.id)!;
      return {
        item,
        group: category(item),
        lookCount: lookIds.length,
        lookIds,
      };
    })
    .sort(
      (a, b) =>
        groups.indexOf(a.group) - groups.indexOf(b.group) ||
        b.lookCount - a.lookCount ||
        a.item.id.localeCompare(b.item.id),
    );
  return {
    ...input,
    summary: { itemCount: list.length, lookCount: looks.length },
    items: list,
    looks,
  };
}
