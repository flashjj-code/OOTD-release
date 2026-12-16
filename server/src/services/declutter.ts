import { status } from "./colors.js";
import { compatible, type Slot, type Item } from "./matcher.js";

// Unlike outfit assembly, eligibility never consumes a garment.
export function eligibility(slot: Slot, item: Item) {
  if (slot.override !== undefined)
    return slot.override === item.id ? "manual" : "miss";
  return compatible(slot, item) ? status(slot, item) : "miss";
}

export const minLooksRequired = 5;
export function declutter(
  totalLooks: number,
  slots: Slot[],
  items: (Item & { created_at: string })[],
  nowMs = Date.now(),
) {
  const coldStart = totalLooks < minLooksRequired;
  const stale = coldStart
    ? []
    : items
        .filter(
          (item) =>
            nowMs - Date.parse(item.created_at.replace(" ", "T") + "Z") >=
              14 * 86400000 &&
            !slots.some((slot) => eligibility(slot, item) !== "miss"),
        )
        .sort((a, b) => a.created_at.localeCompare(b.created_at));
  return { coldStart, totalLooks, minLooksRequired, items: stale };
}
